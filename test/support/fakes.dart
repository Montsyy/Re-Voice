import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/audio_export.dart';
import 'package:revoice/state/file_actions.dart';
import 'package:revoice/state/model_downloader.dart';
import 'package:revoice/state/platform_bridge.dart';

void writeTestWav(String path, {int sampleRate = 48000, int channels = 1, int frames = 0, int bits = 16}) {
  final blockAlign = channels * bits ~/ 8;
  final dataBytes = frames * blockAlign;
  final header = ByteData(44)
    ..setUint32(0, 0x46464952, Endian.little)
    ..setUint32(4, 36 + dataBytes, Endian.little)
    ..setUint32(8, 0x45564157, Endian.little)
    ..setUint32(12, 0x20746d66, Endian.little)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, channels, Endian.little)
    ..setUint32(24, sampleRate, Endian.little)
    ..setUint32(28, sampleRate * blockAlign, Endian.little)
    ..setUint16(32, blockAlign, Endian.little)
    ..setUint16(34, bits, Endian.little)
    ..setUint32(36, 0x61746164, Endian.little)
    ..setUint32(40, dataBytes, Endian.little);
  final builder = BytesBuilder(copy: false)
    ..add(header.buffer.asUint8List())
    ..add(Uint8List(dataBytes));
  File(path).writeAsBytesSync(builder.takeBytes(), flush: true);
}

class FakeAudioEngine implements AudioEngineApi {
  FakeAudioEngine({List<String>? deviceNames, this.defaultDevice = 0})
      : deviceNames = deviceNames ?? ['Mikrofon Internal', 'USB Mic'];

  List<String> deviceNames;
  int defaultDevice;
  EngineState state = EngineState.idle;
  bool deviceRunning = false;
  int sampleRate = 0;
  int channels = 0;
  int startResult = EngineResult.ok;
  int startRecordingResult = EngineResult.ok;
  int stopRecordingResult = EngineResult.ok;
  int? lastDeviceIndex;
  int? lastRequestedSampleRate;
  int? lastRequestedChannels;
  AudioFormat? lastFormat;
  int? lastOption;
  bool transcriptionSupported = true;
  ModelState modelState = ModelState.none;
  int modelError = EngineResult.ok;
  int loadModelResult = EngineResult.ok;
  String? loadedModelPath;
  int unloadCalls = 0;
  bool liveEnabled = false;
  String liveLanguage = 'auto';
  bool liveSession = false;
  bool sessionActive = false;
  bool sessionInputOpen = false;
  int transcriberLastError = EngineResult.ok;
  Duration transcribedProcessed = Duration.zero;
  Duration transcribedPending = Duration.zero;
  Duration transcribedDropped = Duration.zero;
  final List<TranscriptPiece> transcriptPieces = [];
  final List<(String, String)> fileTranscriptions = [];
  int transcribeFileResult = EngineResult.ok;
  int cancelTranscriptionCalls = 0;
  final Map<EngineParam, double> params = {for (final param in EngineParam.values) param: param.defaultValue};
  final List<(EngineParam, double)> paramLog = [];
  String? recordingPath;
  bool recordingPaused = false;
  int recordedFrames = 0;
  int droppedFrames = 0;
  int lastError = EngineResult.ok;
  bool clipped = false;
  bool gateOpen = false;
  double inputPeakDb = -18;
  double gainReductionDb = 0;
  final List<double> pendingWaveform = [];
  int startCalls = 0;
  int stopCalls = 0;
  int resetClipCalls = 0;
  bool disposed = false;
  String? playerPath;
  PlayerState playerState = PlayerState.closed;
  int playerPosition = 0;
  int playerLength = 0;
  int playerSampleRate = 0;
  final List<int> seeks = [];

  bool get isRecording => state == EngineState.recording || state == EngineState.paused;

  void advance(Duration duration, {double amplitude = 0.25}) {
    if (!deviceRunning || state == EngineState.idle) {
      return;
    }
    final frames = sampleRate * duration.inMicroseconds ~/ Duration.microsecondsPerSecond;
    if (state == EngineState.recording && !recordingPaused) {
      recordedFrames += frames;
    }
    final points = duration.inMilliseconds * kWaveformPointsPerSecond ~/ 1000;
    pendingWaveform.addAll(List<double>.filled(points, amplitude));
  }

  @override
  String get backendName => 'Fake';

  @override
  List<InputDevice> refreshDevices() => [
        for (var i = 0; i < deviceNames.length; i++)
          InputDevice(index: i, name: deviceNames[i], isDefault: i == defaultDevice),
      ];

  @override
  int start({required int deviceIndex, required int sampleRate, required int channels}) {
    startCalls++;
    lastDeviceIndex = deviceIndex;
    lastRequestedSampleRate = sampleRate;
    lastRequestedChannels = channels;
    if (state != EngineState.idle) {
      return EngineResult.invalidState;
    }
    if (startResult != EngineResult.ok) {
      return startResult;
    }
    this.sampleRate = sampleRate;
    this.channels = channels;
    deviceRunning = true;
    state = EngineState.monitoring;
    if (monitorEnabled && monitorState == MonitorState.off) {
      monitorState = MonitorState.running;
    }
    return EngineResult.ok;
  }

  int? lastPlatformId;
  int startPlatformResult = EngineResult.ok;
  bool monitorEnabled = false;
  double monitorGainDb = 0;
  MonitorState monitorState = MonitorState.off;
  int setMonitorResult = EngineResult.ok;
  final List<(bool, double)> monitorLog = [];

  @override
  int startPlatformDevice({required int platformId, required int sampleRate, required int channels}) {
    lastPlatformId = platformId;
    if (startPlatformResult != EngineResult.ok) {
      startCalls++;
      return startPlatformResult;
    }
    final result = start(deviceIndex: kDefaultDeviceIndex, sampleRate: sampleRate, channels: channels);
    lastDeviceIndex = null;
    return result;
  }

  @override
  int setMonitor({required bool enabled, required double gainDb}) {
    monitorLog.add((enabled, gainDb));
    if (setMonitorResult != EngineResult.ok) {
      return setMonitorResult;
    }
    monitorEnabled = enabled;
    monitorGainDb = gainDb;
    monitorState = enabled && deviceRunning ? MonitorState.running : MonitorState.off;
    return EngineResult.ok;
  }

  @override
  int stop() {
    stopCalls++;
    var result = EngineResult.ok;
    if (isRecording) {
      result = stopRecording();
    }
    state = EngineState.idle;
    deviceRunning = false;
    sampleRate = 0;
    channels = 0;
    return result;
  }

  @override
  int startRecording(String path, {AudioFormat format = AudioFormat.wav16, int option = 0}) {
    if (state != EngineState.monitoring) {
      return EngineResult.invalidState;
    }
    if (!deviceRunning) {
      return EngineResult.device;
    }
    if (startRecordingResult != EngineResult.ok) {
      return startRecordingResult;
    }
    if (format.isWav) {
      writeTestWav(path, sampleRate: sampleRate, channels: channels);
    } else {
      File(path).writeAsBytesSync(List<int>.filled(64, 0), flush: true);
    }
    lastFormat = format;
    lastOption = option;
    if (liveEnabled && modelState == ModelState.ready && !sessionActive) {
      liveSession = true;
      sessionActive = true;
      sessionInputOpen = true;
      transcriptPieces.clear();
      transcriberLastError = EngineResult.ok;
      transcribedProcessed = Duration.zero;
      transcribedDropped = Duration.zero;
    }
    recordingPath = path;
    recordedFrames = 0;
    droppedFrames = 0;
    lastError = EngineResult.ok;
    recordingPaused = false;
    state = EngineState.recording;
    return EngineResult.ok;
  }

  @override
  int setRecordingPaused(bool paused) {
    if (!isRecording) {
      return EngineResult.invalidState;
    }
    recordingPaused = paused;
    state = paused ? EngineState.paused : EngineState.recording;
    return EngineResult.ok;
  }

  @override
  int stopRecording() {
    if (!isRecording) {
      return EngineResult.invalidState;
    }
    final path = recordingPath;
    if (path != null && (lastFormat?.isWav ?? true)) {
      writeTestWav(path, sampleRate: sampleRate, channels: channels, frames: recordedFrames);
    }
    if (liveSession) {
      liveSession = false;
      sessionInputOpen = false;
    }
    recordingPath = null;
    recordingPaused = false;
    state = EngineState.monitoring;
    return stopRecordingResult;
  }

  @override
  int setParam(EngineParam param, double value) {
    params[param] = param.clamp(value);
    paramLog.add((param, value));
    return EngineResult.ok;
  }

  @override
  double getParam(EngineParam param) => params[param]!;

  @override
  EngineSnapshot snapshot() => EngineSnapshot(
        state: state,
        deviceRunning: deviceRunning,
        sampleRate: sampleRate,
        channels: channels,
        recordedFrames: recordedFrames,
        droppedFrames: droppedFrames,
        inputPeakDb: deviceRunning ? inputPeakDb : -120,
        inputRmsDb: deviceRunning ? inputPeakDb - 3 : -120,
        outputPeakDb: deviceRunning ? inputPeakDb : -120,
        outputRmsDb: deviceRunning ? inputPeakDb - 3 : -120,
        gateGainDb: 0,
        gainReductionDb: gainReductionDb,
        gateOpen: gateOpen,
        clipped: clipped,
        lastError: lastError,
        monitorState: deviceRunning && monitorEnabled ? monitorState : MonitorState.off,
        monitorLatencyMs: deviceRunning && monitorEnabled && monitorState == MonitorState.running ? 25 : 0,
      );

  @override
  int readWaveform(Float32List target) {
    final count = pendingWaveform.length < target.length ? pendingWaveform.length : target.length;
    final start = pendingWaveform.length - count;
    for (var i = 0; i < count; i++) {
      target[i] = pendingWaveform[start + i];
    }
    pendingWaveform.clear();
    return count;
  }

  @override
  void resetClip() {
    resetClipCalls++;
    clipped = false;
  }

  @override
  int playerOpen(String path) {
    if (!File(path).existsSync()) {
      return EngineResult.fileRead;
    }
    playerPath = path;
    playerState = PlayerState.paused;
    playerPosition = 0;
    playerSampleRate = 48000;
    playerLength = 48000 * 2;
    return EngineResult.ok;
  }

  @override
  int playerPlay() {
    if (playerPath == null) {
      return EngineResult.invalidState;
    }
    playerState = PlayerState.playing;
    return EngineResult.ok;
  }

  @override
  int playerPause() {
    if (playerPath == null) {
      return EngineResult.invalidState;
    }
    playerState = PlayerState.paused;
    return EngineResult.ok;
  }

  @override
  int playerSeek(int frame) {
    if (playerPath == null) {
      return EngineResult.invalidState;
    }
    seeks.add(frame);
    playerPosition = frame.clamp(0, playerLength);
    if (playerState == PlayerState.finished) {
      playerState = PlayerState.paused;
    }
    return EngineResult.ok;
  }

  @override
  int playerClose() {
    playerPath = null;
    playerState = PlayerState.closed;
    playerPosition = 0;
    playerLength = 0;
    return EngineResult.ok;
  }

  @override
  PlayerStatus playerStatus() => PlayerStatus(
        state: playerState,
        lastError: EngineResult.ok,
        sampleRate: playerPath == null ? 0 : playerSampleRate,
        channels: playerPath == null ? 0 : 1,
        positionFrames: playerPosition,
        lengthFrames: playerLength,
      );

  void addTranscript(String text, Duration start, Duration end) {
    transcriptPieces.add(TranscriptPiece(start: start, end: end, text: text));
  }

  void finishTranscriberSession() {
    sessionActive = false;
    sessionInputOpen = false;
    liveSession = false;
  }

  @override
  bool get transcriptionAvailable => transcriptionSupported;

  @override
  int loadTranscriptionModel(String path, {int threads = 0}) {
    if (!transcriptionSupported) {
      return EngineResult.unsupported;
    }
    if (modelState == ModelState.loading || sessionActive) {
      return EngineResult.invalidState;
    }
    if (loadModelResult != EngineResult.ok) {
      return loadModelResult;
    }
    loadedModelPath = path;
    modelState = ModelState.loading;
    return EngineResult.ok;
  }

  void completeModelLoad({bool success = true, int error = EngineResult.fileRead}) {
    modelState = success ? ModelState.ready : ModelState.failed;
    modelError = success ? EngineResult.ok : error;
  }

  @override
  int unloadTranscriptionModel() {
    if (modelState == ModelState.loading || sessionActive) {
      return EngineResult.invalidState;
    }
    unloadCalls++;
    loadedModelPath = null;
    modelState = ModelState.none;
    return EngineResult.ok;
  }

  @override
  int setLiveTranscription({required bool enabled, required String language}) {
    liveEnabled = enabled;
    liveLanguage = language;
    return EngineResult.ok;
  }

  @override
  TranscriberStatus transcriberStatus() => TranscriberStatus(
        modelState: modelState,
        modelError: modelError,
        sessionActive: sessionActive,
        inputOpen: sessionInputOpen,
        live: liveSession,
        segmentCount: transcriptPieces.length,
        lastError: transcriberLastError,
        pending: transcribedPending,
        processed: transcribedProcessed,
        dropped: transcribedDropped,
        realtimeFactor: 0.2,
      );

  @override
  List<TranscriptPiece> readTranscript({int from = 0}) =>
      from >= transcriptPieces.length ? const [] : transcriptPieces.sublist(from);

  @override
  int transcribeFile(String path, {required String language}) {
    if (transcribeFileResult != EngineResult.ok) {
      return transcribeFileResult;
    }
    if (modelState != ModelState.ready || sessionActive) {
      return EngineResult.invalidState;
    }
    fileTranscriptions.add((path, language));
    sessionActive = true;
    sessionInputOpen = true;
    transcriptPieces.clear();
    transcriberLastError = EngineResult.ok;
    transcribedProcessed = Duration.zero;
    return EngineResult.ok;
  }

  @override
  int cancelTranscription() {
    cancelTranscriptionCalls++;
    sessionActive = false;
    sessionInputOpen = false;
    liveSession = false;
    return EngineResult.ok;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

class FakeModelDownloader implements ModelDownloader {
  FakeModelDownloader({this.error, this.valid = true});

  Object? error;
  bool valid;
  final List<Uri> requests = [];
  Completer<void>? gate;

  @override
  Future<void> download(Uri uri, File target, {required DownloadToken token, DownloadProgress? onProgress}) async {
    requests.add(uri);
    onProgress?.call(0, 4 << 20);
    final wait = gate;
    if (wait != null) {
      await wait.future;
    }
    if (token.isCancelled) {
      throw const DownloadCancelled();
    }
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    await target.parent.create(recursive: true);
    final bytes = Uint8List(2 << 20);
    if (valid) {
      bytes.setAll(0, kGgmlMagic);
    }
    await target.writeAsBytes(bytes, flush: true);
    onProgress?.call(bytes.length, bytes.length);
  }
}

class FakePlatformBridge implements PlatformBridge {
  FakePlatformBridge({this.status = MicPermissionStatus.granted, this.requestResult = MicPermissionStatus.granted});

  MicPermissionStatus status;
  MicPermissionStatus requestResult;
  int requests = 0;
  int settingsOpened = 0;
  int notificationRequests = 0;
  RemoteAction? pendingAction;
  final List<String> serviceLog = [];
  final StreamController<RemoteAction> remote = StreamController<RemoteAction>.broadcast(sync: true);
  final StreamController<void> devicesChanged = StreamController<void>.broadcast(sync: true);
  bool inputSelection = false;
  List<InputDevice> inputs = const [];
  bool? headphones;
  bool prepareResult = true;
  final List<String> routeLog = [];

  @override
  bool get supportsInputSelection => inputSelection;

  @override
  Future<List<InputDevice>> listAudioInputs() async => inputs;

  @override
  Future<bool?> hasHeadphoneOutput() async => headphones;

  @override
  Future<bool> prepareAudioInput(InputDevice device) async {
    routeLog.add('prepare:${device.platformId}');
    return prepareResult;
  }

  @override
  Future<void> releaseAudioInput() async {
    routeLog.add('release');
  }

  @override
  Stream<void> get audioDevicesChanged => devicesChanged.stream;

  @override
  Stream<RemoteAction> get remoteActions => remote.stream;

  @override
  Future<RemoteAction?> takePendingRemoteAction() async {
    final action = pendingAction;
    pendingAction = null;
    return action;
  }

  @override
  Future<bool> requestNotificationPermission() async {
    notificationRequests++;
    return true;
  }

  @override
  Future<void> updateRecordingService({required bool paused, required Duration elapsed}) async {
    serviceLog.add(paused ? 'pause' : 'resume');
  }

  @override
  Future<MicPermissionStatus> micPermissionStatus() async => status;

  @override
  Future<MicPermissionStatus> requestMicPermission() async {
    requests++;
    if (requestResult == MicPermissionStatus.granted) {
      status = MicPermissionStatus.granted;
    }
    return requestResult;
  }

  @override
  Future<bool> openAppSettings() async {
    settingsOpened++;
    return true;
  }

  @override
  Future<void> startRecordingService({required String title, required String text}) async {
    serviceLog.add('start:$text');
  }

  @override
  Future<void> stopRecordingService() async {
    serviceLog.add('stop');
  }
}

class FakeFileActions implements FileActions {
  FakeFileActions({this.canShare = true, this.canExport = true, this.canOpenFolder = true});

  @override
  final bool canShare;
  @override
  final bool canExport;
  @override
  final bool canOpenFolder;
  final List<String> shared = [];
  final List<String> sharedMimeTypes = [];
  final List<String> exportRequests = [];
  final List<String> textExportRequests = [];
  String? exportDirectory;
  final List<String> opened = [];

  @override
  Future<void> share(String path, {required String mimeType, Rect? origin}) async {
    shared.add(path);
    sharedMimeTypes.add(mimeType);
  }

  @override
  Future<String?> pickExportTarget(String suggestedName, ExportFormat format) async {
    exportRequests.add(suggestedName);
    final directory = exportDirectory;
    return directory == null ? null : p.join(directory, suggestedName);
  }

  @override
  Future<String?> pickTextTarget(String suggestedName, TextExportKind kind) async {
    textExportRequests.add(suggestedName);
    final directory = exportDirectory;
    return directory == null ? null : p.join(directory, suggestedName);
  }

  @override
  Future<bool> openFolder(String directory) async {
    opened.add(directory);
    return true;
  }
}

class FakeAudioConverter implements AudioConverter {
  FakeAudioConverter({this.result = 0});

  int result;
  final List<({String source, String target, int formatCode, int option})> calls = [];

  @override
  Future<int> convert({required String source, required String target, required int formatCode, required int option}) async {
    calls.add((source: source, target: target, formatCode: formatCode, option: option));
    if (result == 0) {
      await File(target).writeAsBytes(List<int>.filled(16, formatCode));
    }
    return result;
  }

  final List<({String source, String target, int startFrame, int endFrame, int formatCode, int option})> trims = [];
  int infoSampleRate = 48000;
  int infoChannels = 1;
  int infoFrames = 48000 * 10;

  @override
  Future<int> trim({
    required String source,
    required String target,
    required int startFrame,
    required int endFrame,
    required int formatCode,
    required int option,
  }) async {
    trims.add((
      source: source,
      target: target,
      startFrame: startFrame,
      endFrame: endFrame,
      formatCode: formatCode,
      option: option,
    ));
    if (result == 0) {
      if (formatCode <= AudioFormat.wavFloat.code) {
        writeTestWav(target, sampleRate: infoSampleRate, channels: infoChannels, frames: endFrame - startFrame);
      } else {
        await File(target).writeAsBytes(List<int>.filled(32, formatCode));
      }
    }
    return result;
  }

  @override
  Future<NativeAudioInfo?> info(String path) async {
    if (!File(path).existsSync()) {
      return null;
    }
    return NativeAudioInfo(
      sampleRate: infoSampleRate,
      channels: infoChannels,
      lengthFrames: infoFrames,
      container: AudioContainer.wav,
    );
  }

  @override
  Future<WaveformPeaks?> peaks(String path, int buckets) async {
    final low = Float32List(buckets);
    final high = Float32List(buckets);
    for (var i = 0; i < buckets; i++) {
      high[i] = 0.5 * (i % 7) / 7;
      low[i] = -high[i];
    }
    return WaveformPeaks(low, high);
  }
}

class ManualClock {
  Duration now = Duration.zero;

  Duration call() => now;

  void advance(Duration delta) => now += delta;
}
