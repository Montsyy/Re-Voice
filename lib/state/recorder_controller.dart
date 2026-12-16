import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../ffi/audio_bindings.dart';
import 'effect_settings.dart';
import 'engine_messages.dart';
import 'meter_state.dart';
import 'platform_bridge.dart';
import 'playback_controller.dart';
import 'recording_settings.dart';
import 'recordings_repository.dart';
import 'settings_store.dart';

enum RecorderEventKind { info, success, warning, error }

class RecorderEvent {
  const RecorderEvent(this.kind, this.message, {this.recording});

  final RecorderEventKind kind;
  final String message;
  final RecordingInfo? recording;
}

class RecorderController extends ChangeNotifier {
  RecorderController({
    required this._engine,
    required SettingsStore settingsStore,
    required this._repository,
    required this._platform,
    this._playback,
    DateTime Function()? now,
    Duration Function()? monotonic,
    this.saveDelay = const Duration(milliseconds: 400),
    this.deviceLossGrace = const Duration(milliseconds: 1500),
  })  : _store = settingsStore,
        _now = now ?? DateTime.now,
        _monotonic = monotonic ?? _defaultMonotonic;

  static final Stopwatch _stopwatch = Stopwatch()..start();
  static Duration _defaultMonotonic() => _stopwatch.elapsed;

  final AudioEngineApi _engine;
  final SettingsStore _store;
  final RecordingsRepository _repository;
  final PlatformBridge _platform;
  final PlaybackController? _playback;
  final DateTime Function() _now;
  final Duration Function() _monotonic;
  final Duration saveDelay;
  final Duration deviceLossGrace;

  final ValueNotifier<Duration> elapsed = ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<MeterState> meters = ValueNotifier<MeterState>(MeterState.silent);
  final ValueNotifier<int> monitorLatencyMs = ValueNotifier<int>(0);
  final WaveformHistory waveform = WaveformHistory();
  final MeterTracker _meterTracker = MeterTracker();
  final Float32List _waveformBuffer = Float32List(kWaveformReadCapacity);
  final StreamController<RecorderEvent> _events = StreamController<RecorderEvent>.broadcast();

  bool _initialized = false;
  bool _disposed = false;
  bool _busy = false;
  bool _inputWanted = true;
  bool _suspended = false;
  bool _foreground = true;
  bool _handlingFault = false;
  bool _droppedWarned = false;
  bool _effectsDirty = false;
  EngineState _engineState = EngineState.idle;
  EffectSettings _effects = EffectSettings.defaults();
  RecordingSettings _recordingSettings = const RecordingSettings();
  List<InputDevice> _devices = const [];
  String _backendName = '';
  MicPermissionStatus _permission = MicPermissionStatus.denied;
  String? _inputError;
  String? _activeRecordingPath;
  int _activeSampleRate = 0;
  int _activeChannels = 0;
  Duration? _deviceLostSince;
  Timer? _saveTimer;
  Future<bool>? _pendingStart;
  StreamSubscription<RemoteAction>? _remoteActions;
  StreamSubscription<void>? _deviceChanges;
  bool _monitorEnabled = false;
  MonitorState _monitorState = MonitorState.off;
  bool? _headphones;
  bool _routed = false;
  bool _usingFallbackInput = false;

  Stream<RecorderEvent> get events => _events.stream;
  bool get isInitialized => _initialized;
  bool get isBusy => _busy;
  bool get inputWanted => _inputWanted;
  bool get isInputActive => _engineState != EngineState.idle;
  bool get isRecording => _engineState == EngineState.recording || _engineState == EngineState.paused;
  bool get isPaused => _engineState == EngineState.paused;
  EngineState get engineState => _engineState;
  EffectSettings get effects => _effects;
  RecordingSettings get recordingSettings => _recordingSettings;
  List<InputDevice> get devices => _devices;
  String get backendName => _backendName;
  MicPermissionStatus get permission => _permission;
  String? get inputError => _inputError;
  String? get activeRecordingPath => _activeRecordingPath;
  int get activeSampleRate => _activeSampleRate;
  int get activeChannels => _activeChannels;
  RecordingsRepository get repository => _repository;
  bool get monitorEnabled => _monitorEnabled;
  MonitorState get monitorState => _monitorState;
  bool? get headphonesConnected => _headphones;
  bool get usingFallbackInput => _usingFallbackInput;

  bool get selectedDeviceMissing {
    final key = _recordingSettings.deviceName;
    return key != null && !_devices.any((device) => device.key == key);
  }

  InputDevice? get selectedDevice => _deviceFor(_recordingSettings.deviceName);

  InputDevice? _deviceFor(String? key) {
    if (key == null) {
      return null;
    }
    for (final device in _devices) {
      if (device.key == key) {
        return device;
      }
    }
    return null;
  }

  Future<List<InputDevice>> _loadDevices() async {
    if (_platform.supportsInputSelection) {
      final platformDevices = await _platform.listAudioInputs();
      if (platformDevices.isNotEmpty) {
        return platformDevices;
      }
    }
    return _engine.refreshDevices();
  }

  Future<void> initialize() async {
    if (_initialized || _disposed) {
      return;
    }
    _backendName = _engine.backendName;
    _effects = await _store.loadEffects() ?? EffectSettings.defaults();
    _recordingSettings = await _store.loadRecording() ?? const RecordingSettings();
    if (_disposed) {
      return;
    }
    _pushAllParams();
    _devices = await _loadDevices();
    _headphones = await _platform.hasHeadphoneOutput();
    if (_disposed) {
      return;
    }
    _initialized = true;
    _notify();
    _remoteActions = _platform.remoteActions.listen((action) => unawaited(handleRemoteAction(action)));
    _deviceChanges = _platform.audioDevicesChanged.listen((_) => unawaited(_onAudioDevicesChanged()));
    if (_inputWanted) {
      await startInput();
    }
    final pending = await _platform.takePendingRemoteAction();
    if (pending != null) {
      await handleRemoteAction(pending);
    }
    if (_permission == MicPermissionStatus.granted && !_disposed) {
      unawaited(_platform.requestNotificationPermission());
    }
  }

  Future<void> handleRemoteAction(RemoteAction action) async {
    if (!_initialized || _disposed) {
      return;
    }
    switch (action) {
      case RemoteAction.record:
        if (!isRecording) {
          await startRecording();
        }
      case RemoteAction.pause:
        if (isRecording && !isPaused) {
          togglePause();
        }
      case RemoteAction.resume:
        if (isPaused) {
          togglePause();
        }
      case RemoteAction.stop:
        if (isRecording) {
          await stopRecording();
        }
        if (!_foreground) {
          _suspendInput();
        }
    }
  }

  Future<bool> startInput({bool requestPermission = true}) {
    return _pendingStart ??= _startInput(requestPermission).whenComplete(() => _pendingStart = null);
  }

  Future<bool> _startInput(bool requestPermission) async {
    if (_disposed || !_initialized) {
      return false;
    }
    if (isInputActive) {
      return true;
    }
    if (!await _ensurePermission(request: requestPermission)) {
      _notify();
      return false;
    }
    if (_disposed) {
      return false;
    }
    if (isInputActive) {
      return true;
    }
    final device = _deviceFor(_recordingSettings.deviceName);
    final platformId = device?.platformId;
    var result = EngineResult.ok;
    _usingFallbackInput = false;
    if (device != null && platformId != null) {
      final prepared = await _platform.prepareAudioInput(device);
      _routed = true;
      if (_disposed) {
        return false;
      }
      if (isInputActive) {
        return true;
      }
      result = _engine.startPlatformDevice(
        platformId: platformId,
        sampleRate: _recordingSettings.sampleRate,
        channels: _recordingSettings.channels,
      );
      if (result != EngineResult.ok) {
        _usingFallbackInput = true;
        result = _engine.start(
          deviceIndex: kDefaultDeviceIndex,
          sampleRate: _recordingSettings.sampleRate,
          channels: _recordingSettings.channels,
        );
        if (result == EngineResult.ok) {
          _emit(
            RecorderEventKind.warning,
            prepared
                ? '${device.name} tidak dapat dibuka. Memakai mikrofon default.'
                : '${device.name} belum siap. Memakai mikrofon default.',
          );
        }
      }
    } else {
      if (_routed) {
        _routed = false;
        await _platform.releaseAudioInput();
        if (_disposed) {
          return false;
        }
        if (isInputActive) {
          return true;
        }
      }
      result = _engine.start(
        deviceIndex: device?.index ?? kDefaultDeviceIndex,
        sampleRate: _recordingSettings.sampleRate,
        channels: _recordingSettings.channels,
      );
    }
    if (result != EngineResult.ok) {
      _inputError = describeEngineError(result);
      _engineState = EngineState.idle;
      _notify();
      return false;
    }
    final snapshot = _engine.snapshot();
    _engineState = snapshot.state == EngineState.idle ? EngineState.monitoring : snapshot.state;
    _activeSampleRate = snapshot.sampleRate;
    _activeChannels = snapshot.channels;
    _inputError = null;
    _deviceLostSince = null;
    _meterTracker.reset();
    waveform.clear();
    _notify();
    return true;
  }

  Future<bool> _ensurePermission({required bool request}) async {
    final status = await _platform.micPermissionStatus();
    if (status == MicPermissionStatus.granted) {
      _permission = status;
      return true;
    }
    if (_permission != MicPermissionStatus.permanentlyDenied) {
      _permission = status;
    }
    if (!request) {
      return false;
    }
    _permission = await _platform.requestMicPermission();
    return _permission == MicPermissionStatus.granted;
  }

  Future<bool> openAppSettings() => _platform.openAppSettings();

  Future<void> stopInput() async {
    if (isRecording) {
      await stopRecording();
    }
    _engine.stop();
    _engineState = EngineState.idle;
    _deviceLostSince = null;
    meters.value = MeterState.silent;
    _releaseRoute();
    _notify();
  }

  void _releaseRoute() {
    if (_routed) {
      _routed = false;
      unawaited(_platform.releaseAudioInput());
    }
  }

  Future<bool> setMonitorEnabled(bool enabled) async {
    if (!_initialized || _disposed) {
      return false;
    }
    final result = _engine.setMonitor(enabled: enabled, gainDb: _recordingSettings.monitorGainDb);
    if (result != EngineResult.ok) {
      _monitorEnabled = false;
      _monitorState = MonitorState.error;
      _emit(RecorderEventKind.error, 'Monitoring headphone tidak dapat dinyalakan. ${describeEngineError(result)}');
      _notify();
      return false;
    }
    _monitorEnabled = enabled;
    _monitorState = enabled && isInputActive ? MonitorState.running : MonitorState.off;
    if (!enabled) {
      monitorLatencyMs.value = 0;
    }
    _notify();
    return true;
  }

  void setMonitorGain(double gainDb) {
    final next = _recordingSettings.withMonitorGain(gainDb);
    if (next == _recordingSettings) {
      return;
    }
    _recordingSettings = next;
    if (_monitorEnabled) {
      _engine.setMonitor(enabled: true, gainDb: next.monitorGainDb);
    }
    unawaited(_store.saveRecording(next));
    _notify();
  }

  Future<void> _onAudioDevicesChanged() async {
    if (!_initialized || _disposed) {
      return;
    }
    final headphones = await _platform.hasHeadphoneOutput();
    if (_disposed) {
      return;
    }
    final lost = _headphones == true && headphones == false;
    _headphones = headphones;
    if (lost && _monitorEnabled) {
      await setMonitorEnabled(false);
      _emit(RecorderEventKind.warning, 'Headphone terlepas. Monitoring dimatikan agar tidak terjadi feedback.');
    }
    if (!isRecording && !_busy) {
      _devices = await _loadDevices();
    }
    _notify();
  }

  Future<void> setInputEnabled(bool enabled) async {
    if (isRecording && !enabled) {
      return;
    }
    _inputWanted = enabled;
    _suspended = false;
    if (enabled) {
      await startInput();
    } else {
      await stopInput();
    }
    _notify();
  }

  Future<bool> startRecording() async {
    if (_busy || isRecording || _disposed || !_initialized) {
      return false;
    }
    _setBusy(true);
    try {
      _playback?.close();
      if (!isInputActive) {
        _inputWanted = true;
        if (!await startInput()) {
          if (_permission != MicPermissionStatus.granted) {
            _emit(RecorderEventKind.error, 'Izin mikrofon diperlukan untuk merekam.');
          } else {
            _emit(RecorderEventKind.error, _inputError ?? describeEngineError(EngineResult.device));
          }
          return false;
        }
      }
      final String path;
      try {
        path = await _repository.newRecordingPath(_now(), extension: _recordingSettings.fileExtension);
      } on Object catch (error) {
        _emit(RecorderEventKind.error, 'Folder rekaman tidak dapat disiapkan: $error');
        return false;
      }
      final result = _engine.startRecording(
        path,
        format: _recordingSettings.format,
        option: _recordingSettings.engineOption,
      );
      if (result != EngineResult.ok) {
        _engineState = _engine.snapshot().state;
        _emit(RecorderEventKind.error, describeEngineError(result));
        return false;
      }
      _activeRecordingPath = path;
      _engineState = EngineState.recording;
      _droppedWarned = false;
      elapsed.value = Duration.zero;
      _repository.notifyChanged();
      unawaited(_platform.startRecordingService(title: 'Revoice sedang merekam', text: p.basename(path)));
      return true;
    } finally {
      _setBusy(false);
    }
  }

  void togglePause() {
    if (!isRecording || _busy) {
      return;
    }
    final pause = !isPaused;
    final result = _engine.setRecordingPaused(pause);
    if (result == EngineResult.ok) {
      _engineState = pause ? EngineState.paused : EngineState.recording;
      unawaited(_platform.updateRecordingService(paused: pause, elapsed: _engine.snapshot().recordedDuration));
    } else {
      _emit(RecorderEventKind.error, describeEngineError(result));
    }
    _notify();
  }

  Future<RecordingInfo?> stopRecording({String? faultMessage}) async {
    if (!isRecording) {
      return null;
    }
    final path = _activeRecordingPath;
    final frames = _engine.snapshot().recordedFrames;
    final result = _engine.stopRecording();
    _activeRecordingPath = null;
    final state = _engine.snapshot().state;
    _engineState = state == EngineState.recording || state == EngineState.paused ? EngineState.monitoring : state;
    elapsed.value = Duration.zero;
    unawaited(_platform.stopRecordingService());
    _notify();
    if (path == null) {
      return null;
    }
    if (frames == 0 && result == EngineResult.ok) {
      try {
        await _repository.deletePath(path);
      } on Object {
        _repository.notifyChanged();
      }
      _emit(RecorderEventKind.info, faultMessage ?? 'Rekaman kosong dibuang.');
      return null;
    }
    _repository.notifyChanged();
    final info = await _repository.load(path);
    if (faultMessage != null) {
      _emit(RecorderEventKind.error, '$faultMessage Rekaman dihentikan dan disimpan.', recording: info);
    } else if (result != EngineResult.ok) {
      _emit(
        RecorderEventKind.warning,
        'Rekaman disimpan, tetapi file mungkin tidak lengkap. ${describeEngineError(result)}',
        recording: info,
      );
    } else {
      _emit(RecorderEventKind.success, 'Rekaman disimpan: ${p.basenameWithoutExtension(path)}', recording: info);
    }
    return info;
  }

  void setParam(EngineParam param, double value) {
    final next = param.clamp(value);
    if (_effects[param] == next) {
      return;
    }
    _effects = _effects.withValue(param, next);
    _engine.setParam(param, next);
    _scheduleSave();
    _notify();
  }

  void setEffectEnabled(EffectKind kind, bool enabled) => setParam(kind.enableParam, enabled ? 1 : 0);

  void applyPreset(EffectPreset preset) => _replaceEffects(preset.apply(_effects));

  void resetEffect(EffectKind kind) => _replaceEffects(_effects.resetEffect(kind));

  void _replaceEffects(EffectSettings next) {
    if (next == _effects) {
      return;
    }
    _effects = next;
    _pushAllParams();
    _scheduleSave();
    _notify();
  }

  void _pushAllParams() {
    for (final param in EngineParam.values) {
      _engine.setParam(param, _effects[param]);
    }
  }

  void _scheduleSave() {
    _effectsDirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(saveDelay, _flushEffects);
  }

  Future<void> _flushEffects() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_effectsDirty) {
      return;
    }
    _effectsDirty = false;
    await _store.saveEffects(_effects);
  }

  Future<void> updateRecordingSettings(RecordingSettings next) async {
    if (isRecording || _busy || next == _recordingSettings) {
      return;
    }
    final restart = !next.sameInputAs(_recordingSettings);
    _recordingSettings = next;
    unawaited(_store.saveRecording(next));
    _notify();
    if (!restart || !isInputActive) {
      return;
    }
    _setBusy(true);
    try {
      _engine.stop();
      _engineState = EngineState.idle;
      meters.value = MeterState.silent;
      await startInput(requestPermission: false);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> selectDevice(String? name) => updateRecordingSettings(_recordingSettings.withDevice(name));

  Future<void> refreshDevices() async {
    _devices = await _loadDevices();
    _headphones = await _platform.hasHeadphoneOutput();
    _notify();
  }

  void resetClip() {
    _engine.resetClip();
    final current = meters.value;
    if (current.clipped) {
      meters.value = current.withoutClip();
    }
  }

  void poll() {
    if (!_initialized || _disposed) {
      return;
    }
    final snapshot = _engine.snapshot();
    final now = _monotonic();
    if (!_busy && !_handlingFault && _pendingStart == null && snapshot.state != _engineState) {
      _engineState = snapshot.state;
      _notify();
    }
    _pollMonitor(snapshot);
    if (snapshot.state == EngineState.idle) {
      if (meters.value.active) {
        meters.value = MeterState.silent;
      }
      return;
    }
    meters.value = _meterTracker.update(snapshot, now);
    final count = _engine.readWaveform(_waveformBuffer);
    if (count > 0) {
      waveform.addAll(_waveformBuffer, count);
    }
    if (isRecording) {
      final ms = snapshot.recordedDuration.inMilliseconds;
      final shown = Duration(milliseconds: ms - ms % 100);
      if (shown != elapsed.value) {
        elapsed.value = shown;
      }
      if (snapshot.droppedFrames > 0 && !_droppedWarned) {
        _droppedWarned = true;
        _emit(RecorderEventKind.warning, 'Sebagian audio terlewat karena penyimpanan terlalu lambat.');
      }
      if (snapshot.lastError != EngineResult.ok && !_handlingFault) {
        unawaited(_handleRecordingFault(snapshot.lastError));
        return;
      }
    }
    if (snapshot.deviceRunning) {
      _deviceLostSince = null;
    } else {
      final since = _deviceLostSince ??= now;
      if (now - since >= deviceLossGrace && !_handlingFault && !_busy) {
        unawaited(_handleDeviceLost());
      }
    }
  }

  void _pollMonitor(EngineSnapshot snapshot) {
    if (!_monitorEnabled) {
      return;
    }
    monitorLatencyMs.value = snapshot.monitorLatencyMs;
    final state = snapshot.state == EngineState.idle ? MonitorState.off : snapshot.monitorState;
    if (state == _monitorState) {
      return;
    }
    _monitorState = state;
    if (state == MonitorState.feedback || state == MonitorState.error) {
      _engine.setMonitor(enabled: false, gainDb: _recordingSettings.monitorGainDb);
      _monitorEnabled = false;
      monitorLatencyMs.value = 0;
      if (state == MonitorState.feedback) {
        _emit(
          RecorderEventKind.warning,
          'Monitoring dimatikan: terdeteksi feedback dari speaker ke mikrofon. Pakai headphone lalu nyalakan lagi.',
        );
      } else {
        _emit(RecorderEventKind.error, 'Perangkat output monitoring bermasalah. Monitoring dimatikan.');
      }
    }
    _notify();
  }

  Future<void> _handleRecordingFault(int code) async {
    _handlingFault = true;
    try {
      await stopRecording(faultMessage: describeEngineError(code));
    } finally {
      _handlingFault = false;
    }
  }

  Future<void> _handleDeviceLost() async {
    _handlingFault = true;
    try {
      const message = 'Perangkat input terputus atau berhenti.';
      if (isRecording) {
        await stopRecording(faultMessage: message);
      } else {
        _emit(RecorderEventKind.error, message);
      }
      _engine.stop();
      _engineState = EngineState.idle;
      _deviceLostSince = null;
      meters.value = MeterState.silent;
      _inputError = '$message Periksa sambungan mikrofon lalu aktifkan input kembali.';
      _releaseRoute();
      _devices = await _loadDevices();
      _notify();
    } finally {
      _handlingFault = false;
    }
  }

  Future<void> handleLifecycleChange(AppLifecycleState state) async {
    if (!_initialized || _disposed) {
      return;
    }
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _foreground = false;
        await _flushEffects();
        _suspendInput();
      case AppLifecycleState.resumed:
        _foreground = true;
        final retryPermission = _permission != MicPermissionStatus.granted;
        if ((_suspended || retryPermission) && _inputWanted && !isInputActive) {
          _suspended = false;
          await startInput(requestPermission: false);
        }
        _suspended = false;
      case AppLifecycleState.inactive:
        break;
    }
  }

  void _suspendInput() {
    if (isRecording || !isInputActive || _busy || _pendingStart != null) {
      return;
    }
    _suspended = true;
    _engine.stop();
    _engineState = EngineState.idle;
    meters.value = MeterState.silent;
    _releaseRoute();
    _notify();
  }

  Future<void> shutdown() async {
    await _flushEffects();
    if (isRecording) {
      await stopRecording();
    }
    _engine.stop();
    _engineState = EngineState.idle;
    _releaseRoute();
    _notify();
  }

  void _setBusy(bool value) {
    if (_busy == value) {
      return;
    }
    _busy = value;
    _notify();
  }

  void _emit(RecorderEventKind kind, String message, {RecordingInfo? recording}) {
    if (!_events.isClosed) {
      _events.add(RecorderEvent(kind, message, recording: recording));
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _saveTimer?.cancel();
    unawaited(_remoteActions?.cancel());
    unawaited(_deviceChanges?.cancel());
    if (_effectsDirty) {
      _effectsDirty = false;
      unawaited(_store.saveEffects(_effects));
    }
    unawaited(_events.close());
    elapsed.dispose();
    meters.dispose();
    monitorLatencyMs.dispose();
    waveform.dispose();
    super.dispose();
  }
}
