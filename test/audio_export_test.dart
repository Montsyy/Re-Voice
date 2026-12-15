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
      wav: await readWavInfo(file),
    );
  }

  test('RecordingSettings menyimpan format sampel ke JSON', () {
    const settings = RecordingSettings(sampleFormat: SampleFormat.float32);
    final restored = RecordingSettings.fromJson(settings.toJson())!;
    expect(restored.sampleFormat, SampleFormat.float32);
    expect(restored.formatLabel, 'WAV 32-bit float');
    expect(RecordingSettings.fromJson({'sampleFormat': 'aneh'})!.sampleFormat, SampleFormat.pcm16);
    expect(settings.sameInputAs(settings.copyWith(sampleFormat: SampleFormat.pcm16)), isTrue);
    expect(settings.sameInputAs(settings.copyWith(sampleRate: 44100)), isFalse);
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
    expect(ExportFormat.matchingWav(item.wav!), ExportFormat.wav16);
  });
}
