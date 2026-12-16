import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/model_downloader.dart';
import 'package:revoice/state/playback_controller.dart';
import 'package:revoice/state/recorder_controller.dart';
import 'package:revoice/state/recordings_repository.dart';
import 'package:revoice/state/settings_store.dart';
import 'package:revoice/state/transcript.dart';
import 'package:revoice/state/transcription_controller.dart';
import 'package:revoice/state/transcription_settings.dart';
import 'package:revoice/ui/trim_editor_page.dart';

import 'support/fakes.dart';

class Rig {
  Rig({TranscriptionSettings? settings})
      : engine = FakeAudioEngine(),
        root = Directory.systemTemp.createTempSync('revoice_tr_'),
        downloader = FakeModelDownloader() {
    store = MemorySettingsStore(transcription: settings);
    repository = RecordingsRepository(resolveDirectory: () async => Directory(p.join(root.path, 'rec')));
    playback = PlaybackController(engine: engine);
    recorder = RecorderController(
      engine: engine,
      settingsStore: store,
      repository: repository,
      platform: FakePlatformBridge(),
      playback: playback,
      now: () => DateTime(2026, 12, 16, 9, 0, 0),
      saveDelay: Duration.zero,
    );
    controller = TranscriptionController(
      engine: engine,
      settingsStore: store,
      repository: repository,
      recorder: recorder,
      modelDirectory: () async => Directory(p.join(root.path, 'models')),
      downloader: downloader,
      pollInterval: const Duration(milliseconds: 5),
      now: () => DateTime(2026, 12, 16, 9, 0, 0),
    );
  }

  final FakeAudioEngine engine;
  final Directory root;
  final FakeModelDownloader downloader;
  late final MemorySettingsStore store;
  late final RecordingsRepository repository;
  late final PlaybackController playback;
  late final RecorderController recorder;
  late final TranscriptionController controller;

  Future<void> installModel(TranscriptionModel model) async {
    final file = File(p.join(root.path, 'models', model.fileName));
    await file.parent.create(recursive: true);
    final bytes = Uint8List(2 << 20)..setAll(0, kGgmlMagic);
    await file.writeAsBytes(bytes);
  }

  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 400 && !condition(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(condition(), isTrue);
  }

  Future<void> dispose() async {
    controller.dispose();
    await recorder.shutdown();
    recorder.dispose();
    playback.dispose();
    repository.dispose();
    root.deleteSync(recursive: true);
  }
}

void main() {
  group('Transcript', () {
    const transcript = Transcript(
      segments: [
        TranscriptSegment(start: Duration(milliseconds: 500), end: Duration(milliseconds: 2500), text: 'Halo.'),
        TranscriptSegment(start: Duration(seconds: 3), end: Duration(seconds: 3), text: '  '),
        TranscriptSegment(start: Duration(seconds: 61), end: Duration(milliseconds: 63250), text: 'Apa kabar?'),
      ],
      language: 'id',
      model: 'base',
    );

    test('teks biasa, teks berwaktu, dan SRT', () {
      expect(transcript.toPlainText(), 'Halo. Apa kabar?');
      expect(transcript.toTimedText(), '[00:00] Halo.\n[01:01] Apa kabar?');
      expect(
        transcript.toSrt(),
        '1\n00:00:00,500 --> 00:00:02,500\nHalo.\n\n2\n00:01:01,000 --> 00:01:03,250\nApa kabar?\n\n',
      );
      expect(formatTranscriptTime(const Duration(hours: 1, minutes: 2, seconds: 3)), '1:02:03');
    });

    test('JSON bolak-balik dan data rusak diabaikan', () {
      final restored = Transcript.fromJson(transcript.toJson())!;
      expect(restored.segments, transcript.segments);
      expect(restored.language, 'id');
      final partial = Transcript.fromJson({
        'segments': [
          {'start': 0, 'end': 10, 'text': 'ok'},
          {'start': 20, 'end': 10, 'text': 'mundur'},
          'sampah',
        ],
      })!;
      expect(partial.segments, hasLength(1));
      expect(Transcript.fromJson('x'), isNull);
    });

    test('clipped menggeser waktu dan memotong segmen di tepi', () {
      final clipped = transcript.clipped(const Duration(seconds: 1), const Duration(seconds: 62));
      expect(clipped.segments.first.start, Duration.zero);
      expect(clipped.segments.first.end, const Duration(milliseconds: 1500));
      expect(clipped.segments.last.start, const Duration(seconds: 60));
      expect(clipped.segments.last.end, const Duration(seconds: 61));
      expect(transcript.clipped(const Duration(seconds: 4), const Duration(seconds: 60)).isEmpty, isTrue);
    });

    test('sidecar disimpan, dipindah, dan dihapus', () async {
      final dir = Directory.systemTemp.createTempSync('revoice_sidecar_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final audio = p.join(dir.path, 'a.opus');
      await TranscriptStore.save(audio, transcript);
      expect(File('$audio.transcript.json').existsSync(), isTrue);
      expect((await TranscriptStore.load(audio))!.toPlainText(), 'Halo. Apa kabar?');
      final moved = p.join(dir.path, 'b.opus');
      await TranscriptStore.move(audio, moved);
      expect(await TranscriptStore.load(audio), isNull);
      expect(await TranscriptStore.load(moved), isNotNull);
      await TranscriptStore.delete(moved);
      expect(File('$moved.transcript.json').existsSync(), isFalse);
    });
  });

  group('TranscriptionSettings', () {
    test('JSON dan nilai tidak dikenal kembali ke bawaan', () {
      const settings = TranscriptionSettings(liveEnabled: true, language: 'en', model: TranscriptionModel.small);
      expect(TranscriptionSettings.fromJson(settings.toJson()), settings);
      final fallback = TranscriptionSettings.fromJson({'liveEnabled': 'ya', 'language': 'xx', 'model': 'huge'})!;
      expect(fallback, const TranscriptionSettings());
      expect(TranscriptionModel.base.downloadUri.toString(),
          'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base-q5_1.bin');
    });
  });

  group('TranscriptionController', () {
    late Rig rig;

    tearDown(() => rig.dispose());

    test('mengunduh model, memuat, dan menyimpan transkrip langsung', () async {
      rig = Rig();
      await rig.recorder.initialize();
      await rig.controller.initialize();
      expect(rig.controller.available, isTrue);
      expect(rig.controller.modelInstalled, isFalse);

      await rig.controller.setLiveEnabled(true);
      expect(rig.engine.liveEnabled, isTrue);
      expect(rig.store.transcription!.liveEnabled, isTrue);

      final download = rig.controller.downloadModel();
      await rig.waitFor(() => rig.engine.modelState == ModelState.loading);
      expect(await download, isTrue);
      expect(rig.controller.modelInstalled, isTrue);
      rig.engine.completeModelLoad();
      await rig.waitFor(() => rig.controller.modelReady);

      expect(await rig.recorder.startRecording(), isTrue);
      expect(rig.controller.phase, TranscriptionPhase.live);
      final path = rig.recorder.activeRecordingPath!;
      rig.engine.addTranscript('Satu.', Duration.zero, const Duration(seconds: 1));
      await rig.waitFor(() => rig.controller.segments.length == 1);
      rig.engine.advance(const Duration(seconds: 2));
      await rig.recorder.stopRecording();
      expect(rig.controller.phase, TranscriptionPhase.live);
      rig.engine.addTranscript('Dua.', const Duration(seconds: 1), const Duration(seconds: 2));
      rig.engine.finishTranscriberSession();
      await rig.waitFor(() => rig.controller.phase == TranscriptionPhase.idle);
      await rig.waitFor(() => File(TranscriptStore.sidecarPath(path)).existsSync());
      final saved = (await TranscriptStore.load(path))!;
      expect(saved.toPlainText(), 'Satu. Dua.');
      expect(saved.language, 'id');
      expect(saved.model, 'base');
      final info = await rig.repository.load(path);
      expect(info!.hasTranscript, isTrue);
    });

    test('rekaman kosong yang dibuang tidak meninggalkan sidecar', () async {
      rig = Rig(settings: const TranscriptionSettings(liveEnabled: true));
      await rig.installModel(TranscriptionModel.base);
      await rig.recorder.initialize();
      await rig.controller.initialize();
      await rig.waitFor(() => rig.engine.modelState == ModelState.loading);
      rig.engine.completeModelLoad();
      await rig.waitFor(() => rig.controller.modelReady);
      await rig.recorder.startRecording();
      final path = rig.recorder.activeRecordingPath!;
      rig.engine.addTranscript('Hilang.', Duration.zero, const Duration(seconds: 1));
      await rig.recorder.stopRecording();
      rig.engine.finishTranscriberSession();
      await rig.waitFor(() => rig.controller.phase == TranscriptionPhase.idle);
      expect(File(path).existsSync(), isFalse);
      expect(File(TranscriptStore.sidecarPath(path)).existsSync(), isFalse);
    });

    test('model belum siap saat mulai merekam memberi pemberitahuan', () async {
      rig = Rig(settings: const TranscriptionSettings(liveEnabled: true));
      await rig.recorder.initialize();
      await rig.controller.initialize();
      await rig.recorder.startRecording();
      expect(rig.controller.phase, TranscriptionPhase.idle);
      expect(rig.controller.notice, contains('belum diunduh'));
    });

    test('transkrip file melaporkan progres, bisa dibatalkan, dan menyimpan hasil', () async {
      rig = Rig();
      await rig.installModel(TranscriptionModel.base);
      await rig.recorder.initialize();
      await rig.controller.initialize();
      final dir = await rig.repository.directory();
      final source = p.join(dir.path, 'Kelas.wav');
      writeTestWav(source, frames: 48000 * 10);
      final item = (await rig.repository.load(source))!;

      final first = rig.controller.transcribeFile(item);
      await rig.waitFor(() => rig.engine.modelState == ModelState.loading);
      rig.engine.completeModelLoad();
      await rig.waitFor(() => rig.engine.fileTranscriptions.isNotEmpty);
      expect(rig.engine.fileTranscriptions.single, (source, 'id'));
      rig.engine.transcribedProcessed = const Duration(seconds: 5);
      await rig.waitFor(() => rig.controller.fileProgress == 0.5);
      expect(() => rig.controller.transcribeFile(item), throwsA(isA<TranscriptionException>()));
      rig.controller.cancelFile();
      expect(await first, isNull);
      expect(File(TranscriptStore.sidecarPath(source)).existsSync(), isFalse);

      final second = rig.controller.transcribeFile(item);
      await rig.waitFor(() => rig.engine.fileTranscriptions.length == 2);
      rig.engine.addTranscript('Materi hari ini.', Duration.zero, const Duration(seconds: 2));
      rig.engine.finishTranscriberSession();
      final transcript = await second;
      expect(transcript!.toPlainText(), 'Materi hari ini.');
      expect((await TranscriptStore.load(source))!.segments, hasLength(1));
    });

    test('gagal memuat model dilaporkan', () async {
      rig = Rig();
      await rig.installModel(TranscriptionModel.tiny);
      await rig.recorder.initialize();
      await rig.controller.initialize();
      await rig.controller.selectModel(TranscriptionModel.tiny);
      final loading = rig.controller.ensureModelLoaded();
      await rig.waitFor(() => rig.engine.modelState == ModelState.loading);
      rig.engine.completeModelLoad(success: false);
      expect(await loading, isFalse);
      expect(rig.controller.modelState, ModelState.failed);
      expect(rig.controller.modelError, contains('tidak dapat dimuat'));
    });

    test('unduhan gagal, dibatalkan, atau tidak valid ditangani', () async {
      rig = Rig();
      await rig.recorder.initialize();
      await rig.controller.initialize();
      rig.downloader.error = const DownloadException('Server membalas 404.');
      expect(await rig.controller.downloadModel(), isFalse);
      expect(rig.controller.downloadError, 'Server membalas 404.');
      rig.downloader.error = null;
      rig.downloader.valid = false;
      expect(await rig.controller.downloadModel(), isFalse);
      expect(rig.controller.downloadError, contains('bukan model'));
      expect(File(p.join(rig.root.path, 'models', TranscriptionModel.base.fileName)).existsSync(), isFalse);
      rig.downloader.valid = true;
      rig.downloader.gate = Completer<void>();
      final pending = rig.controller.downloadModel();
      await rig.waitFor(() => rig.controller.downloading == TranscriptionModel.base);
      rig.controller.cancelDownload();
      rig.downloader.gate!.complete();
      expect(await pending, isFalse);
      expect(rig.controller.downloadError, isNull);
      expect(rig.controller.modelInstalled, isFalse);
    });

    test('model yang terpasang bisa dihapus', () async {
      rig = Rig();
      await rig.installModel(TranscriptionModel.small);
      await rig.recorder.initialize();
      await rig.controller.initialize();
      expect(rig.controller.isInstalled(TranscriptionModel.small), isTrue);
      expect(await rig.controller.deleteModel(TranscriptionModel.small), isTrue);
      expect(rig.controller.isInstalled(TranscriptionModel.small), isFalse);
    });

    test('transkrip tidak tersedia di CPU yang tidak didukung', () async {
      rig = Rig(settings: const TranscriptionSettings(liveEnabled: true));
      rig.engine.transcriptionSupported = false;
      await rig.recorder.initialize();
      await rig.controller.initialize();
      expect(rig.controller.available, isFalse);
      expect(await rig.controller.ensureModelLoaded(), isFalse);
      expect(rig.engine.liveEnabled, isFalse);
    });
  });

  group('pemangkasan', () {
    late Directory dir;
    late RecordingsRepository repository;
    late PlaybackController playback;
    late FakeAudioEngine engine;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('revoice_trim_');
      repository = RecordingsRepository(resolveDirectory: () async => dir);
      engine = FakeAudioEngine();
      playback = PlaybackController(engine: engine);
    });

    tearDown(() {
      playback.dispose();
      repository.dispose();
      dir.deleteSync(recursive: true);
    });

    test('timpa asli mengganti file dan memangkas transkrip', () async {
      final source = p.join(dir.path, 'Podcast.wav');
      writeTestWav(source, frames: 48000 * 10);
      await TranscriptStore.save(
        source,
        const Transcript(
          segments: [
            TranscriptSegment(start: Duration(seconds: 1), end: Duration(seconds: 2), text: 'Buang.'),
            TranscriptSegment(start: Duration(seconds: 4), end: Duration(seconds: 6), text: 'Simpan.'),
          ],
        ),
      );
      final item = (await repository.load(source))!;
      expect(playback.play(source), isNull);
      final converter = FakeAudioConverter();
      final result = await saveTrimmedRecording(
        converter: converter,
        repository: repository,
        playback: playback,
        item: item,
        startFrame: 48000 * 3,
        endFrame: 48000 * 7,
        sampleRate: 48000,
        mode: TrimSaveMode.overwrite,
      );
      expect(result.path, source);
      expect(playback.currentPath, isNull);
      expect(converter.trims.single.target, '$source.trim.tmp');
      expect(File('$source.trim.tmp').existsSync(), isFalse);
      expect(File('$source.trim.bak').existsSync(), isFalse);
      final updated = (await repository.load(source))!;
      expect(updated.duration, const Duration(seconds: 4));
      final transcript = (await TranscriptStore.load(source))!;
      expect(transcript.segments.single.text, 'Simpan.');
      expect(transcript.segments.single.start, const Duration(seconds: 1));
    });

    test('kegagalan konversi tidak menyentuh file asli', () async {
      final source = p.join(dir.path, 'Asli.wav');
      writeTestWav(source, frames: 48000);
      final before = File(source).readAsBytesSync();
      final item = (await repository.load(source))!;
      await expectLater(
        saveTrimmedRecording(
          converter: FakeAudioConverter(result: EngineResult.fileWrite),
          repository: repository,
          playback: playback,
          item: item,
          startFrame: 0,
          endFrame: 24000,
          sampleRate: 48000,
          mode: TrimSaveMode.overwrite,
        ),
        throwsA(anything),
      );
      expect(File(source).readAsBytesSync(), before);
      expect(dir.listSync().map((e) => p.basename(e.path)), ['Asli.wav']);
    });

    test('opsi format mengikuti rekaman asli', () {
      RecordingInfo info(AudioInfo audio, int size) =>
          RecordingInfo(path: '/x/a', sizeBytes: size, modified: DateTime(2026), audio: audio);
      const opus = AudioInfo(container: AudioContainer.opus, sampleRate: 48000, channels: 1, frames: 48000 * 10);
      expect(trimOptionFor(info(opus, 40000)), 32);
      const flac24 = AudioInfo(
        container: AudioContainer.flac,
        sampleRate: 48000,
        channels: 2,
        frames: 48000,
        bitsPerSample: 24,
      );
      expect(trimOptionFor(info(flac24, 1000)), 24);
      const wav = AudioInfo(container: AudioContainer.wav, sampleRate: 48000, channels: 1, frames: 1, bitsPerSample: 16, formatTag: 1);
      expect(trimOptionFor(info(wav, 100)), 0);
    });
  });

  group('info audio FLAC dan Opus', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('revoice_info_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('STREAMINFO FLAC dibaca', () async {
      final bytes = BytesBuilder()
        ..add('fLaC'.codeUnits)
        ..add([0x80, 0, 0, 34]);
      final info = Uint8List(34);
      const rate = 44100;
      const channels = 2;
      const bits = 24;
      const total = 441000;
      info[10] = (rate >> 12) & 0xFF;
      info[11] = (rate >> 4) & 0xFF;
      info[12] = ((rate & 0x0F) << 4) | ((channels - 1) << 1) | (((bits - 1) >> 4) & 0x01);
      info[13] = (((bits - 1) & 0x0F) << 4) | ((total >> 32) & 0x0F);
      info[14] = (total >> 24) & 0xFF;
      info[15] = (total >> 16) & 0xFF;
      info[16] = (total >> 8) & 0xFF;
      info[17] = total & 0xFF;
      bytes.add(info);
      final path = p.join(dir.path, 'a.flac');
      File(path).writeAsBytesSync(bytes.takeBytes());
      final audio = (await readAudioInfo(File(path)))!;
      expect(audio.container, AudioContainer.flac);
      expect(audio.sampleRate, 44100);
      expect(audio.channels, 2);
      expect(audio.bitsPerSample, 24);
      expect(audio.duration, const Duration(seconds: 10));
      expect(audio.format, AudioFormat.flac);
      expect(audio.formatLabel, 'FLAC 24-bit');
    });

    test('Ogg Opus: durasi dari granule terakhir dikurangi pre-skip', () async {
      Uint8List page({required int granule, required List<int> payload, int serial = 7}) {
        final header = ByteData(27 + 1)
          ..setUint32(0, 0x5367674f, Endian.little)
          ..setUint8(4, 0)
          ..setUint8(5, 0)
          ..setInt64(6, granule, Endian.little)
          ..setUint32(14, serial, Endian.little)
          ..setUint32(18, 0, Endian.little)
          ..setUint32(22, 0, Endian.little)
          ..setUint8(26, 1)
          ..setUint8(27, payload.length);
        return Uint8List.fromList([...header.buffer.asUint8List(), ...payload]);
      }

      final head = ByteData(19)
        ..setUint8(8, 1)
        ..setUint8(9, 1)
        ..setUint16(10, 312, Endian.little)
        ..setUint32(12, 16000, Endian.little);
      final headBytes = head.buffer.asUint8List()..setAll(0, 'OpusHead'.codeUnits);
      final path = p.join(dir.path, 'a.opus');
      File(path).writeAsBytesSync([
        ...page(granule: 0, payload: headBytes),
        ...page(granule: 0, payload: 'OpusTags'.codeUnits),
        ...page(granule: 48000 * 3 + 312, payload: List<int>.filled(20, 1)),
        ...page(granule: 99999999, payload: List<int>.filled(4, 1), serial: 9),
      ]);
      final audio = (await readAudioInfo(File(path)))!;
      expect(audio.container, AudioContainer.opus);
      expect(audio.channels, 1);
      expect(audio.inputSampleRate, 16000);
      expect(audio.displaySampleRate, 16000);
      expect(audio.duration, const Duration(seconds: 3));
      expect(audio.format, AudioFormat.opus);
    });
  });
}
