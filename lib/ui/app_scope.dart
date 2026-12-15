import 'package:material_ui/material_ui.dart';

import '../ffi/audio_bindings.dart';
import '../state/file_actions.dart';
import '../state/platform_bridge.dart';
import '../state/playback_controller.dart';
import '../state/recorder_controller.dart';
import '../state/recordings_repository.dart';
import '../state/settings_store.dart';

class AppServices {
  AppServices._({
    required this.engine,
    required this.recorder,
    required this.playback,
    required this.repository,
    required this.fileActions,
  });

  factory AppServices.create({
    required AudioEngineApi engine,
    SettingsStore? settingsStore,
    RecordingsRepository? repository,
    PlatformBridge? platform,
    FileActions? fileActions,
    DateTime Function()? now,
  }) {
    final repo = repository ?? RecordingsRepository.forPlatform();
    final playback = PlaybackController(engine: engine);
    final recorder = RecorderController(
      engine: engine,
      settingsStore: settingsStore ?? PreferencesSettingsStore(),
      repository: repo,
      platform: platform ?? DefaultPlatformBridge(),
      playback: playback,
      now: now,
    );
    return AppServices._(
      engine: engine,
      recorder: recorder,
      playback: playback,
      repository: repo,
      fileActions: fileActions ?? const PlatformFileActions(),
    );
  }

  final AudioEngineApi engine;
  final RecorderController recorder;
  final PlaybackController playback;
  final RecordingsRepository repository;
  final FileActions fileActions;
  bool _disposed = false;

  Future<void> shutdown() async {
    playback.close();
    await recorder.shutdown();
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    playback.dispose();
    recorder.dispose();
    repository.dispose();
    engine.dispose();
  }
}

class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.services, required super.child});

  final AppServices services;

  static AppServices of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope tidak ditemukan.');
    return scope!.services;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) => !identical(services, oldWidget.services);
}
