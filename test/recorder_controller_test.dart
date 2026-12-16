import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/effect_settings.dart';
import 'package:revoice/state/platform_bridge.dart';
import 'package:revoice/state/playback_controller.dart';
import 'package:revoice/state/recorder_controller.dart';
import 'package:revoice/state/recording_settings.dart';
import 'package:revoice/state/recordings_repository.dart';
import 'package:revoice/state/settings_store.dart';

import 'support/fakes.dart';

class Harness {
  Harness({
    MicPermissionStatus permission = MicPermissionStatus.granted,
    MicPermissionStatus requestResult = MicPermissionStatus.granted,
    RecordingSettings? recording,
    EffectSettings? effects,
  })  : engine = FakeAudioEngine(),
        platform = FakePlatformBridge(status: permission, requestResult: requestResult),
        store = MemorySettingsStore(recording: recording, effects: effects),
        root = Directory.systemTemp.createTempSync('revoice_ctrl_') {
    repository = RecordingsRepository(resolveDirectory: () async => Directory(p.join(root.path, 'rec')));
    playback = PlaybackController(engine: engine);
    controller = RecorderController(
      engine: engine,
      settingsStore: store,
      repository: repository,
      platform: platform,
      playback: playback,
      now: () => DateTime(2026, 12, 15, 10, 30, 0),
      monotonic: clock.call,
      saveDelay: Duration.zero,
    );
    subscription = controller.events.listen(events.add);
  }

  final FakeAudioEngine engine;
  final FakePlatformBridge platform;
  final MemorySettingsStore store;
  final Directory root;
  final ManualClock clock = ManualClock();
  final List<RecorderEvent> events = [];
  late final RecordingsRepository repository;
  late final PlaybackController playback;
  late final RecorderController controller;
  late final StreamSubscription<RecorderEvent> subscription;

  Future<void> dispose() async {
    await subscription.cancel();
    controller.dispose();
    playback.dispose();
    repository.dispose();
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  }
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

void main() {
  late Harness h;

  tearDown(() async => h.dispose());

  test('initialize memuat pengaturan, mengirim parameter, dan memulai monitoring', () async {
    h = Harness(
      recording: const RecordingSettings(sampleRate: 44100, channels: 2, deviceName: 'USB Mic'),
      effects: EffectSettings.defaults().withValue(EngineParam.gainDb, 7.5),
    );
    await h.controller.initialize();
    expect(h.engine.params[EngineParam.gainDb], 7.5);
    expect(h.engine.lastDeviceIndex, 1);
    expect(h.engine.lastRequestedSampleRate, 44100);
    expect(h.engine.lastRequestedChannels, 2);
    expect(h.controller.isInputActive, isTrue);
    expect(h.controller.engineState, EngineState.monitoring);
    expect(h.controller.activeSampleRate, 44100);
    expect(h.controller.backendName, 'Fake');
  });

  test('perangkat tersimpan yang hilang memakai default', () async {
    h = Harness(recording: const RecordingSettings(deviceName: 'Mic Lama'));
    await h.controller.initialize();
    expect(h.engine.lastDeviceIndex, kDefaultDeviceIndex);
    expect(h.controller.selectedDeviceMissing, isTrue);
  });

  test('Android: input platform dipilih, disiapkan, dan dilepas saat input berhenti', () async {
    h = Harness(recording: const RecordingSettings(deviceName: 'bluetooth:Bluetooth: Buds'));
    h.platform
      ..inputSelection = true
      ..inputs = DefaultPlatformBridge.parseAudioInputs([
        {'id': 11, 'kind': 'builtIn', 'name': 'Mikrofon internal'},
        {'id': 23, 'kind': 'usb', 'name': 'Mikrofon USB: Blue Yeti'},
        {'id': 31, 'kind': 'bluetooth', 'name': 'Bluetooth: Buds'},
        {'id': 0, 'kind': 'usb', 'name': 'rusak'},
        'bukan map',
      ]);
    await h.controller.initialize();
    expect(h.controller.devices.map((d) => d.kind), [InputKind.builtIn, InputKind.usb, InputKind.bluetooth]);
    expect(h.controller.devices.first.isDefault, isTrue);
    expect(h.controller.selectedDevice?.platformId, 31);
    expect(h.engine.lastPlatformId, 31);
    expect(h.platform.routeLog, ['prepare:31']);
    expect(h.controller.isInputActive, isTrue);
    expect(h.controller.usingFallbackInput, isFalse);

    await h.controller.selectDevice('usb:Mikrofon USB: Blue Yeti');
    expect(h.engine.lastPlatformId, 23);
    expect(h.platform.routeLog, ['prepare:31', 'prepare:23']);

    await h.controller.selectDevice(null);
    expect(h.engine.lastDeviceIndex, kDefaultDeviceIndex);
    expect(h.platform.routeLog.last, 'release');
  });

  test('Android: perangkat platform gagal dibuka jatuh ke mikrofon default dengan peringatan', () async {
    h = Harness(recording: const RecordingSettings(deviceName: 'usb:Mikrofon USB'));
    h.platform
      ..inputSelection = true
      ..inputs = DefaultPlatformBridge.parseAudioInputs([
        {'id': 23, 'kind': 'usb', 'name': 'Mikrofon USB'},
      ]);
    h.engine.startPlatformResult = EngineResult.unsupported;
    await h.controller.initialize();
    await settle();
    expect(h.controller.isInputActive, isTrue);
    expect(h.controller.usingFallbackInput, isTrue);
    expect(h.engine.lastDeviceIndex, kDefaultDeviceIndex);
    expect(h.events.map((e) => e.kind), contains(RecorderEventKind.warning));
  });

  test('monitoring: nyala, volume tersimpan, dan bertahan setelah input dimulai ulang', () async {
    h = Harness();
    h.platform.headphones = true;
    await h.controller.initialize();
    expect(h.controller.headphonesConnected, isTrue);
    expect(await h.controller.setMonitorEnabled(true), isTrue);
    expect(h.engine.monitorEnabled, isTrue);
    expect(h.controller.monitorEnabled, isTrue);
    h.controller.poll();
    expect(h.controller.monitorState, MonitorState.running);
    expect(h.controller.monitorLatencyMs.value, 25);

    h.controller.setMonitorGain(-12);
    expect(h.engine.monitorGainDb, -12);
    await settle();
    expect(h.store.recording?.monitorGainDb, -12);
    h.controller.setMonitorGain(40);
    expect(h.controller.recordingSettings.monitorGainDb, RecordingSettings.maxMonitorGainDb);

    await h.controller.updateRecordingSettings(h.controller.recordingSettings.copyWith(sampleRate: 44100));
    h.controller.poll();
    expect(h.controller.monitorState, MonitorState.running);

    expect(await h.controller.setMonitorEnabled(false), isTrue);
    expect(h.engine.monitorEnabled, isFalse);
    expect(h.controller.monitorLatencyMs.value, 0);
  });

  test('monitoring: feedback mematikan monitor dan memberi peringatan', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.setMonitorEnabled(true);
    h.controller.poll();
    h.engine.monitorState = MonitorState.feedback;
    h.controller.poll();
    expect(h.controller.monitorEnabled, isFalse);
    expect(h.engine.monitorEnabled, isFalse);
    expect(h.engine.monitorLog.last.$1, isFalse);
    await settle();
    expect(h.events.last.kind, RecorderEventKind.warning);
    expect(h.events.last.message, contains('feedback'));
  });

  test('monitoring: headphone dicabut mematikan monitor', () async {
    h = Harness();
    h.platform.headphones = true;
    await h.controller.initialize();
    await h.controller.setMonitorEnabled(true);
    h.platform.headphones = false;
    h.platform.devicesChanged.add(null);
    await settle();
    expect(h.controller.headphonesConnected, isFalse);
    expect(h.controller.monitorEnabled, isFalse);
    expect(h.engine.monitorEnabled, isFalse);
    expect(h.events.last.message, contains('Headphone terlepas'));
  });

  test('monitoring: kegagalan engine dilaporkan', () async {
    h = Harness();
    await h.controller.initialize();
    h.engine.setMonitorResult = EngineResult.device;
    expect(await h.controller.setMonitorEnabled(true), isFalse);
    expect(h.controller.monitorEnabled, isFalse);
    expect(h.controller.monitorState, MonitorState.error);
    await settle();
    expect(h.events.last.kind, RecorderEventKind.error);
  });

  test('izin ditolak menahan input lalu dapat diminta ulang', () async {
    h = Harness(permission: MicPermissionStatus.denied, requestResult: MicPermissionStatus.denied);
    await h.controller.initialize();
    expect(h.platform.requests, 1);
    expect(h.controller.isInputActive, isFalse);
    expect(h.controller.permission, MicPermissionStatus.denied);
    expect(h.engine.startCalls, 0);

    h.platform.requestResult = MicPermissionStatus.granted;
    await h.controller.setInputEnabled(true);
    expect(h.controller.permission, MicPermissionStatus.granted);
    expect(h.controller.isInputActive, isTrue);
  });

  test('izin ditolak permanen tidak berubah menjadi denied biasa', () async {
    h = Harness(permission: MicPermissionStatus.denied, requestResult: MicPermissionStatus.permanentlyDenied);
    await h.controller.initialize();
    expect(h.controller.permission, MicPermissionStatus.permanentlyDenied);
    await h.controller.handleLifecycleChange(AppLifecycleState.resumed);
    expect(h.controller.permission, MicPermissionStatus.permanentlyDenied);
    h.platform.status = MicPermissionStatus.granted;
    await h.controller.handleLifecycleChange(AppLifecycleState.resumed);
    expect(h.controller.isInputActive, isTrue);
  });

  test('alur rekam, jeda, lanjut, stop menghasilkan file WAV', () async {
    h = Harness();
    await h.controller.initialize();
    expect(await h.controller.startRecording(), isTrue);
    final path = h.engine.recordingPath!;
    expect(p.basename(path), 'Rekaman_2026-12-15_10-30-00.wav');
    expect(h.engine.lastFormat, AudioFormat.wav16);
    expect(h.engine.lastOption, 0);
    expect(h.controller.isRecording, isTrue);
    expect(h.controller.activeRecordingPath, path);
    expect(h.platform.serviceLog, ['start:${p.basename(path)}']);

    h.engine.advance(const Duration(milliseconds: 1250));
    h.controller.poll();
    expect(h.controller.elapsed.value, const Duration(milliseconds: 1200));

    h.controller.togglePause();
    expect(h.controller.isPaused, isTrue);
    h.engine.advance(const Duration(seconds: 1));
    h.controller.poll();
    expect(h.controller.elapsed.value, const Duration(milliseconds: 1200));

    h.controller.togglePause();
    expect(h.controller.isPaused, isFalse);
    h.engine.advance(const Duration(milliseconds: 750));

    final info = await h.controller.stopRecording();
    expect(info, isNotNull);
    expect(info!.duration, const Duration(seconds: 2));
    expect(h.controller.isRecording, isFalse);
    expect(h.controller.engineState, EngineState.monitoring);
    expect(h.controller.elapsed.value, Duration.zero);
    expect(h.platform.serviceLog.last, 'stop');
    await settle();
    expect(h.events.last.kind, RecorderEventKind.success);
    final listed = await h.repository.list();
    expect(listed.single.path, path);
  });

  test('rekaman tanpa frame dibuang', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.startRecording();
    final path = h.engine.recordingPath!;
    expect(await h.controller.stopRecording(), isNull);
    expect(File(path).existsSync(), isFalse);
    await settle();
    expect(h.events.last.message, contains('kosong'));
  });

  test('mulai merekam saat input mati akan menyalakan input', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.setInputEnabled(false);
    expect(h.controller.isInputActive, isFalse);
    expect(await h.controller.startRecording(), isTrue);
    expect(h.controller.isInputActive, isTrue);
    expect(h.controller.isRecording, isTrue);
  });

  test('kegagalan membuka perangkat dilaporkan', () async {
    h = Harness();
    h.engine.startResult = EngineResult.device;
    await h.controller.initialize();
    expect(h.controller.isInputActive, isFalse);
    expect(h.controller.inputError, contains('Perangkat input'));
    expect(await h.controller.startRecording(), isFalse);
    await settle();
    expect(h.events.last.kind, RecorderEventKind.error);
  });

  test('parameter dikirim ke engine dengan clamp dan disimpan', () async {
    h = Harness();
    await h.controller.initialize();
    h.controller.setParam(EngineParam.gainDb, 30);
    expect(h.controller.effects[EngineParam.gainDb], 24);
    expect(h.engine.params[EngineParam.gainDb], 24);
    h.controller.setEffectEnabled(EffectKind.compressor, true);
    expect(h.engine.params[EngineParam.compEnabled], 1);
    await settle();
    expect(h.store.effects![EngineParam.gainDb], 24);
    expect(h.store.effects!.isEnabled(EffectKind.compressor), isTrue);

    h.controller.applyPreset(kEffectPresets.firstWhere((preset) => preset.id == 'noisy-room'));
    expect(h.engine.params[EngineParam.gateEnabled], 1);
    expect(h.engine.params[EngineParam.gateThresholdDb], -42);
    expect(h.engine.params[EngineParam.gainDb], 24);
    h.controller.resetEffect(EffectKind.gate);
    expect(h.engine.params[EngineParam.gateThresholdDb], EngineParam.gateThresholdDb.defaultValue);
  });

  test('perangkat terputus saat merekam menghentikan dan menyimpan rekaman', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.startRecording();
    h.engine.advance(const Duration(seconds: 1));
    h.engine.deviceRunning = false;
    h.controller.poll();
    expect(h.controller.isRecording, isTrue);
    h.clock.advance(const Duration(seconds: 2));
    h.controller.poll();
    await settle();
    expect(h.controller.isRecording, isFalse);
    expect(h.controller.isInputActive, isFalse);
    expect(h.controller.inputError, isNotNull);
    expect(h.events.last.kind, RecorderEventKind.error);
    expect(h.events.last.recording, isNotNull);
    expect((await h.repository.list()).single.duration, const Duration(seconds: 1));
  });

  test('error penulisan disk menghentikan rekaman', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.startRecording();
    h.engine.advance(const Duration(milliseconds: 500));
    h.engine.lastError = EngineResult.fileWrite;
    h.controller.poll();
    await settle();
    expect(h.controller.isRecording, isFalse);
    expect(h.controller.isInputActive, isTrue);
    expect(h.events.last.message, contains('penyimpanan'));
  });

  test('frame yang hilang memunculkan peringatan sekali', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.startRecording();
    h.engine.droppedFrames = 480;
    h.controller.poll();
    h.controller.poll();
    await settle();
    expect(h.events.where((event) => event.kind == RecorderEventKind.warning).length, 1);
  });

  test('siklus hidup: input dilepas saat aplikasi tersembunyi, kecuali sedang merekam', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.handleLifecycleChange(AppLifecycleState.hidden);
    expect(h.controller.isInputActive, isFalse);
    await h.controller.handleLifecycleChange(AppLifecycleState.resumed);
    expect(h.controller.isInputActive, isTrue);

    await h.controller.startRecording();
    await h.controller.handleLifecycleChange(AppLifecycleState.hidden);
    expect(h.controller.isRecording, isTrue);
    expect(h.engine.deviceRunning, isTrue);
  });

  test('mengganti sample rate me-restart input, ditolak saat merekam', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.updateRecordingSettings(h.controller.recordingSettings.copyWith(sampleRate: 44100));
    expect(h.engine.sampleRate, 44100);
    expect(h.controller.activeSampleRate, 44100);
    expect(h.store.recording!.sampleRate, 44100);

    await h.controller.startRecording();
    await h.controller.updateRecordingSettings(h.controller.recordingSettings.copyWith(sampleRate: 48000));
    expect(h.engine.sampleRate, 44100);
    expect(h.controller.recordingSettings.sampleRate, 44100);
  });

  test('aksi notifikasi menjeda, melanjutkan, dan menghentikan rekaman', () async {
    h = Harness();
    await h.controller.initialize();
    expect(h.platform.notificationRequests, 1);
    expect(await h.controller.startRecording(), isTrue);
    await h.controller.handleLifecycleChange(AppLifecycleState.paused);
    expect(h.controller.isRecording, isTrue);
    h.platform.remote.add(RemoteAction.pause);
    await pumpEventQueue();
    expect(h.controller.isPaused, isTrue);
    h.platform.remote.add(RemoteAction.pause);
    h.platform.remote.add(RemoteAction.resume);
    await pumpEventQueue();
    expect(h.controller.isPaused, isFalse);
    h.platform.remote.add(RemoteAction.stop);
    await pumpEventQueue();
    expect(h.controller.isRecording, isFalse);
    expect(h.controller.isInputActive, isFalse);
    expect(h.platform.serviceLog, [startsWith('start:'), 'pause', 'resume', 'stop']);
    await h.controller.handleLifecycleChange(AppLifecycleState.resumed);
    expect(h.controller.isInputActive, isTrue);
  });

  test('aksi rekam dari widget yang tertunda dijalankan setelah inisialisasi', () async {
    h = Harness();
    h.platform.pendingAction = RemoteAction.record;
    await h.controller.initialize();
    expect(h.controller.isRecording, isTrue);
    h.platform.remote.add(RemoteAction.record);
    await pumpEventQueue();
    expect(h.platform.serviceLog.where((e) => e.startsWith('start:')), hasLength(1));
  });

  test('format file dipakai saat merekam tanpa me-restart input', () async {
    h = Harness();
    await h.controller.initialize();
    final starts = h.engine.startCalls;
    await h.controller.updateRecordingSettings(
      h.controller.recordingSettings.copyWith(format: AudioFormat.wav24),
    );
    expect(h.engine.startCalls, starts);
    expect(h.store.recording!.format, AudioFormat.wav24);
    await h.controller.startRecording();
    expect(h.engine.lastFormat, AudioFormat.wav24);
  });

  test('rekaman Opus memakai ekstensi .opus dan bitrate pilihan', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.updateRecordingSettings(
      h.controller.recordingSettings.copyWith(format: AudioFormat.opus, opusBitrateKbps: 24),
    );
    expect(await h.controller.startRecording(), isTrue);
    expect(p.extension(h.engine.recordingPath!), '.opus');
    expect(h.engine.lastFormat, AudioFormat.opus);
    expect(h.engine.lastOption, 24);
    h.engine.advance(const Duration(seconds: 1));
    final info = await h.controller.stopRecording();
    expect(info, isNotNull);
    expect(p.extension(info!.path), '.opus');
  });

  test('rekaman FLAC memakai ekstensi .flac', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.updateRecordingSettings(h.controller.recordingSettings.copyWith(format: AudioFormat.flac));
    expect(await h.controller.startRecording(), isTrue);
    expect(p.extension(h.engine.recordingPath!), '.flac');
    expect(h.engine.lastOption, 16);
  });

  test('poll memperbarui meter, waveform, dan klipping', () async {
    h = Harness();
    await h.controller.initialize();
    h.engine.inputPeakDb = -6;
    h.engine.gateOpen = true;
    h.engine.gainReductionDb = 4.5;
    h.engine.clipped = true;
    h.engine.advance(const Duration(milliseconds: 200), amplitude: 0.5);
    h.controller.poll();
    final meters = h.controller.meters.value;
    expect(meters.active, isTrue);
    expect(meters.inputPeakDb, -6);
    expect(meters.inputHoldDb, -6);
    expect(meters.gateOpen, isTrue);
    expect(meters.gainReductionDb, 4.5);
    expect(meters.clipped, isTrue);
    expect(h.controller.waveform.length, 20);
    h.controller.resetClip();
    expect(h.engine.resetClipCalls, 1);
    expect(h.controller.meters.value.clipped, isFalse);
  });

  test('memulai rekaman menutup pemutar yang aktif', () async {
    h = Harness();
    await h.controller.initialize();
    final dir = await h.repository.directory();
    final file = p.join(dir.path, 'lama.wav');
    writeTestWav(file, frames: 48000);
    expect(h.playback.play(file), isNull);
    expect(h.playback.isPlaying, isTrue);
    await h.controller.startRecording();
    expect(h.playback.isOpen, isFalse);
    expect(h.engine.playerPath, isNull);
  });

  test('shutdown memfinalisasi rekaman yang berjalan', () async {
    h = Harness();
    await h.controller.initialize();
    await h.controller.startRecording();
    h.engine.advance(const Duration(seconds: 3));
    await h.controller.shutdown();
    expect(h.engine.state, EngineState.idle);
    expect((await h.repository.list()).single.duration, const Duration(seconds: 3));
  });
}
