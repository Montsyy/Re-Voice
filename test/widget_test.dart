import 'dart:io';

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
  TestEnv._(this.root, this.recordingsDir, this.engine, this.platform, this.fileActions, this.converter, this.services);

  factory TestEnv.create({MicPermissionStatus permission = MicPermissionStatus.granted}) {
    final root = Directory.systemTemp.createTempSync('revoice_widget_');
    final recordingsDir = Directory(p.join(root.path, 'Rekaman'))..createSync(recursive: true);
    final engine = FakeAudioEngine();
    final platform = FakePlatformBridge(status: permission, requestResult: permission);
    final fileActions = FakeFileActions();
    final converter = FakeAudioConverter();
    final cache = Directory(p.join(root.path, 'cache'));
    final services = AppServices.create(
      engine: engine,
      settingsStore: MemorySettingsStore(),
      repository: RecordingsRepository(resolveDirectory: () async => recordingsDir),
      platform: platform,
      fileActions: fileActions,
      converter: converter,
      exportCacheDirectory: () async => cache,
      now: () => DateTime(2026, 12, 15, 8, 0, 0),
    );
    return TestEnv._(root, recordingsDir, engine, platform, fileActions, converter, services);
  }

  final Directory root;
  final Directory recordingsDir;
  final FakeAudioEngine engine;
  final FakePlatformBridge platform;
  final FakeFileActions fileActions;
  final FakeAudioConverter converter;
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

Slider sliderOf(WidgetTester tester, EngineParam param) =>
    tester.widget<Slider>(find.byKey(Key('slider-${param.name}')));

void main() {
  testWidgets('switch OFF meredupkan dan menonaktifkan slider efek', (tester) async {
    final env = TestEnv.create();
    await env.pumpApp(tester);

    expect(sliderOf(tester, EngineParam.gainDb).onChanged, isNotNull);
    expect(sliderOf(tester, EngineParam.gateThresholdDb).onChanged, isNull);
    expect(sliderOf(tester, EngineParam.compRatio).onChanged, isNull);
    expect(find.text('Bypass'), findsNWidgets(2));

    await tester.tap(find.byKey(const Key('switch-gate')));
    await tester.pump();
    expect(sliderOf(tester, EngineParam.gateThresholdDb).onChanged, isNotNull);
    expect(env.engine.params[EngineParam.gateEnabled], 1);

    await tester.tap(find.byKey(const Key('switch-gain')));
    await tester.pump();
    expect(sliderOf(tester, EngineParam.gainDb).onChanged, isNull);
    expect(env.engine.params[EngineParam.gainEnabled], 0);

    await tester.tap(find.byKey(const Key('switch-compressor')));
    await tester.pump();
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
}
