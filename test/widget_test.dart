import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/audio_export.dart';
import 'package:revoice/state/platform_bridge.dart';
import 'package:revoice/state/recordings_repository.dart';
import 'package:revoice/state/settings_store.dart';
import 'package:revoice/ui/app.dart';
import 'package:revoice/ui/app_scope.dart';

import 'support/fakes.dart';

class TestEnv {
  TestEnv._(
    this.root,
    this.recordingsDir,
    this.engine,
    this.platform,
    this.fileActions,
    this.converter,
    this.downloader,
    this.modelsDir,
    this.services,
  );

  factory TestEnv.create({MicPermissionStatus permission = MicPermissionStatus.granted}) {
    final root = Directory.systemTemp.createTempSync('revoice_widget_');
    final recordingsDir = Directory(p.join(root.path, 'Rekaman'))..createSync(recursive: true);
    final engine = FakeAudioEngine();
    final platform = FakePlatformBridge(status: permission, requestResult: permission);
    final fileActions = FakeFileActions();
    final converter = FakeAudioConverter();
    final cache = Directory(p.join(root.path, 'cache'));
    final modelsDir = Directory(p.join(root.path, 'models'));
    final downloader = FakeModelDownloader();
    final services = AppServices.create(
      engine: engine,
      settingsStore: MemorySettingsStore(),
      repository: RecordingsRepository(resolveDirectory: () async => recordingsDir),
      platform: platform,
      fileActions: fileActions,
      converter: converter,
      exportCacheDirectory: () async => cache,
      modelDirectory: () async => modelsDir,
      modelDownloader: downloader,
      now: () => DateTime(2026, 12, 15, 8, 0, 0),
    );
    return TestEnv._(root, recordingsDir, engine, platform, fileActions, converter, downloader, modelsDir, services);
  }

  final Directory root;
  final Directory recordingsDir;
  final FakeAudioEngine engine;
  final FakePlatformBridge platform;
  final FakeFileActions fileActions;
  final FakeAudioConverter converter;
  final FakeModelDownloader downloader;
  final Directory modelsDir;
  final AppServices services;

  Future<void> pumpApp(WidgetTester tester, {Size size = const Size(1400, 2000)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(RevoiceApp(services: services, themeMode: ThemeMode.dark));
    await settleIo(tester);
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    services.dispose();
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  }
}

Future<void> settleIo(WidgetTester tester, {int rounds = 30}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 16));
  }
}

List<String> captureClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  return copied;
}

Slider sliderOf(WidgetTester tester, EngineParam param) =>
    tester.widget<Slider>(find.byKey(Key('slider-${param.name}')));

void main() {
  testWidgets('switch OFF meredupkan dan menonaktifkan slider efek', (tester) async {
    final env = TestEnv.create();
    await env.pumpApp(tester);

    expect(sliderOf(tester, EngineParam.gainDb).onChanged, isNotNull);
    expect(sliderOf(tester, EngineParam.gateThresholdDb).onChanged, isNull);
    expect(sliderOf(tester, EngineParam.compRatio).onChanged, isNull);
    expect(find.text('Bypass'), findsNWidgets(5));
    expect(sliderOf(tester, EngineParam.hpfCutoffHz).onChanged, isNull);
    expect(sliderOf(tester, EngineParam.nsAmount).onChanged, isNull);

    await tester.tap(find.byKey(const Key('switch-highPass')));
    await tester.pump();
    expect(env.engine.params[EngineParam.hpfEnabled], 1);
    expect(find.byKey(const Key('hpf-status')), findsOneWidget);
    expect(find.text('100 Hz'), findsWidgets);
    await tester.tap(find.byKey(const Key('switch-noiseSuppression')));
    await tester.pump();
    expect(env.engine.params[EngineParam.nsEnabled], 1);
    expect(find.text('Aktif 100%'), findsOneWidget);
    await tester.drag(find.byKey(const Key('slider-nsAmount')), const Offset(-200, 0));
    await tester.pump();
    expect(env.engine.params[EngineParam.nsAmount], lessThan(100));

    await tester.tap(find.byKey(const Key('switch-gate')));
    await tester.pump();
    expect(sliderOf(tester, EngineParam.gateThresholdDb).onChanged, isNotNull);
    expect(env.engine.params[EngineParam.gateEnabled], 1);

    await tester.tap(find.byKey(const Key('switch-gain')));
    await tester.pump();
    expect(sliderOf(tester, EngineParam.gainDb).onChanged, isNull);
    expect(env.engine.params[EngineParam.gainEnabled], 0);

    await tester.ensureVisible(find.byKey(const Key('switch-equalizer')));
    await tester.tap(find.byKey(const Key('switch-equalizer')));
    await tester.pump();
    expect(env.engine.params[EngineParam.eqEnabled], 1);
    expect(find.text('0 band aktif'), findsOneWidget);
    expect(find.byKey(const Key('eq-curve')), findsOneWidget);
    expect(find.byKey(const Key('slider-eqMidGain')), findsOneWidget);
    await tester.ensureVisible(find.text('Hi-Mid'));
    await tester.tap(find.text('Hi-Mid'));
    await tester.pump();
    expect(find.byKey(const Key('slider-eqMidGain')), findsNothing);
    await tester.ensureVisible(find.byKey(const Key('slider-eqHighMidGain')));
    await tester.drag(find.byKey(const Key('slider-eqHighMidGain')), const Offset(80, 0));
    await tester.pump();
    expect(env.engine.params[EngineParam.eqHighMidGain], greaterThan(0));
    expect(find.text('1 band aktif'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('switch-compressor')));
    await tester.tap(find.byKey(const Key('switch-compressor')));
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('slider-compRatio')));
    await tester.drag(find.byKey(const Key('slider-compRatio')), const Offset(120, 0));
    await tester.pump();
    expect(env.engine.params[EngineParam.compRatio], greaterThan(3));

    env.engine.gateOpen = true;
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('Terbuka'), findsOneWidget);
    env.engine.gateOpen = false;
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('Tertutup'), findsOneWidget);

    await env.dispose(tester);
  });

  testWidgets('monitoring headphone: peringatan speaker, konfirmasi, volume, lalu OFF', (tester) async {
    final env = TestEnv.create();
    env.platform.headphones = false;
    await env.pumpApp(tester);

    expect(find.textContaining('Headphone tidak terdeteksi'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('monitor-switch')));
    await tester.tap(find.byKey(const Key('monitor-switch')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Headphone tidak terdeteksi'), findsOneWidget);
    await tester.tap(find.text('Batal'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(env.engine.monitorEnabled, isFalse);

    await tester.tap(find.byKey(const Key('monitor-switch')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('monitor-confirm')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(env.engine.monitorEnabled, isTrue);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.textContaining('latensi sekitar 25 ms'), findsOneWidget);
    expect(find.textContaining('risiko feedback'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('monitor-volume')));
    await tester.drag(find.byKey(const Key('monitor-volume')), const Offset(-100, 0));
    await tester.pump();
    expect(env.engine.monitorGainDb, lessThan(0));

    await tester.ensureVisible(find.byKey(const Key('monitor-switch')));
    await tester.tap(find.byKey(const Key('monitor-switch')));
    await tester.pump();
    expect(env.engine.monitorEnabled, isFalse);
    expect(find.byKey(const Key('monitor-volume')), findsNothing);

    await env.dispose(tester);
  });

  testWidgets('rekam, jeda, stop lalu rekaman muncul di daftar', (tester) async {
    final env = TestEnv.create();
    await env.pumpApp(tester);
    expect(find.text('MONITOR'), findsOneWidget);

    await tester.tap(find.byKey(const Key('record-button')));
    await settleIo(tester);
    expect(env.engine.isRecording, isTrue);
    expect(find.text('MEREKAM'), findsOneWidget);

    env.engine.advance(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('00:02.0'), findsOneWidget);

    await tester.tap(find.byKey(const Key('pause-button')));
    await tester.pump();
    expect(find.text('DIJEDA'), findsOneWidget);

    await tester.tap(find.byKey(const Key('stop-button')));
    await settleIo(tester);
    expect(env.engine.isRecording, isFalse);
    expect(find.text('MONITOR'), findsOneWidget);
    expect(find.textContaining('Rekaman disimpan'), findsOneWidget);

    await tester.tap(find.text('Rekaman').last);
    await settleIo(tester);
    expect(find.text('Rekaman_2026-12-15_08-00-00'), findsOneWidget);
    expect(find.textContaining('00:02'), findsWidgets);

    await env.dispose(tester);
  });

  testWidgets('izin mikrofon ditolak menampilkan banner dan dapat diminta ulang', (tester) async {
    final env = TestEnv.create(permission: MicPermissionStatus.denied);
    await env.pumpApp(tester);
    expect(find.byKey(const Key('grant-permission')), findsOneWidget);
    expect(find.text('INPUT MATI'), findsOneWidget);

    env.platform.requestResult = MicPermissionStatus.granted;
    await tester.tap(find.byKey(const Key('grant-permission')));
    await settleIo(tester);
    expect(find.byKey(const Key('grant-permission')), findsNothing);
    expect(env.engine.deviceRunning, isTrue);
    expect(find.text('MONITOR'), findsOneWidget);

    await env.dispose(tester);
  });

  testWidgets('ganti nama, putar, dan hapus rekaman dari daftar', (tester) async {
    final env = TestEnv.create();
    writeTestWav(p.join(env.recordingsDir.path, 'Rapat.wav'), frames: 48000 * 3);
    await env.pumpApp(tester);

    await tester.tap(find.text('Rekaman').last);
    await settleIo(tester);
    expect(find.text('Rapat'), findsOneWidget);

    await tester.tap(find.byKey(const Key('menu-Rapat.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Ganti nama'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byKey(const Key('rename-field')), 'a/b');
    await tester.tap(find.byKey(const Key('confirm-rename')));
    await tester.pump();
    expect(find.textContaining('tidak boleh berisi'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('rename-field')), 'Rapat Mingguan');
    await tester.tap(find.byKey(const Key('confirm-rename')));
    await settleIo(tester);
    expect(File(p.join(env.recordingsDir.path, 'Rapat Mingguan.wav')).existsSync(), isTrue);
    expect(find.text('Rapat Mingguan'), findsOneWidget);

    await tester.tap(find.text('Rapat Mingguan'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(env.engine.playerState, PlayerState.playing);
    expect(find.byKey(const Key('player-bar')), findsOneWidget);

    await tester.tap(find.byKey(const Key('menu-Rapat Mingguan.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Bagikan...'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Bagikan sebagai'), findsOneWidget);
    await tester.tap(find.byKey(const Key('confirm-export')));
    await settleIo(tester);
    expect(env.fileActions.shared.single, endsWith('Rapat Mingguan.wav'));
    expect(env.fileActions.sharedMimeTypes.single, 'audio/wav');
    expect(env.converter.calls, isEmpty);

    await tester.tap(find.byKey(const Key('menu-Rapat Mingguan.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Bagikan...'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('export-format-opus')));
    await tester.pump();
    expect(find.byKey(const Key('opus-bitrate')), findsOneWidget);
    await tester.tap(find.text('64'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('confirm-export')));
    await settleIo(tester);
    expect(env.converter.calls.single.formatCode, ExportFormat.opus.code);
    expect(env.converter.calls.single.option, 64);
    expect(env.fileActions.shared.last, endsWith('Rapat Mingguan.opus'));
    expect(env.fileActions.sharedMimeTypes.last, 'audio/ogg');
    expect(find.byKey(const Key('export-progress')), findsNothing);

    env.fileActions.exportDirectory = env.root.path;
    await tester.tap(find.byKey(const Key('menu-Rapat Mingguan.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Ekspor...'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Ekspor sebagai'), findsOneWidget);
    await tester.tap(find.byKey(const Key('export-format-flac')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('confirm-export')));
    await settleIo(tester);
    expect(env.fileActions.exportRequests.single, 'Rapat Mingguan.flac');
    expect(env.converter.calls.last.formatCode, ExportFormat.flac.code);
    expect(env.converter.calls.last.option, 16);
    expect(File(p.join(env.root.path, 'Rapat Mingguan.flac')).existsSync(), isTrue);

    await tester.tap(find.byKey(const Key('menu-Rapat Mingguan.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Hapus'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('confirm-delete')));
    await settleIo(tester);
    expect(File(p.join(env.recordingsDir.path, 'Rapat Mingguan.wav')).existsSync(), isFalse);
    expect(env.engine.playerPath, isNull);
    expect(find.text('Belum ada rekaman'), findsOneWidget);

    await env.dispose(tester);
  });

  testWidgets('tata letak sempit menampilkan transport di bawah tanpa overflow', (tester) async {
    final env = TestEnv.create();
    await env.pumpApp(tester, size: const Size(390, 844));
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byKey(const Key('record-button')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await env.dispose(tester);
  });

  testWidgets('pengaturan format: Opus menampilkan bitrate dan perkiraan ukuran', (tester) async {
    final env = TestEnv.create();
    await env.pumpApp(tester);
    await tester.tap(find.byKey(const Key('settings-button')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('format-selector')), findsOneWidget);
    expect(find.byKey(const Key('opus-bitrate-selector')), findsNothing);
    expect(find.text('5.5 MB/mnt'), findsOneWidget);

    await tester.tap(find.byKey(const Key('format-opus')));
    await tester.pump();
    expect(env.services.recorder.recordingSettings.format, AudioFormat.opus);
    expect(find.byKey(const Key('opus-bitrate-selector')), findsOneWidget);
    await tester.tap(find.byKey(const Key('opus-bitrate-24')));
    await tester.pump();
    expect(env.services.recorder.recordingSettings.opusBitrateKbps, 24);
    expect(find.text('176 KB/mnt'), findsOneWidget);

    Navigator.of(tester.element(find.byKey(const Key('format-selector')))).pop();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const Key('record-button')));
    await settleIo(tester);
    expect(env.engine.lastFormat, AudioFormat.opus);
    expect(env.engine.lastOption, 24);
    expect(p.extension(env.engine.recordingPath!), '.opus');
    await tester.tap(find.byKey(const Key('stop-button')));
    await settleIo(tester);
    await env.dispose(tester);
  });

  testWidgets('transkrip langsung: unduh model, rekam, teks muncul dan tersimpan', (tester) async {
    final env = TestEnv.create();
    await env.pumpApp(tester);
    expect(find.byKey(const Key('live-transcript-card')), findsOneWidget);

    await tester.tap(find.byKey(const Key('switch-live-transcript')));
    await settleIo(tester);
    expect(env.engine.liveEnabled, isTrue);
    expect(env.engine.liveLanguage, 'id');
    expect(find.byKey(const Key('model-missing')), findsOneWidget);

    await tester.tap(find.byKey(const Key('download-model')));
    await settleIo(tester);
    expect(env.downloader.requests.single.toString(), endsWith('/ggml-base-q5_1.bin'));
    expect(File(p.join(env.modelsDir.path, 'ggml-base-q5_1.bin')).existsSync(), isTrue);
    expect(env.engine.modelState, ModelState.loading);
    expect(env.engine.loadedModelPath, endsWith('ggml-base-q5_1.bin'));

    env.engine.completeModelLoad();
    await settleIo(tester);
    expect(find.byKey(const Key('model-ready')), findsOneWidget);

    await tester.tap(find.byKey(const Key('record-button')));
    await settleIo(tester);
    expect(env.engine.liveSession, isTrue);
    expect(find.text('Mendengarkan...'), findsOneWidget);

    env.engine.addTranscript('Halo semuanya.', Duration.zero, const Duration(seconds: 2));
    env.engine.advance(const Duration(seconds: 3));
    await settleIo(tester, rounds: 20);
    expect(find.byKey(const Key('live-transcript-text')), findsOneWidget);
    expect(find.text('Halo semuanya.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('stop-button')));
    await settleIo(tester, rounds: 10);
    final path = p.join(env.recordingsDir.path, 'Rekaman_2026-12-15_08-00-00.wav');
    expect(File('$path.transcript.json').existsSync(), isFalse);
    env.engine.addTranscript('Sampai jumpa.', const Duration(seconds: 2), const Duration(seconds: 3));
    env.engine.finishTranscriberSession();
    await settleIo(tester);
    expect(File('$path.transcript.json').existsSync(), isTrue);
    expect(find.text('Halo semuanya. Sampai jumpa.'), findsOneWidget);

    final clipboard = captureClipboard(tester);
    await tester.tap(find.byKey(const Key('copy-live-transcript')));
    await settleIo(tester);
    expect(clipboard, ['Halo semuanya. Sampai jumpa.']);

    await tester.tap(find.text('Rekaman').last);
    await settleIo(tester);
    await tester.tap(find.byKey(const Key('menu-Rekaman_2026-12-15_08-00-00.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Lihat transkrip'));
    await settleIo(tester);
    expect(find.byKey(const Key('transcript-segments')), findsOneWidget);
    expect(find.text('Sampai jumpa.'), findsOneWidget);

    env.fileActions.exportDirectory = env.root.path;
    await tester.tap(find.byKey(const Key('transcript-menu')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Ekspor subtitle .srt'));
    await settleIo(tester);
    final srt = File(p.join(env.root.path, 'Rekaman_2026-12-15_08-00-00.srt'));
    expect(srt.existsSync(), isTrue);
    expect(srt.readAsStringSync(), contains('00:00:02,000 --> 00:00:03,000\nSampai jumpa.'));

    await env.dispose(tester);
  });

  testWidgets('transkrip file dari daftar rekaman', (tester) async {
    final env = TestEnv.create();
    File(p.join(env.modelsDir.path, 'ggml-base-q5_1.bin'))
      ..createSync(recursive: true)
      ..writeAsBytesSync([...kGgmlMagicForTest, ...List<int>.filled(2 << 20, 0)]);
    writeTestWav(p.join(env.recordingsDir.path, 'Kuliah.wav'), frames: 48000 * 4);
    await env.pumpApp(tester);
    await tester.tap(find.text('Rekaman').last);
    await settleIo(tester);

    await tester.tap(find.byKey(const Key('menu-Kuliah.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Buat transkrip'));
    await settleIo(tester);
    expect(env.engine.modelState, ModelState.loading);
    env.engine.completeModelLoad();
    await settleIo(tester, rounds: 10);
    expect(env.engine.fileTranscriptions.single.$1, endsWith('Kuliah.wav'));
    expect(find.byKey(const Key('transcribe-progress')), findsOneWidget);
    env.engine.transcribedProcessed = const Duration(seconds: 2);
    env.engine.addTranscript('Selamat pagi.', Duration.zero, const Duration(seconds: 1));
    await settleIo(tester, rounds: 15);
    expect(find.text('Memproses audio 50%'), findsOneWidget);
    env.engine.finishTranscriberSession();
    await settleIo(tester);
    expect(find.byKey(const Key('transcribe-progress')), findsNothing);
    expect(File(p.join(env.recordingsDir.path, 'Kuliah.wav.transcript.json')).existsSync(), isTrue);
    expect(find.byKey(const Key('transcript-segments')), findsOneWidget);
    expect(find.text('Selamat pagi.'), findsOneWidget);

    final clipboard = captureClipboard(tester);
    await tester.tap(find.byKey(const Key('copy-transcript')));
    await settleIo(tester);
    expect(clipboard, ['Selamat pagi.']);
    await env.dispose(tester);
  });

  testWidgets('editor pangkas menyimpan seleksi sebagai file baru', (tester) async {
    final env = TestEnv.create();
    final source = p.join(env.recordingsDir.path, 'Wawancara.wav');
    writeTestWav(source, frames: 48000 * 10);
    env.converter.infoFrames = 48000 * 10;
    await env.pumpApp(tester);
    await tester.tap(find.text('Rekaman').last);
    await settleIo(tester);

    await tester.tap(find.byKey(const Key('menu-Wawancara.wav')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Pangkas...'));
    await settleIo(tester);
    expect(find.byKey(const Key('trim-waveform')), findsOneWidget);
    expect(tester.widget<FilledButton>(find.byKey(const Key('trim-save'))).onPressed, isNull);

    final box = tester.getRect(find.byKey(const Key('trim-waveform')));
    await tester.dragFrom(Offset(box.left + 2, box.center.dy), Offset(box.width * 0.2, 0));
    await tester.pump();
    await tester.dragFrom(Offset(box.right - 2, box.center.dy), Offset(-box.width * 0.3, 0));
    await tester.pump();
    final start = tester.widget<Text>(find.byKey(const Key('trim-time-awal'))).data!;
    final end = tester.widget<Text>(find.byKey(const Key('trim-time-akhir'))).data!;
    expect(start, startsWith('00:02'));
    expect(end, matches(RegExp(r'^00:0(6\.9|7\.0|7\.1)$')));

    await tester.tap(find.byKey(const Key('trim-preview')));
    await tester.pump();
    expect(env.engine.playerState, PlayerState.playing);
    expect(env.engine.seeks.last, closeTo(48000 * 2, 48000 * 0.1));

    await tester.tap(find.byKey(const Key('trim-save')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('trim-save-copy')));
    await settleIo(tester);
    final trim = env.converter.trims.single;
    expect(trim.source, source);
    expect(p.basename(trim.target), 'Wawancara_potong.wav');
    expect(trim.startFrame, closeTo(48000 * 2, 48000 * 0.1));
    expect(trim.endFrame, closeTo(48000 * 7, 48000 * 0.1));
    expect(trim.formatCode, AudioFormat.wav16.code);
    expect(File(trim.target).existsSync(), isTrue);
    expect(File(source).existsSync(), isTrue);
    expect(find.text('Wawancara_potong'), findsOneWidget);
    await env.dispose(tester);
  });
}

const List<int> kGgmlMagicForTest = [0x6c, 0x6d, 0x67, 0x67];
