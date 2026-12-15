import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:re_voice/ffi/audio_bindings.dart';
import 'package:re_voice/state/recordings_repository.dart';

String? findEngineLibrary() {
  final fromEnv = Platform.environment['REVOICE_ENGINE_LIB'];
  if (fromEnv != null && File(fromEnv).existsSync()) {
    return fromEnv;
  }
  final candidates = [
    p.join('build', 'native', 'libaudio_engine.so'),
    p.join('build', 'native', 'audio_engine.dll'),
    p.join('build', 'native', 'Release', 'audio_engine.dll'),
    p.join('build', 'native', 'libaudio_engine.dylib'),
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) {
      return File(candidate).absolute.path;
    }
  }
  return null;
}

double peakOf(Float32List samples, int from) {
  var peak = 0.0;
  for (var i = from; i < samples.length; i++) {
    peak = math.max(peak, samples[i].abs());
  }
  return peak;
}

void main() {
  final library = findEngineLibrary();
  final skip = library == null ? 'Library native belum dibangun (cmake --build build/native).' : false;

  group('NativeAudioEngine (FFI, backend null)', skip: skip, () {
    late NativeAudioEngine engine;
    late Directory temp;

    setUp(() {
      engine = NativeAudioEngine.open(nullBackend: true, libraryPath: library);
      temp = Directory.systemTemp.createTempSync('revoice_ffi_');
    });

    tearDown(() {
      engine.dispose();
      if (temp.existsSync()) {
        temp.deleteSync(recursive: true);
      }
    });

    test('tabel parameter Dart identik dengan tabel native', () {
      for (final param in EngineParam.values) {
        final info = engine.nativeParamInfo(param);
        expect(info, isNotNull, reason: param.name);
        expect(info!.min, param.min, reason: param.name);
        expect(info.max, param.max, reason: param.name);
        expect(info.defaultValue, param.defaultValue, reason: param.name);
        expect(engine.getParam(param), param.defaultValue, reason: param.name);
      }
    });

    test('backend null dan enumerasi perangkat', () {
      expect(engine.backendName, 'Null');
      expect(engine.refreshDevices(), isNotEmpty);
    });

    test('setParam melakukan clamp di sisi native', () {
      expect(engine.setParam(EngineParam.gainDb, 100), EngineResult.ok);
      expect(engine.getParam(EngineParam.gainDb), 24);
      expect(engine.setParam(EngineParam.compRatio, 0), EngineResult.ok);
      expect(engine.getParam(EngineParam.compRatio), 1);
    });

    test('pemrosesan offline: gain +6 dB menggandakan amplitudo', () {
      engine.setParam(EngineParam.gainDb, 6.0206);
      const rate = 48000;
      final samples = Float32List(rate);
      for (var i = 0; i < samples.length; i++) {
        samples[i] = 0.25 * math.sin(2 * math.pi * 1000 * i / rate);
      }
      expect(engine.processOffline(samples, channels: 1, sampleRate: rate, reset: true), EngineResult.ok);
      expect(peakOf(samples, rate ~/ 2), closeTo(0.5, 0.002));
    });

    test('rekam dengan backend null menghasilkan WAV 16-bit yang dapat diputar', () async {
      expect(engine.start(deviceIndex: kDefaultDeviceIndex, sampleRate: 44100, channels: 1), EngineResult.ok);
      final path = p.join(temp.path, 'uji.wav');
      expect(engine.startRecording(path), EngineResult.ok);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final snapshot = engine.snapshot();
      expect(snapshot.state, EngineState.recording);
      expect(snapshot.sampleRate, 44100);
      expect(snapshot.recordedFrames, greaterThan(0));
      final waveform = Float32List(kWaveformReadCapacity);
      expect(engine.readWaveform(waveform), greaterThan(10));
      expect(engine.stopRecording(), EngineResult.ok);
      expect(engine.stop(), EngineResult.ok);

      final info = await readWavInfo(File(path));
      expect(info, isNotNull);
      expect(info!.sampleRate, 44100);
      expect(info.channels, 1);
      expect(info.bitsPerSample, 16);
      expect(info.frames, greaterThan(4410));

      expect(engine.playerOpen(path), EngineResult.ok);
      final status = engine.playerStatus();
      expect(status.state, PlayerState.paused);
      expect(status.lengthFrames, info.frames);
      expect(engine.playerClose(), EngineResult.ok);
    });
  });
}
