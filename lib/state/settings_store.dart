import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'effect_settings.dart';
import 'recording_settings.dart';

abstract interface class SettingsStore {
  Future<EffectSettings?> loadEffects();
  Future<void> saveEffects(EffectSettings settings);
  Future<RecordingSettings?> loadRecording();
  Future<void> saveRecording(RecordingSettings settings);
}

class PreferencesSettingsStore implements SettingsStore {
  PreferencesSettingsStore({SharedPreferencesAsync? preferences})
      : _preferences = preferences ?? SharedPreferencesAsync();

  static const String effectsKey = 'revoice.effects.v1';
  static const String recordingKey = 'revoice.recording.v1';

  final SharedPreferencesAsync _preferences;

  Future<Object?> _readJson(String key) async {
    try {
      final text = await _preferences.getString(key);
      return text == null ? null : jsonDecode(text);
    } on Object {
      return null;
    }
  }

  Future<void> _writeJson(String key, Object value) async {
    try {
      await _preferences.setString(key, jsonEncode(value));
    } on Object {
      return;
    }
  }

  @override
  Future<EffectSettings?> loadEffects() async => EffectSettings.fromJson(await _readJson(effectsKey));

  @override
  Future<void> saveEffects(EffectSettings settings) => _writeJson(effectsKey, settings.toJson());

  @override
  Future<RecordingSettings?> loadRecording() async => RecordingSettings.fromJson(await _readJson(recordingKey));

  @override
  Future<void> saveRecording(RecordingSettings settings) => _writeJson(recordingKey, settings.toJson());
}

class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore({this.effects, this.recording});

  EffectSettings? effects;
  RecordingSettings? recording;
  int effectSaves = 0;
  int recordingSaves = 0;

  @override
  Future<EffectSettings?> loadEffects() async => effects;

  @override
  Future<void> saveEffects(EffectSettings settings) async {
    effects = settings;
    effectSaves++;
  }

  @override
  Future<RecordingSettings?> loadRecording() async => recording;

  @override
  Future<void> saveRecording(RecordingSettings settings) async {
    recording = settings;
    recordingSaves++;
  }
}
