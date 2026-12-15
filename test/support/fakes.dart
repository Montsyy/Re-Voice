import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/audio_export.dart';
import 'package:revoice/state/file_actions.dart';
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
  SampleFormat? lastFormat;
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
  int startRecording(String path, {SampleFormat format = SampleFormat.pcm16}) {
    if (state != EngineState.monitoring) {
      return EngineResult.invalidState;
    }
    if (!deviceRunning) {
      return EngineResult.device;
    }
    if (startRecordingResult != EngineResult.ok) {
      return startRecordingResult;
    }
    writeTestWav(path, sampleRate: sampleRate, channels: channels);
    lastFormat = format;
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
    if (path != null) {
      writeTestWav(path, sampleRate: sampleRate, channels: channels, frames: recordedFrames);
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

  @override
  void dispose() {
    disposed = true;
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
}

class ManualClock {
  Duration now = Duration.zero;

  Duration call() => now;

  void advance(Duration delta) => now += delta;
}
