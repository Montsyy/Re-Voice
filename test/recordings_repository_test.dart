import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/recordings_repository.dart';

import 'support/fakes.dart';

void main() {
  late Directory root;
  late RecordingsRepository repository;

  setUp(() {
    root = Directory.systemTemp.createTempSync('revoice_repo_');
    repository = RecordingsRepository(resolveDirectory: () async => Directory(p.join(root.path, 'Rekaman')));
  });

  tearDown(() {
    repository.dispose();
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
  });

  test('membuat folder dan nama file berbasis waktu yang unik', () async {
    final time = DateTime(2026, 12, 15, 9, 5, 7);
    final first = await repository.newRecordingPath(time);
    expect(p.basename(first), 'Rekaman_2026-12-15_09-05-07.wav');
    expect(Directory(p.dirname(first)).existsSync(), isTrue);
    File(first).writeAsStringSync('x');
    final second = await repository.newRecordingPath(time);
    expect(p.basename(second), 'Rekaman_2026-12-15_09-05-07_2.wav');
  });

  test('daftar hanya berisi WAV, lengkap dengan durasi, terbaru di atas', () async {
    final dir = await repository.directory();
    final older = p.join(dir.path, 'lama.wav');
    final newer = p.join(dir.path, 'baru.WAV');
    writeTestWav(older, sampleRate: 44100, channels: 1, frames: 44100 * 2);
    writeTestWav(newer, sampleRate: 48000, channels: 2, frames: 24000);
    File(older).setLastModifiedSync(DateTime(2025, 1, 1));
    File(newer).setLastModifiedSync(DateTime(2026, 1, 1));
    File(p.join(dir.path, 'catatan.txt')).writeAsStringSync('bukan audio');
    final items = await repository.list();
    expect(items.map((item) => item.name), ['baru', 'lama']);
    expect(items[0].audio!.sampleRate, 48000);
    expect(items[0].audio!.channels, 2);
    expect(items[0].format, AudioFormat.wav16);
    expect(items[0].duration, const Duration(milliseconds: 500));
    expect(items[1].duration, const Duration(seconds: 2));
  });

  test('readWavInfo menangani header yang belum difinalisasi dan chunk ganjil', () async {
    final dir = await repository.directory();
    final path = p.join(dir.path, 'crash.wav');
    writeTestWav(path, sampleRate: 48000, channels: 1, frames: 4800);
    final bytes = File(path).readAsBytesSync();
    ByteData.sublistView(bytes).setUint32(40, 0, Endian.little);
    File(path).writeAsBytesSync(bytes);
    final info = await readWavInfo(File(path));
    expect(info!.frames, 4800);

    final listPath = p.join(dir.path, 'list.wav');
    final list = BytesBuilder()
      ..add('RIFF'.codeUnits)
      ..add(Uint8List(4))
      ..add('WAVE'.codeUnits)
      ..add('LIST'.codeUnits)
      ..add((ByteData(4)..setUint32(0, 3, Endian.little)).buffer.asUint8List())
      ..add([1, 2, 3, 0])
      ..add(File(path).readAsBytesSync().sublist(12));
    File(listPath).writeAsBytesSync(list.takeBytes());
    final listed = await readWavInfo(File(listPath));
    expect(listed!.sampleRate, 48000);
    expect(listed.frames, 4800);

    final garbage = p.join(dir.path, 'rusak.wav');
    File(garbage).writeAsStringSync('ini bukan file wav sama sekali');
    expect(await readWavInfo(File(garbage)), isNull);
  });

  test('validasi nama file', () {
    expect(RecordingsRepository.validateName('Wawancara 1'), isNull);
    expect(RecordingsRepository.validateName('  rapat.wav  '), isNull);
    expect(RecordingsRepository.normalizeName('  rapat.wav  '), 'rapat');
    expect(RecordingsRepository.validateName('   '), isNotNull);
    expect(RecordingsRepository.validateName('a/b'), isNotNull);
    expect(RecordingsRepository.validateName('a:b'), isNotNull);
    expect(RecordingsRepository.validateName('tanya?'), isNotNull);
    expect(RecordingsRepository.validateName('.tersembunyi'), isNotNull);
    expect(RecordingsRepository.validateName('akhir.'), isNotNull);
    expect(RecordingsRepository.validateName('CON'), isNotNull);
    expect(RecordingsRepository.validateName('lpt1'), isNotNull);
    expect(RecordingsRepository.validateName('x' * 101), isNotNull);
  });

  test('rename berhasil, menolak duplikat, dan memicu revisi', () async {
    final dir = await repository.directory();
    final a = p.join(dir.path, 'a.wav');
    final b = p.join(dir.path, 'b.wav');
    writeTestWav(a, frames: 100);
    writeTestWav(b, frames: 100);
    final items = await repository.list();
    final itemA = items.firstWhere((item) => item.name == 'a');
    final revision = repository.revision.value;

    await expectLater(repository.rename(itemA, 'b'), throwsA(isA<RecordingNameException>()));
    await expectLater(repository.rename(itemA, 'x/y'), throwsA(isA<RecordingNameException>()));
    expect(File(a).existsSync(), isTrue);

    final renamed = await repository.rename(itemA, 'Podcast Episode 1');
    expect(renamed.name, 'Podcast Episode 1');
    expect(File(a).existsSync(), isFalse);
    expect(File(p.join(dir.path, 'Podcast Episode 1.wav')).existsSync(), isTrue);
    expect(repository.revision.value, greaterThan(revision));
  });

  test('hapus rekaman', () async {
    final dir = await repository.directory();
    final path = p.join(dir.path, 'hapus.wav');
    writeTestWav(path, frames: 10);
    final item = (await repository.list()).single;
    final revision = repository.revision.value;
    await repository.delete(item);
    expect(File(path).existsSync(), isFalse);
    expect(await repository.list(), isEmpty);
    expect(repository.revision.value, greaterThan(revision));
  });
}
