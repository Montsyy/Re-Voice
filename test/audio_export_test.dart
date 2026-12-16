import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/audio_export.dart';
import 'package:revoice/state/recording_settings.dart';
import 'package:revoice/state/recordings_repository.dart';

import 'support/fakes.dart';

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('revoice_export_'));
  tearDown(() => temp.deleteSync(recursive: true));

  Future<RecordingInfo> recording({int bits = 16, int frames = 48000}) async {
    final path = p.join(temp.path, 'Rekaman.wav');
    writeTestWav(path, frames: frames, bits: bits);
    final file = File(path);
    return RecordingInfo(
      path: path,
      sizeBytes: file.lengthSync(),
      modified: file.lastModifiedSync(),
      audio: await readAudioInfo(file),
    );
  }

  test('RecordingSettings menyimpan format dan bitrate ke JSON', () {
    const settings = RecordingSettings(format: AudioFormat.wavFloat);
    final restored = RecordingSettings.fromJson(settings.toJson())!;
    expect(restored.format, AudioFormat.wavFloat);
    expect(restored.formatLabel, 'WAV 32-bit float');
    expect(RecordingSettings.fromJson({'format': 'aneh'})!.format, AudioFormat.wav16);
    expect(settings.sameInputAs(settings.copyWith(format: AudioFormat.wav16)), isTrue);
    expect(settings.sameInputAs(settings.copyWith(sampleRate: 44100)), isFalse);
    const opus = RecordingSettings(format: AudioFormat.opus, opusBitrateKbps: 24);
    final opusRestored = RecordingSettings.fromJson(opus.toJson())!;
    expect(opusRestored.format, AudioFormat.opus);
    expect(opusRestored.opusBitrateKbps, 24);
    expect(opusRestored.engineOption, 24);
    expect(opusRestored.fileExtension, '.opus');
    expect(opusRestored.formatLabel, 'Opus 24 kbps');
    expect(RecordingSettings.fromJson({'format': 'opus', 'opusBitrateKbps': 7})!.opusBitrateKbps, 32);
  });

  test('pengaturan lama sampleFormat dimigrasikan', () {
    expect(RecordingSettings.fromJson({'sampleFormat': 'pcm24'})!.format, AudioFormat.wav24);
    expect(RecordingSettings.fromJson({'sampleFormat': 'float32'})!.format, AudioFormat.wavFloat);
    expect(RecordingSettings.fromJson({'sampleFormat': 'pcm16'})!.format, AudioFormat.wav16);
    expect(RecordingSettings.fromJson({'sampleFormat': 'aneh'})!.format, AudioFormat.wav16);
  });

  test('perkiraan ukuran per menit: Opus jauh lebih kecil dari WAV', () {
    const wav = RecordingSettings(sampleRate: 48000, channels: 1);
    expect(wav.bytesPerMinute(), 48000 * 60 * 2);
    final opus = wav.copyWith(format: AudioFormat.opus, opusBitrateKbps: 32);
    expect(opus.bytesPerMinute(), 240000);
    expect(opus.bytesPerMinute(), lessThan(wav.bytesPerMinute() ~/ 20));
    expect(wav.copyWith(format: AudioFormat.flac).bytesPerMinute(), lessThan(wav.bytesPerMinute()));
    expect(wav.copyWith(format: AudioFormat.flac).engineOption, 16);
    expect(wav.engineOption, 0);
  });

  test('format WAV yang sama disalin tanpa konversi', () async {
    final item = await recording();
    final converter = FakeAudioConverter();
    final exporter = AudioExporter(converter);
    const options = ExportOptions(format: ExportFormat.wav16);
    expect(exporter.needsConversion(item, options), isFalse);
    final target = p.join(temp.path, 'out.wav');
    await exporter.exportTo(item, options, target);
    expect(File(target).readAsBytesSync(), File(item.path).readAsBytesSync());
    expect(converter.calls, isEmpty);
    expect(await exporter.exportToTemporary(item, options, Directory(p.join(temp.path, 'cache'))), item.path);
  });

  test('FLAC memakai kedalaman bit sumber dan Opus memakai bitrate', () async {
    final converter = FakeAudioConverter();
    final exporter = AudioExporter(converter);
    final item24 = await recording(bits: 24);
    await exporter.exportTo(item24, const ExportOptions(format: ExportFormat.flac), p.join(temp.path, 'a.flac'));
    expect(converter.calls.last.option, 24);
    expect(converter.calls.last.formatCode, ExportFormat.flac.code);
    final cache = Directory(p.join(temp.path, 'cache'));
    final path = await exporter.exportToTemporary(
      item24,
      const ExportOptions(format: ExportFormat.opus, opusBitrateKbps: 128),
      cache,
    );
    expect(p.basename(path), 'Rekaman.opus');
    expect(converter.calls.last.option, 128);
    final second = await exporter.exportToTemporary(item24, const ExportOptions(format: ExportFormat.flac), cache);
    expect(cache.listSync().map((e) => p.basename(e.path)), ['Rekaman.flac']);
    expect(File(second).existsSync(), isTrue);
  });

  test('kegagalan konversi menjadi ExportException', () async {
    final exporter = AudioExporter(FakeAudioConverter(result: EngineResult.fileWrite));
    final item = await recording();
    expect(
      () => exporter.exportTo(item, const ExportOptions(format: ExportFormat.opus), p.join(temp.path, 'x.opus')),
      throwsA(isA<ExportException>()),
    );
    expect(
      () => const AudioExporter(null)
          .exportTo(item, const ExportOptions(format: ExportFormat.flac), p.join(temp.path, 'y.flac')),
      throwsA(isA<ExportException>()),
    );
  });

  test('estimasi ukuran masuk akal', () async {
    final item = await recording(frames: 48000 * 10);
    final wav = const ExportOptions(format: ExportFormat.wav16).estimateBytes(item)!;
    final opus = const ExportOptions(format: ExportFormat.opus, opusBitrateKbps: 64).estimateBytes(item)!;
    final flac = const ExportOptions(format: ExportFormat.flac).estimateBytes(item)!;
    expect(wav, 44 + 48000 * 10 * 2);
    expect(opus, lessThan(wav ~/ 10));
    expect(flac, lessThan(wav));
    expect(item.format, ExportFormat.wav16);
  });
}
