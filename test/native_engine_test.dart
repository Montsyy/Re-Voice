import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/audio_export.dart';
import 'package:revoice/state/effect_settings.dart';
import 'package:revoice/state/recordings_repository.dart';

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

  group('Ekspor audio (FFI)', skip: skip, () {
    late Directory temp;

    setUp(() => temp = Directory.systemTemp.createTempSync('revoice_ffi_export_'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('mengonversi WAV ke FLAC, Opus, dan WAV 24-bit lewat isolate', () async {
      final source = p.join(temp.path, 'sumber.wav');
      final samples = Int16List(48000);
      for (var i = 0; i < samples.length; i++) {
        samples[i] = (math.sin(2 * math.pi * 440 * i / 48000) * 12000).round();
      }
      final header = ByteData(44)
        ..setUint32(0, 0x46464952, Endian.little)
        ..setUint32(4, 36 + samples.lengthInBytes, Endian.little)
        ..setUint32(8, 0x45564157, Endian.little)
        ..setUint32(12, 0x20746d66, Endian.little)
        ..setUint32(16, 16, Endian.little)
        ..setUint16(20, 1, Endian.little)
        ..setUint16(22, 1, Endian.little)
        ..setUint32(24, 48000, Endian.little)
        ..setUint32(28, 96000, Endian.little)
        ..setUint16(32, 2, Endian.little)
        ..setUint16(34, 16, Endian.little)
        ..setUint32(36, 0x61746164, Endian.little)
        ..setUint32(40, samples.lengthInBytes, Endian.little);
      File(source).writeAsBytesSync([...header.buffer.asUint8List(), ...samples.buffer.asUint8List()]);
      final file = File(source);
      final item = RecordingInfo(
        path: source,
        sizeBytes: file.lengthSync(),
        modified: file.lastModifiedSync(),
        audio: await readAudioInfo(file),
      );
      final exporter = AudioExporter(NativeAudioConverter(library!));

      final flac = p.join(temp.path, 'hasil.flac');
      await exporter.exportTo(item, const ExportOptions(format: ExportFormat.flac), flac);
      final flacBytes = File(flac).readAsBytesSync();
      expect(String.fromCharCodes(flacBytes.sublist(0, 4)), 'fLaC');
      expect(flacBytes.length, lessThan(file.lengthSync()));

      final opus = p.join(temp.path, 'hasil.opus');
      await exporter.exportTo(item, const ExportOptions(format: ExportFormat.opus, opusBitrateKbps: 64), opus);
      final opusBytes = File(opus).readAsBytesSync();
      expect(String.fromCharCodes(opusBytes.sublist(0, 4)), 'OggS');
      expect(opusBytes.length, lessThan(file.lengthSync() ~/ 8));

      final wav24 = p.join(temp.path, 'hasil.wav');
      await exporter.exportTo(item, const ExportOptions(format: ExportFormat.wav24), wav24);
      final info = await readWavInfo(File(wav24));
      expect(info!.bitsPerSample, 24);
      expect(info.frames, 48000);

      expect(
        () => exporter.exportTo(item, const ExportOptions(format: ExportFormat.flac), p.join(temp.path, 'x', 'y.flac')),
        throwsA(isA<ExportException>()),
      );
    });
  });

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
        double f32(double value) => Float32List.fromList([value])[0];
        expect(info!.min, f32(param.min), reason: param.name);
        expect(info.max, f32(param.max), reason: param.name);
        expect(info.defaultValue, f32(param.defaultValue), reason: param.name);
        expect(engine.getParam(param), f32(param.defaultValue), reason: param.name);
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

    test('pemrosesan offline: EQ native cocok dengan kurva respons Dart', () {
      final settings = EffectSettings.defaults().withValues(eqCurve(mid: 6, midFreq: 1000, midQ: 2, low: -6, lowFreq: 200));
      for (final param in EffectKind.equalizer.params) {
        engine.setParam(param, settings[param]);
      }
      engine.setParam(EngineParam.eqEnabled, 1);
      const rate = 48000;
      for (final hz in [100.0, 1000.0, 5000.0]) {
        final samples = Float32List(rate);
        for (var i = 0; i < samples.length; i++) {
          samples[i] = 0.1 * math.sin(2 * math.pi * hz * i / rate);
        }
        expect(engine.processOffline(samples, channels: 1, sampleRate: rate, reset: true), EngineResult.ok);
        final measured = 20 * math.log(peakOf(samples, rate ~/ 2) / 0.1) / math.ln10;
        expect(measured, closeTo(eqResponseDb(settings, hz), 0.15), reason: '$hz Hz');
      }
    });

    test('monitoring: ON/OFF lewat FFI dan perangkat platform tidak didukung di backend null', () async {
      expect(
        engine.startPlatformDevice(platformId: 5, sampleRate: 48000, channels: 1),
        EngineResult.unsupported,
      );
      expect(engine.setMonitor(enabled: true, gainDb: -6), EngineResult.ok);
      expect(engine.snapshot().monitorState, MonitorState.off);
      expect(engine.start(deviceIndex: kDefaultDeviceIndex, sampleRate: 48000, channels: 1), EngineResult.ok);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final running = engine.snapshot();
      expect(running.monitorState, MonitorState.running);
      expect(running.monitorLatencyMs, inInclusiveRange(10, 200));
      expect(engine.setMonitor(enabled: false, gainDb: 0), EngineResult.ok);
      expect(engine.snapshot().monitorState, MonitorState.off);
      expect(engine.stop(), EngineResult.ok);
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

    test('rekam langsung ke Opus dan FLAC, lalu info, peaks, dan trim lewat isolate', () async {
      expect(engine.start(deviceIndex: kDefaultDeviceIndex, sampleRate: 48000, channels: 1), EngineResult.ok);
      final opus = p.join(temp.path, 'uji.opus');
      expect(engine.startRecording(opus, format: AudioFormat.opus, option: 24), EngineResult.ok);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(engine.stopRecording(), EngineResult.ok);
      final flac = p.join(temp.path, 'uji.flac');
      expect(engine.startRecording(flac, format: AudioFormat.flac, option: 16), EngineResult.ok);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(engine.stopRecording(), EngineResult.ok);
      expect(engine.stop(), EngineResult.ok);

      final opusInfo = (await readAudioInfo(File(opus)))!;
      expect(opusInfo.container, AudioContainer.opus);
      expect(opusInfo.inputSampleRate, 48000);
      expect(opusInfo.duration, isNotNull);
      final flacInfo = (await readAudioInfo(File(flac)))!;
      expect(flacInfo.container, AudioContainer.flac);
      expect(flacInfo.bitsPerSample, 16);
      expect(flacInfo.duration!.inMilliseconds, greaterThan(100));

      final converter = NativeAudioConverter(library!);
      final native = (await converter.info(flac))!;
      expect(native.container, AudioContainer.flac);
      expect(native.sampleRate, 48000);
      expect(native.lengthFrames, flacInfo.frames);
      final peaks = (await converter.peaks(flac, 64))!;
      expect(peaks.length, 64);
      expect(await converter.info(p.join(temp.path, 'tidak-ada.wav')), isNull);

      final trimmed = p.join(temp.path, 'potong.flac');
      final half = native.lengthFrames ~/ 2;
      expect(
        await converter.trim(
          source: flac,
          target: trimmed,
          startFrame: 0,
          endFrame: half,
          formatCode: AudioFormat.flac.code,
          option: 16,
        ),
        EngineResult.ok,
      );
      expect((await converter.info(trimmed))!.lengthFrames, half);
      expect(
        await converter.trim(
          source: flac,
          target: trimmed,
          startFrame: 10,
          endFrame: 10,
          formatCode: AudioFormat.flac.code,
          option: 16,
        ),
        EngineResult.invalidArgument,
      );

      expect(engine.playerOpen(opus), EngineResult.ok);
      expect(engine.playerStatus().sampleRate, 48000);
      expect(engine.playerClose(), EngineResult.ok);
    });

    test('API transkrip: status, bahasa, dan model tidak valid', () async {
      expect(engine.transcriberStatus().modelState, ModelState.none);
      expect(engine.setLiveTranscription(enabled: true, language: 'xx-tidak-ada'), EngineResult.invalidArgument);
      expect(engine.setLiveTranscription(enabled: false, language: 'id'), EngineResult.ok);
      expect(engine.readTranscript(), isEmpty);
      expect(engine.transcribeFile(p.join(temp.path, 'a.wav'), language: 'id'), EngineResult.invalidState);
      expect(engine.cancelTranscription(), EngineResult.ok);
      if (!engine.transcriptionAvailable) {
        expect(engine.loadTranscriptionModel(p.join(temp.path, 'model.bin')), EngineResult.unsupported);
        return;
      }
      final bogus = File(p.join(temp.path, 'model.bin'))..writeAsBytesSync(List<int>.filled(4096, 7));
      expect(engine.loadTranscriptionModel(bogus.path), EngineResult.ok);
      var status = engine.transcriberStatus();
      for (var i = 0; i < 200 && status.modelState == ModelState.loading; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        status = engine.transcriberStatus();
      }
      expect(status.modelState, ModelState.failed);
      expect(status.modelError, isNot(EngineResult.ok));
      expect(status.sessionActive, isFalse);
      expect(engine.unloadTranscriptionModel(), EngineResult.ok);
      expect(engine.transcriberStatus().modelState, ModelState.none);
    });

    final testModel = Platform.environment['REVOICE_WHISPER_TEST_MODEL'];
    test(
      'transkrip file dengan model uji whisper berjalan sampai selesai',
      skip: testModel == null || !File(testModel).existsSync() ? 'REVOICE_WHISPER_TEST_MODEL tidak diset.' : false,
      () async {
        if (!engine.transcriptionAvailable) {
          return;
        }
        expect(engine.loadTranscriptionModel(testModel!), EngineResult.ok);
        var status = engine.transcriberStatus();
        for (var i = 0; i < 500 && status.modelState == ModelState.loading; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          status = engine.transcriberStatus();
        }
        expect(status.modelState, ModelState.ready);
        final source = p.join(temp.path, 'nada.wav');
        final samples = Int16List(16000 * 3);
        for (var i = 0; i < samples.length; i++) {
          samples[i] = (8000 * math.sin(2 * math.pi * 220 * i / 16000)).round();
        }
        final header = ByteData(44)
          ..setUint32(0, 0x46464952, Endian.little)
          ..setUint32(4, 36 + samples.lengthInBytes, Endian.little)
          ..setUint32(8, 0x45564157, Endian.little)
          ..setUint32(12, 0x20746d66, Endian.little)
          ..setUint32(16, 16, Endian.little)
          ..setUint16(20, 1, Endian.little)
          ..setUint16(22, 1, Endian.little)
          ..setUint32(24, 16000, Endian.little)
          ..setUint32(28, 32000, Endian.little)
          ..setUint16(32, 2, Endian.little)
          ..setUint16(34, 16, Endian.little)
          ..setUint32(36, 0x61746164, Endian.little)
          ..setUint32(40, samples.lengthInBytes, Endian.little);
        File(source).writeAsBytesSync([...header.buffer.asUint8List(), ...samples.buffer.asUint8List()]);
        expect(engine.transcribeFile(source, language: 'en'), EngineResult.ok);
        status = engine.transcriberStatus();
        for (var i = 0; i < 3000 && status.sessionActive; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          status = engine.transcriberStatus();
        }
        expect(status.sessionActive, isFalse);
        expect(status.processed.inMilliseconds, greaterThan(2500));
        expect(engine.readTranscript().length, status.segmentCount);
      },
    );
  });
}
