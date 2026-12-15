import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

const int kEngineAbiVersion = 2;
const int kWaveformPointsPerSecond = 100;
const int kWaveformReadCapacity = 4096;
const int kDefaultDeviceIndex = -1;

abstract final class EngineResult {
  static const int ok = 0;
  static const int invalidArgument = -1;
  static const int invalidState = -2;
  static const int backend = -3;
  static const int device = -4;
  static const int fileOpen = -5;
  static const int fileWrite = -6;
  static const int fileLimit = -7;
  static const int outOfMemory = -8;
  static const int fileRead = -9;
  static const int unknown = -100;
}

enum EngineState {
  idle,
  monitoring,
  recording,
  paused;

  static EngineState fromCode(int code) =>
      code >= 0 && code < values.length ? values[code] : EngineState.idle;
}

enum PlayerState {
  closed,
  paused,
  playing,
  finished;

  static PlayerState fromCode(int code) =>
      code >= 0 && code < values.length ? values[code] : PlayerState.closed;
}

enum SampleFormat {
  pcm16(0, 16),
  pcm24(1, 24),
  float32(2, 32);

  const SampleFormat(this.code, this.bitsPerSample);

  final int code;
  final int bitsPerSample;
}

enum EngineParam {
  gainEnabled(0, 0, 1, 1),
  gainDb(1, -20, 24, 0),
  gateEnabled(2, 0, 1, 0),
  gateThresholdDb(3, -80, 0, -50),
  gateAttackMs(4, 1, 100, 5),
  gateHoldMs(5, 10, 500, 80),
  gateReleaseMs(6, 10, 1000, 150),
  compEnabled(7, 0, 1, 0),
  compThresholdDb(8, -60, 0, -18),
  compRatio(9, 1, 20, 3),
  compAttackMs(10, 1, 100, 10),
  compReleaseMs(11, 10, 1000, 120),
  compMakeupDb(12, 0, 24, 0);

  const EngineParam(this.id, this.min, this.max, this.defaultValue);

  final int id;
  final double min;
  final double max;
  final double defaultValue;

  bool get isSwitch =>
      this == EngineParam.gainEnabled ||
      this == EngineParam.gateEnabled ||
      this == EngineParam.compEnabled;

  double clamp(double value) {
    if (value.isNaN) {
      return defaultValue;
    }
    final clamped = value.clamp(min, max).toDouble();
    if (isSwitch) {
      return clamped >= 0.5 ? 1 : 0;
    }
    return clamped;
  }
}

class InputDevice {
  const InputDevice({required this.index, required this.name, required this.isDefault});

  final int index;
  final String name;
  final bool isDefault;

  @override
  bool operator ==(Object other) =>
      other is InputDevice && other.index == index && other.name == name && other.isDefault == isDefault;

  @override
  int get hashCode => Object.hash(index, name, isDefault);
}

class EngineSnapshot {
  const EngineSnapshot({
    required this.state,
    required this.deviceRunning,
    required this.sampleRate,
    required this.channels,
    required this.recordedFrames,
    required this.droppedFrames,
    required this.inputPeakDb,
    required this.inputRmsDb,
    required this.outputPeakDb,
    required this.outputRmsDb,
    required this.gateGainDb,
    required this.gainReductionDb,
    required this.gateOpen,
    required this.clipped,
    required this.lastError,
  });

  static const EngineSnapshot idle = EngineSnapshot(
    state: EngineState.idle,
    deviceRunning: false,
    sampleRate: 0,
    channels: 0,
    recordedFrames: 0,
    droppedFrames: 0,
    inputPeakDb: -120,
    inputRmsDb: -120,
    outputPeakDb: -120,
    outputRmsDb: -120,
    gateGainDb: 0,
    gainReductionDb: 0,
    gateOpen: false,
    clipped: false,
    lastError: EngineResult.ok,
  );

  final EngineState state;
  final bool deviceRunning;
  final int sampleRate;
  final int channels;
  final int recordedFrames;
  final int droppedFrames;
  final double inputPeakDb;
  final double inputRmsDb;
  final double outputPeakDb;
  final double outputRmsDb;
  final double gateGainDb;
  final double gainReductionDb;
  final bool gateOpen;
  final bool clipped;
  final int lastError;

  Duration get recordedDuration => framesToDuration(recordedFrames, sampleRate);
}

class PlayerStatus {
  const PlayerStatus({
    required this.state,
    required this.lastError,
    required this.sampleRate,
    required this.channels,
    required this.positionFrames,
    required this.lengthFrames,
  });

  static const PlayerStatus closed = PlayerStatus(
    state: PlayerState.closed,
    lastError: EngineResult.ok,
    sampleRate: 0,
    channels: 0,
    positionFrames: 0,
    lengthFrames: 0,
  );

  final PlayerState state;
  final int lastError;
  final int sampleRate;
  final int channels;
  final int positionFrames;
  final int lengthFrames;

  Duration get position => framesToDuration(positionFrames, sampleRate);
  Duration get duration => framesToDuration(lengthFrames, sampleRate);
}

Duration framesToDuration(int frames, int sampleRate) {
  if (sampleRate <= 0 || frames <= 0) {
    return Duration.zero;
  }
  return Duration(microseconds: frames * Duration.microsecondsPerSecond ~/ sampleRate);
}

abstract interface class AudioEngineApi {
  String get backendName;
  List<InputDevice> refreshDevices();
  int start({required int deviceIndex, required int sampleRate, required int channels});
  int stop();
  int startRecording(String path, {SampleFormat format = SampleFormat.pcm16});
  int setRecordingPaused(bool paused);
  int stopRecording();
  int setParam(EngineParam param, double value);
  double getParam(EngineParam param);
  EngineSnapshot snapshot();
  int readWaveform(Float32List target);
  void resetClip();
  int playerOpen(String path);
  int playerPlay();
  int playerPause();
  int playerSeek(int frame);
  int playerClose();
  PlayerStatus playerStatus();
  void dispose();
}

final class RvEngine extends Opaque {}

final class RvSnapshot extends Struct {
  @Int32()
  external int state;
  @Int32()
  external int deviceRunning;
  @Uint32()
  external int sampleRate;
  @Uint32()
  external int channels;
  @Uint64()
  external int recordedFrames;
  @Uint64()
  external int droppedFrames;
  @Float()
  external double inputPeakDb;
  @Float()
  external double inputRmsDb;
  @Float()
  external double outputPeakDb;
  @Float()
  external double outputRmsDb;
  @Float()
  external double gateGainDb;
  @Float()
  external double compressorGainReductionDb;
  @Int32()
  external int gateOpen;
  @Int32()
  external int clipped;
  @Int32()
  external int lastError;
  @Int32()
  external int reserved;
}

final class RvPlayerStatus extends Struct {
  @Int32()
  external int state;
  @Int32()
  external int lastError;
  @Uint32()
  external int sampleRate;
  @Uint32()
  external int channels;
  @Uint64()
  external int positionFrames;
  @Uint64()
  external int lengthFrames;
}

typedef _AbiVersionNative = Int32 Function();
typedef _AbiVersionDart = int Function();
typedef _ParamInfoNative = Int32 Function(Int32, Pointer<Float>, Pointer<Float>, Pointer<Float>);
typedef _ParamInfoDart = int Function(int, Pointer<Float>, Pointer<Float>, Pointer<Float>);
typedef _CreateNative = Pointer<RvEngine> Function(Uint32);
typedef _CreateDart = Pointer<RvEngine> Function(int);
typedef _DestroyNative = Void Function(Pointer<RvEngine>);
typedef _DestroyDart = void Function(Pointer<RvEngine>);
typedef _EngineIntNative = Int32 Function(Pointer<RvEngine>);
typedef _EngineIntDart = int Function(Pointer<RvEngine>);
typedef _StringOutNative = Int32 Function(Pointer<RvEngine>, Pointer<Utf8>, Int32);
typedef _StringOutDart = int Function(Pointer<RvEngine>, Pointer<Utf8>, int);
typedef _DeviceNameNative = Int32 Function(Pointer<RvEngine>, Int32, Pointer<Utf8>, Int32);
typedef _DeviceNameDart = int Function(Pointer<RvEngine>, int, Pointer<Utf8>, int);
typedef _DeviceDefaultNative = Int32 Function(Pointer<RvEngine>, Int32);
typedef _DeviceDefaultDart = int Function(Pointer<RvEngine>, int);
typedef _StartNative = Int32 Function(Pointer<RvEngine>, Int32, Uint32, Uint32);
typedef _StartDart = int Function(Pointer<RvEngine>, int, int, int);
typedef _StartRecordingNative = Int32 Function(Pointer<RvEngine>, Pointer<Utf8>, Int32);
typedef _StartRecordingDart = int Function(Pointer<RvEngine>, Pointer<Utf8>, int);
typedef _EngineIntArgNative = Int32 Function(Pointer<RvEngine>, Int32);
typedef _EngineIntArgDart = int Function(Pointer<RvEngine>, int);
typedef _SetParamNative = Int32 Function(Pointer<RvEngine>, Int32, Float);
typedef _SetParamDart = int Function(Pointer<RvEngine>, int, double);
typedef _GetParamNative = Float Function(Pointer<RvEngine>, Int32);
typedef _GetParamDart = double Function(Pointer<RvEngine>, int);
typedef _SnapshotNative = Int32 Function(Pointer<RvEngine>, Pointer<RvSnapshot>);
typedef _SnapshotDart = int Function(Pointer<RvEngine>, Pointer<RvSnapshot>);
typedef _WaveformNative = Int32 Function(Pointer<RvEngine>, Pointer<Float>, Int32);
typedef _WaveformDart = int Function(Pointer<RvEngine>, Pointer<Float>, int);
typedef _ResetClipNative = Void Function(Pointer<RvEngine>);
typedef _ResetClipDart = void Function(Pointer<RvEngine>);
typedef _PlayerOpenNative = Int32 Function(Pointer<RvEngine>, Pointer<Utf8>);
typedef _PlayerOpenDart = int Function(Pointer<RvEngine>, Pointer<Utf8>);
typedef _PlayerSeekNative = Int32 Function(Pointer<RvEngine>, Uint64);
typedef _PlayerSeekDart = int Function(Pointer<RvEngine>, int);
typedef _PlayerStatusNative = Int32 Function(Pointer<RvEngine>, Pointer<RvPlayerStatus>);
typedef _PlayerStatusDart = int Function(Pointer<RvEngine>, Pointer<RvPlayerStatus>);
typedef _ProcessOfflineNative = Int32 Function(Pointer<RvEngine>, Pointer<Float>, Uint32, Uint32, Uint32, Int32);
typedef _ProcessOfflineDart = int Function(Pointer<RvEngine>, Pointer<Float>, int, int, int, int);

String resolveEngineLibraryPath({String? overridePath}) {
  final override = overridePath ?? Platform.environment['REVOICE_ENGINE_LIB'];
  if (override != null && override.isNotEmpty) {
    return override;
  }
  if (Platform.isAndroid) {
    return 'libaudio_engine.so';
  }
  if (Platform.isWindows) {
    final bundled = File('${File(Platform.resolvedExecutable).parent.path}\\audio_engine.dll');
    return bundled.existsSync() ? bundled.path : 'audio_engine.dll';
  }
  if (Platform.isLinux) {
    final bundled = File('${File(Platform.resolvedExecutable).parent.path}/lib/libaudio_engine.so');
    return bundled.existsSync() ? bundled.path : 'libaudio_engine.so';
  }
  throw UnsupportedError('Platform ${Platform.operatingSystem} tidak didukung oleh engine audio Revoice.');
}

DynamicLibrary openEngineLibrary({String? overridePath}) =>
    DynamicLibrary.open(resolveEngineLibraryPath(overridePath: overridePath));

typedef _ExportAudioNative = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32, Int32);
typedef _ExportAudioDart = int Function(Pointer<Utf8>, Pointer<Utf8>, int, int);

int exportAudioWithLibrary(String libraryPath, String source, String target, int format, int option) {
  final library = DynamicLibrary.open(libraryPath);
  final export = library.lookupFunction<_ExportAudioNative, _ExportAudioDart>('rv_export_audio');
  final sourcePtr = source.toNativeUtf8(allocator: calloc);
  final targetPtr = target.toNativeUtf8(allocator: calloc);
  try {
    return export(sourcePtr, targetPtr, format, option);
  } finally {
    calloc.free(sourcePtr);
    calloc.free(targetPtr);
  }
}

final class _EngineBindings {
  _EngineBindings(this.library)
      : abiVersion = library.lookupFunction<_AbiVersionNative, _AbiVersionDart>('rv_abi_version'),
        paramInfo = library.lookupFunction<_ParamInfoNative, _ParamInfoDart>('rv_param_info'),
        create = library.lookupFunction<_CreateNative, _CreateDart>('rv_engine_create'),
        destroy = library.lookupFunction<_DestroyNative, _DestroyDart>('rv_engine_destroy'),
        destroyPointer = library.lookup<NativeFunction<_DestroyNative>>('rv_engine_destroy'),
        backendName = library.lookupFunction<_StringOutNative, _StringOutDart>('rv_engine_backend_name'),
        refreshDevices = library.lookupFunction<_EngineIntNative, _EngineIntDart>('rv_engine_refresh_devices'),
        deviceName = library.lookupFunction<_DeviceNameNative, _DeviceNameDart>('rv_engine_device_name'),
        deviceIsDefault =
            library.lookupFunction<_DeviceDefaultNative, _DeviceDefaultDart>('rv_engine_device_is_default'),
        start = library.lookupFunction<_StartNative, _StartDart>('rv_engine_start'),
        stop = library.lookupFunction<_EngineIntNative, _EngineIntDart>('rv_engine_stop'),
        startRecording =
            library.lookupFunction<_StartRecordingNative, _StartRecordingDart>('rv_engine_start_recording'),
        setRecordingPaused =
            library.lookupFunction<_EngineIntArgNative, _EngineIntArgDart>('rv_engine_set_recording_paused'),
        stopRecording = library.lookupFunction<_EngineIntNative, _EngineIntDart>('rv_engine_stop_recording'),
        setParam = library.lookupFunction<_SetParamNative, _SetParamDart>('rv_engine_set_param', isLeaf: true),
        getParam = library.lookupFunction<_GetParamNative, _GetParamDart>('rv_engine_get_param', isLeaf: true),
        getSnapshot =
            library.lookupFunction<_SnapshotNative, _SnapshotDart>('rv_engine_get_snapshot', isLeaf: true),
        readWaveform =
            library.lookupFunction<_WaveformNative, _WaveformDart>('rv_engine_read_waveform', isLeaf: true),
        resetClip = library.lookupFunction<_ResetClipNative, _ResetClipDart>('rv_engine_reset_clip', isLeaf: true),
        playerOpen = library.lookupFunction<_PlayerOpenNative, _PlayerOpenDart>('rv_engine_player_open'),
        playerPlay = library.lookupFunction<_EngineIntNative, _EngineIntDart>('rv_engine_player_play'),
        playerPause = library.lookupFunction<_EngineIntNative, _EngineIntDart>('rv_engine_player_pause'),
        playerSeek = library.lookupFunction<_PlayerSeekNative, _PlayerSeekDart>('rv_engine_player_seek'),
        playerClose = library.lookupFunction<_EngineIntNative, _EngineIntDart>('rv_engine_player_close'),
        playerGetStatus =
            library.lookupFunction<_PlayerStatusNative, _PlayerStatusDart>('rv_engine_player_get_status'),
        processOffline =
            library.lookupFunction<_ProcessOfflineNative, _ProcessOfflineDart>('rv_engine_process_offline');

  final DynamicLibrary library;
  final _AbiVersionDart abiVersion;
  final _ParamInfoDart paramInfo;
  final _CreateDart create;
  final _DestroyDart destroy;
  final Pointer<NativeFunction<_DestroyNative>> destroyPointer;
  final _StringOutDart backendName;
  final _EngineIntDart refreshDevices;
  final _DeviceNameDart deviceName;
  final _DeviceDefaultDart deviceIsDefault;
  final _StartDart start;
  final _EngineIntDart stop;
  final _StartRecordingDart startRecording;
  final _EngineIntArgDart setRecordingPaused;
  final _EngineIntDart stopRecording;
  final _SetParamDart setParam;
  final _GetParamDart getParam;
  final _SnapshotDart getSnapshot;
  final _WaveformDart readWaveform;
  final _ResetClipDart resetClip;
  final _PlayerOpenDart playerOpen;
  final _EngineIntDart playerPlay;
  final _EngineIntDart playerPause;
  final _PlayerSeekDart playerSeek;
  final _EngineIntDart playerClose;
  final _PlayerStatusDart playerGetStatus;
  final _ProcessOfflineDart processOffline;
}

class EngineLoadException implements Exception {
  EngineLoadException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class NativeAudioEngine implements AudioEngineApi, Finalizable {
  NativeAudioEngine._(this._bindings, this._handle)
      : _snapshot = calloc<RvSnapshot>(),
        _playerStatus = calloc<RvPlayerStatus>(),
        _waveform = calloc<Float>(kWaveformReadCapacity),
        _text = calloc<Uint8>(_textCapacity) {
    _finalizer = NativeFinalizer(_bindings.destroyPointer.cast());
    _finalizer.attach(this, _handle.cast(), detach: this);
  }

  factory NativeAudioEngine.open({bool nullBackend = false, String? libraryPath}) {
    final DynamicLibrary library;
    final String resolvedPath;
    try {
      resolvedPath = resolveEngineLibraryPath(overridePath: libraryPath);
      library = DynamicLibrary.open(resolvedPath);
    } on Object catch (error) {
      throw EngineLoadException('Library engine audio tidak dapat dimuat: $error');
    }
    final bindings = _EngineBindings(library);
    final version = bindings.abiVersion();
    if (version != kEngineAbiVersion) {
      throw EngineLoadException('Versi ABI engine tidak cocok: $version (diharapkan $kEngineAbiVersion).');
    }
    final handle = bindings.create(nullBackend ? 1 : 0);
    if (handle == nullptr) {
      throw EngineLoadException('Engine audio gagal diinisialisasi (backend audio tidak tersedia).');
    }
    return NativeAudioEngine._(bindings, handle).._libraryPath = resolvedPath;
  }

  static const int _textCapacity = 512;

  final _EngineBindings _bindings;
  final Pointer<RvEngine> _handle;
  final Pointer<RvSnapshot> _snapshot;
  final Pointer<RvPlayerStatus> _playerStatus;
  final Pointer<Float> _waveform;
  final Pointer<Uint8> _text;
  late final NativeFinalizer _finalizer;
  late final String _libraryPath;
  bool _disposed = false;

  String get libraryPath => _libraryPath;

  void _ensureAlive() {
    if (_disposed) {
      throw StateError('NativeAudioEngine sudah di-dispose.');
    }
  }

  ({double min, double max, double defaultValue})? nativeParamInfo(EngineParam param) {
    final values = calloc<Float>(3);
    try {
      final result = _bindings.paramInfo(param.id, values, values + 1, values + 2);
      if (result != EngineResult.ok) {
        return null;
      }
      return (min: values[0], max: values[1], defaultValue: values[2]);
    } finally {
      calloc.free(values);
    }
  }

  @override
  String get backendName {
    _ensureAlive();
    final length = _bindings.backendName(_handle, _text.cast(), _textCapacity);
    return length > 0 ? _text.cast<Utf8>().toDartString(length: length) : '';
  }

  @override
  List<InputDevice> refreshDevices() {
    _ensureAlive();
    final count = _bindings.refreshDevices(_handle);
    final devices = <InputDevice>[];
    for (var i = 0; i < count; i++) {
      final length = _bindings.deviceName(_handle, i, _text.cast(), _textCapacity);
      final name = length > 0 ? _text.cast<Utf8>().toDartString(length: length) : 'Perangkat ${i + 1}';
      devices.add(InputDevice(index: i, name: name, isDefault: _bindings.deviceIsDefault(_handle, i) != 0));
    }
    return devices;
  }

  @override
  int start({required int deviceIndex, required int sampleRate, required int channels}) {
    _ensureAlive();
    return _bindings.start(_handle, deviceIndex, sampleRate, channels);
  }

  @override
  int stop() {
    _ensureAlive();
    return _bindings.stop(_handle);
  }

  @override
  int startRecording(String path, {SampleFormat format = SampleFormat.pcm16}) {
    _ensureAlive();
    final nativePath = path.toNativeUtf8(allocator: calloc);
    try {
      return _bindings.startRecording(_handle, nativePath, format.code);
    } finally {
      calloc.free(nativePath);
    }
  }

  @override
  int setRecordingPaused(bool paused) {
    _ensureAlive();
    return _bindings.setRecordingPaused(_handle, paused ? 1 : 0);
  }

  @override
  int stopRecording() {
    _ensureAlive();
    return _bindings.stopRecording(_handle);
  }

  @override
  int setParam(EngineParam param, double value) {
    _ensureAlive();
    return _bindings.setParam(_handle, param.id, param.clamp(value));
  }

  @override
  double getParam(EngineParam param) {
    _ensureAlive();
    return _bindings.getParam(_handle, param.id);
  }

  @override
  EngineSnapshot snapshot() {
    _ensureAlive();
    if (_bindings.getSnapshot(_handle, _snapshot) != EngineResult.ok) {
      return EngineSnapshot.idle;
    }
    final s = _snapshot.ref;
    return EngineSnapshot(
      state: EngineState.fromCode(s.state),
      deviceRunning: s.deviceRunning != 0,
      sampleRate: s.sampleRate,
      channels: s.channels,
      recordedFrames: s.recordedFrames,
      droppedFrames: s.droppedFrames,
      inputPeakDb: s.inputPeakDb,
      inputRmsDb: s.inputRmsDb,
      outputPeakDb: s.outputPeakDb,
      outputRmsDb: s.outputRmsDb,
      gateGainDb: s.gateGainDb,
      gainReductionDb: s.compressorGainReductionDb,
      gateOpen: s.gateOpen != 0,
      clipped: s.clipped != 0,
      lastError: s.lastError,
    );
  }

  @override
  int readWaveform(Float32List target) {
    _ensureAlive();
    final capacity = target.length < kWaveformReadCapacity ? target.length : kWaveformReadCapacity;
    if (capacity == 0) {
      return 0;
    }
    final count = _bindings.readWaveform(_handle, _waveform, capacity);
    if (count > 0) {
      target.setRange(0, count, _waveform.asTypedList(count));
    }
    return count;
  }

  @override
  void resetClip() {
    _ensureAlive();
    _bindings.resetClip(_handle);
  }

  @override
  int playerOpen(String path) {
    _ensureAlive();
    final nativePath = path.toNativeUtf8(allocator: calloc);
    try {
      return _bindings.playerOpen(_handle, nativePath);
    } finally {
      calloc.free(nativePath);
    }
  }

  @override
  int playerPlay() {
    _ensureAlive();
    return _bindings.playerPlay(_handle);
  }

  @override
  int playerPause() {
    _ensureAlive();
    return _bindings.playerPause(_handle);
  }

  @override
  int playerSeek(int frame) {
    _ensureAlive();
    return _bindings.playerSeek(_handle, frame < 0 ? 0 : frame);
  }

  @override
  int playerClose() {
    _ensureAlive();
    return _bindings.playerClose(_handle);
  }

  @override
  PlayerStatus playerStatus() {
    _ensureAlive();
    if (_bindings.playerGetStatus(_handle, _playerStatus) != EngineResult.ok) {
      return PlayerStatus.closed;
    }
    final s = _playerStatus.ref;
    return PlayerStatus(
      state: PlayerState.fromCode(s.state),
      lastError: s.lastError,
      sampleRate: s.sampleRate,
      channels: s.channels,
      positionFrames: s.positionFrames,
      lengthFrames: s.lengthFrames,
    );
  }

  int processOffline(Float32List interleaved, {required int channels, required int sampleRate, bool reset = false}) {
    _ensureAlive();
    if (channels <= 0 || interleaved.length % channels != 0) {
      return EngineResult.invalidArgument;
    }
    final buffer = calloc<Float>(interleaved.isEmpty ? 1 : interleaved.length);
    try {
      final view = buffer.asTypedList(interleaved.length);
      view.setAll(0, interleaved);
      final result = _bindings.processOffline(
        _handle,
        buffer,
        interleaved.length ~/ channels,
        channels,
        sampleRate,
        reset ? 1 : 0,
      );
      interleaved.setAll(0, view);
      return result;
    } finally {
      calloc.free(buffer);
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _finalizer.detach(this);
    _bindings.destroy(_handle);
    calloc.free(_snapshot);
    calloc.free(_playerStatus);
    calloc.free(_waveform);
    calloc.free(_text);
  }
}
