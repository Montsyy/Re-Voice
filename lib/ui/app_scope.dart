import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../ffi/audio_bindings.dart';
import '../state/audio_export.dart';
import '../state/file_actions.dart';
import '../state/model_downloader.dart';
import '../state/platform_bridge.dart';
import '../state/playback_controller.dart';
import '../state/recorder_controller.dart';
import '../state/recordings_repository.dart';
import '../state/settings_store.dart';
import '../state/transcription_controller.dart';

class AppServices {
  AppServices._({
    required this.engine,
    required this.recorder,
    required this.transcription,
    required this.playback,
    required this.repository,
    required this.fileActions,
    required this.exporter,
    required this.converter,
    required this.exportCacheDirectory,
  });

  factory AppServices.create({
    required AudioEngineApi engine,
    SettingsStore? settingsStore,
    RecordingsRepository? repository,
    PlatformBridge? platform,
    FileActions? fileActions,
    AudioConverter? converter,
    Future<Directory> Function()? exportCacheDirectory,
    Future<Directory> Function()? modelDirectory,
    ModelDownloader? modelDownloader,
    DateTime Function()? now,
  }) {
    final store = settingsStore ?? PreferencesSettingsStore();
    final repo = repository ?? RecordingsRepository.forPlatform();
    final playback = PlaybackController(engine: engine);
    final recorder = RecorderController(
      engine: engine,
      settingsStore: store,
      repository: repo,
      platform: platform ?? DefaultPlatformBridge(),
      playback: playback,
      now: now,
    );
    final transcription = TranscriptionController(
      engine: engine,
      settingsStore: store,
      repository: repo,
      recorder: recorder,
      modelDirectory: modelDirectory,
      downloader: modelDownloader,
      now: now,
    );
    return AppServices._(
      engine: engine,
      recorder: recorder,
      transcription: transcription,
      playback: playback,
      repository: repo,
      fileActions: fileActions ?? const PlatformFileActions(),
      exporter: AudioExporter(converter),
      converter: converter,
      exportCacheDirectory: exportCacheDirectory ?? _defaultExportCache,
    );
  }

  static Future<Directory> _defaultExportCache() async =>
      Directory(p.join((await getTemporaryDirectory()).path, 'revoice_export'));

  final AudioEngineApi engine;
  final RecorderController recorder;
  final TranscriptionController transcription;
  final PlaybackController playback;
  final RecordingsRepository repository;
  final FileActions fileActions;
  final AudioExporter exporter;
  final AudioConverter? converter;
  final Future<Directory> Function() exportCacheDirectory;
  ExportOptions lastExportOptions = const ExportOptions();
  bool _disposed = false;

  Future<void> shutdown() async {
    await transcription.shutdown();
    playback.close();
    await recorder.shutdown();
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    transcription.dispose();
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
