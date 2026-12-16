import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../ffi/audio_bindings.dart';
import 'engine_messages.dart';
import 'model_downloader.dart';
import 'recorder_controller.dart';
import 'recordings_repository.dart';
import 'settings_store.dart';
import 'transcript.dart';
import 'transcription_settings.dart';

enum TranscriptionPhase { idle, live, file }

class TranscriptionException implements Exception {
  const TranscriptionException(this.message);

  final String message;

  @override
  String toString() => message;
}

Future<Directory> defaultModelDirectory() async =>
    Directory(p.join((await getApplicationSupportDirectory()).path, 'models'));

class TranscriptionController extends ChangeNotifier {
  TranscriptionController({
    required this._engine,
    required this._settingsStore,
    required this._repository,
    required this._recorder,
    Future<Directory> Function()? modelDirectory,
    ModelDownloader? downloader,
    this.pollInterval = const Duration(milliseconds: 150),
    DateTime Function()? now,
  })  : _modelDirectory = modelDirectory ?? defaultModelDirectory,
        _downloader = downloader ?? HttpModelDownloader(),
        _now = now ?? DateTime.now {
    _recorder.addListener(_onRecorderChanged);
    _recorderPath = _recorder.activeRecordingPath;
  }

  final AudioEngineApi _engine;
  final SettingsStore _settingsStore;
  final RecordingsRepository _repository;
  final RecorderController _recorder;
  final Future<Directory> Function() _modelDirectory;
  final ModelDownloader _downloader;
  final DateTime Function() _now;
  final Duration pollInterval;

  TranscriptionSettings _settings = const TranscriptionSettings();
  final Set<TranscriptionModel> _installed = {};
  bool _available = false;
  bool _initialized = false;
  bool _disposed = false;

  TranscriptionModel? _downloading;
  DownloadToken? _downloadToken;
  int _downloadReceived = 0;
  int? _downloadTotal;
  String? _downloadError;

  ModelState _modelState = ModelState.none;
  TranscriptionModel? _loadedModel;
  TranscriptionModel? _loadingModel;
  String? _modelError;
  final List<Completer<bool>> _modelWaiters = [];

  TranscriberStatus _status = TranscriberStatus.none;
  TranscriptionPhase _phase = TranscriptionPhase.idle;
  final List<TranscriptSegment> _segments = [];
  String? _sessionPath;
  String _sessionLanguage = 'auto';
  Duration? _fileDuration;
  bool _fileCancelled = false;
  Completer<Transcript?>? _fileCompleter;
  String? _notice;
  String? _recorderPath;
  int _revision = 0;

  Timer? _pollTimer;

  bool get available => _available;
  bool get initialized => _initialized;
  TranscriptionSettings get settings => _settings;
  bool isInstalled(TranscriptionModel model) => _installed.contains(model);
  bool get modelInstalled => isInstalled(_settings.model);
  TranscriptionModel? get downloading => _downloading;
  double? get downloadProgress {
    final total = _downloadTotal;
    if (_downloading == null || total == null || total <= 0) {
      return null;
    }
    return (_downloadReceived / total).clamp(0.0, 1.0);
  }

  int get downloadReceived => _downloadReceived;
  String? get downloadError => _downloadError;
  ModelState get modelState => _modelState;
  TranscriptionModel? get loadedModel => _loadedModel;
  String? get modelError => _modelError;
  bool get modelReady => _modelState == ModelState.ready && _loadedModel == _settings.model;
  TranscriberStatus get status => _status;
  TranscriptionPhase get phase => _phase;
  bool get busy => _phase != TranscriptionPhase.idle;
  List<TranscriptSegment> get segments => List.unmodifiable(_segments);
  int get revision => _revision;
  String? get sessionPath => _sessionPath;
  String? get notice => _notice;
  bool get liveRunning => _phase == TranscriptionPhase.live && _recorderPath != null;

  double? get fileProgress {
    final duration = _fileDuration;
    if (_phase != TranscriptionPhase.file || duration == null || duration.inMilliseconds <= 0) {
      return null;
    }
    return (_status.processed.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
  }

  Transcript get currentTranscript => Transcript(
        segments: List.unmodifiable(_segments),
        language: _sessionLanguage,
        model: (_loadedModel ?? _settings.model).id,
        created: _now(),
      );

  Future<void> initialize() async {
    if (_initialized || _disposed) {
      return;
    }
    _available = _engine.transcriptionAvailable;
    _settings = await _settingsStore.loadTranscription() ?? const TranscriptionSettings();
    await refreshInstalled();
    _initialized = true;
    _pushLive();
    if (_available && _settings.liveEnabled && modelInstalled) {
      unawaited(ensureModelLoaded());
    }
    _notify();
  }

  Future<File> modelFile(TranscriptionModel model) async => File(p.join((await _modelDirectory()).path, model.fileName));

  Future<void> refreshInstalled() async {
    final found = <TranscriptionModel>{};
    for (final model in TranscriptionModel.values) {
      try {
        final file = await modelFile(model);
        if (await file.exists() && await file.length() > 1024 * 1024) {
          found.add(model);
        }
      } on Object {
        continue;
      }
    }
    _installed
      ..clear()
      ..addAll(found);
    _notify();
  }

  Future<void> _updateSettings(TranscriptionSettings next) async {
    if (next == _settings) {
      return;
    }
    _settings = next;
    _pushLive();
    _notify();
    await _settingsStore.saveTranscription(next);
  }

  void _pushLive() {
    if (!_available) {
      return;
    }
    _engine.setLiveTranscription(enabled: _settings.liveEnabled, language: _settings.language);
  }

  Future<void> setLiveEnabled(bool enabled) async {
    _notice = null;
    await _updateSettings(_settings.copyWith(liveEnabled: enabled));
    if (enabled && _available && modelInstalled && !modelReady) {
      unawaited(ensureModelLoaded());
    }
  }

  Future<void> setLanguage(String language) => _updateSettings(_settings.copyWith(language: language));

  Future<void> selectModel(TranscriptionModel model) async {
    if (model == _settings.model) {
      return;
    }
    await _updateSettings(_settings.copyWith(model: model));
    if (_available && _settings.liveEnabled && modelInstalled && !busy) {
      unawaited(ensureModelLoaded());
    }
  }

  Future<bool> downloadModel([TranscriptionModel? which]) async {
    final model = which ?? _settings.model;
    if (_downloading != null || _disposed) {
      return false;
    }
    final token = DownloadToken();
    _downloading = model;
    _downloadToken = token;
    _downloadReceived = 0;
    _downloadTotal = model.approximateBytes;
    _downloadError = null;
    _notify();
    try {
      final target = await modelFile(model);
      await _downloader.download(
        model.downloadUri,
        target,
        token: token,
        onProgress: (received, total) {
          _downloadReceived = received;
          _downloadTotal = total ?? model.approximateBytes;
          _notify();
        },
      );
      if (!await looksLikeGgmlModel(target)) {
        await deleteQuietly(target);
        throw const DownloadException('File yang diunduh bukan model Whisper yang valid.');
      }
      _installed.add(model);
      _downloading = null;
      _downloadToken = null;
      _notify();
      if (model == _settings.model && _settings.liveEnabled && !busy) {
        unawaited(ensureModelLoaded());
      }
      return true;
    } on DownloadCancelled {
      _downloadError = null;
    } on DownloadException catch (error) {
      _downloadError = error.message;
    } on Object catch (error) {
      _downloadError = 'Unduhan gagal: $error';
    }
    _downloading = null;
    _downloadToken = null;
    _notify();
    return false;
  }

  void cancelDownload() => _downloadToken?.cancel();

  Future<bool> deleteModel(TranscriptionModel model) async {
    if (_downloading == model) {
      return false;
    }
    if (_loadedModel == model || _loadingModel == model) {
      if (busy || _modelState == ModelState.loading) {
        return false;
      }
      _engine.unloadTranscriptionModel();
      _loadedModel = null;
      _modelState = ModelState.none;
    }
    await deleteQuietly(await modelFile(model));
    _installed.remove(model);
    _notify();
    return true;
  }

  Future<bool> ensureModelLoaded() async {
    if (!_available || _disposed) {
      _modelError = describeEngineError(EngineResult.unsupported);
      _notify();
      return false;
    }
    if (modelReady) {
      return true;
    }
    if (_modelState == ModelState.loading) {
      final loaded = await _waitForModel();
      if (loaded && _loadedModel == _settings.model) {
        return true;
      }
      if (_modelState == ModelState.loading) {
        return false;
      }
    }
    final model = _settings.model;
    if (!isInstalled(model)) {
      _modelError = 'Model ${model.label} belum diunduh.';
      _notify();
      return false;
    }
    if (busy) {
      return false;
    }
    if (_loadedModel != null) {
      _engine.unloadTranscriptionModel();
      _loadedModel = null;
    }
    final file = await modelFile(model);
    final result = _engine.loadTranscriptionModel(file.path);
    if (result != EngineResult.ok) {
      _modelState = ModelState.failed;
      _modelError = 'Model tidak dapat dimuat. ${describeEngineError(result)}';
      _notify();
      return false;
    }
    _modelError = null;
    _loadingModel = model;
    _modelState = ModelState.loading;
    _notify();
    _ensurePolling();
    return _waitForModel();
  }

  Future<bool> _waitForModel() {
    final completer = Completer<bool>();
    _modelWaiters.add(completer);
    _ensurePolling();
    return completer.future;
  }

  void _completeModelWaiters(bool value) {
    final waiters = List.of(_modelWaiters);
    _modelWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) {
        waiter.complete(value);
      }
    }
  }

  Future<Transcript?> transcribeFile(RecordingInfo item) async {
    if (busy) {
      throw const TranscriptionException('Transkrip lain sedang berjalan.');
    }
    if (_recorder.isRecording) {
      throw const TranscriptionException('Transkrip file tidak dapat dijalankan saat sedang merekam.');
    }
    if (!await ensureModelLoaded()) {
      throw TranscriptionException(_modelError ?? 'Model transkrip belum siap.');
    }
    if (busy) {
      throw const TranscriptionException('Transkrip lain sedang berjalan.');
    }
    final language = _settings.language;
    final result = _engine.transcribeFile(item.path, language: language);
    if (result != EngineResult.ok) {
      throw TranscriptionException('Transkrip gagal dimulai. ${describeEngineError(result)}');
    }
    final completer = Completer<Transcript?>();
    _fileCompleter = completer;
    _fileCancelled = false;
    _fileDuration = item.duration;
    _beginSession(TranscriptionPhase.file, item.path, language);
    return completer.future;
  }

  void cancelFile() {
    if (_phase != TranscriptionPhase.file) {
      return;
    }
    _fileCancelled = true;
    _engine.cancelTranscription();
    _ensurePolling();
  }

  void _beginSession(TranscriptionPhase phase, String path, String language) {
    _phase = phase;
    _sessionPath = path;
    _sessionLanguage = language;
    _segments.clear();
    _status = _engine.transcriberStatus();
    _notice = null;
    _revision++;
    _ensurePolling();
    _notify();
  }

  void _onRecorderChanged() {
    final path = _recorder.activeRecordingPath;
    if (path == _recorderPath) {
      return;
    }
    final previous = _recorderPath;
    _recorderPath = path;
    if (path != null && previous == null) {
      if (!_available || !_settings.liveEnabled) {
        return;
      }
      final status = _engine.transcriberStatus();
      if (status.live && _phase == TranscriptionPhase.idle) {
        _beginSession(TranscriptionPhase.live, path, _settings.language);
      } else {
        _notice = !modelInstalled
            ? 'Transkrip langsung tidak berjalan: model ${_settings.model.label} belum diunduh.'
            : !modelReady
                ? 'Transkrip langsung tidak berjalan: model belum siap saat rekaman dimulai.'
                : 'Transkrip langsung tidak berjalan karena transkrip lain masih diproses.';
        _notify();
      }
    } else if (path == null) {
      _ensurePolling();
      _notify();
    }
  }

  void _ensurePolling() {
    if (_disposed || _pollTimer != null) {
      return;
    }
    _pollTimer = Timer.periodic(pollInterval, (_) => poll());
  }

  void poll() {
    if (_disposed) {
      return;
    }
    final status = _engine.transcriberStatus();
    var changed = false;
    if (_modelState == ModelState.loading && status.modelState != ModelState.loading) {
      if (status.modelState == ModelState.ready) {
        _loadedModel = _loadingModel;
        _modelState = ModelState.ready;
        _modelError = null;
        _loadingModel = null;
        _completeModelWaiters(true);
      } else {
        _modelState = ModelState.failed;
        _loadedModel = null;
        _loadingModel = null;
        _modelError = 'Model tidak dapat dimuat. ${describeEngineError(status.modelError)}';
        _completeModelWaiters(false);
      }
      changed = true;
    }
    if (_phase != TranscriptionPhase.idle) {
      if (status.segmentCount > _segments.length) {
        _readSegments();
        changed = true;
      }
      if (status.processed != _status.processed || status.pending != _status.pending) {
        changed = true;
      }
      final ended = !status.sessionActive && (_phase == TranscriptionPhase.file || _recorderPath == null);
      _status = status;
      if (ended) {
        if (status.segmentCount > _segments.length) {
          _readSegments();
        }
        unawaited(_finishSession(status));
        changed = true;
      }
    } else {
      _status = status;
    }
    if (_phase == TranscriptionPhase.idle && _modelState != ModelState.loading && _modelWaiters.isEmpty) {
      _pollTimer?.cancel();
      _pollTimer = null;
    }
    if (changed) {
      _notify();
    }
  }

  void _readSegments() {
    final pieces = _engine.readTranscript(from: _segments.length);
    for (final piece in pieces) {
      _segments.add(TranscriptSegment.fromPiece(piece));
    }
    _revision++;
  }

  Future<void> _finishSession(TranscriberStatus status) async {
    final phase = _phase;
    final path = _sessionPath;
    final transcript = currentTranscript;
    final cancelled = phase == TranscriptionPhase.file && _fileCancelled;
    final completer = _fileCompleter;
    _phase = TranscriptionPhase.idle;
    _fileCompleter = null;
    _fileDuration = null;
    _fileCancelled = false;
    if (status.lastError != EngineResult.ok && !cancelled) {
      _notice = 'Sebagian audio gagal ditranskrip. ${describeEngineError(status.lastError)}';
    } else if (status.dropped > Duration.zero && phase == TranscriptionPhase.live) {
      _notice = 'Perangkat tidak cukup cepat: ${status.dropped.inSeconds} detik audio terlewat dari transkrip.';
    }
    var saved = false;
    if (!cancelled && path != null && !transcript.isEmpty && await File(path).exists()) {
      try {
        await TranscriptStore.save(path, transcript);
        saved = true;
      } on Object catch (error) {
        _notice = 'Transkrip tidak dapat disimpan: $error';
      }
    }
    if (saved) {
      _repository.notifyChanged();
    }
    if (completer != null && !completer.isCompleted) {
      completer.complete(cancelled ? null : transcript);
    }
    _notify();
  }

  void clearNotice() {
    if (_notice == null) {
      return;
    }
    _notice = null;
    _notify();
  }

  Future<void> shutdown() async {
    _downloadToken?.cancel();
    if (_phase == TranscriptionPhase.file) {
      _engine.cancelTranscription();
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _recorder.removeListener(_onRecorderChanged);
    _pollTimer?.cancel();
    _pollTimer = null;
    _downloadToken?.cancel();
    _completeModelWaiters(false);
    final completer = _fileCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
    super.dispose();
  }
}
