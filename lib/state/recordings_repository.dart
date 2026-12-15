import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class WavInfo {
  const WavInfo({
    required this.formatTag,
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.blockAlign,
    required this.dataBytes,
  });

  final int formatTag;
  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int blockAlign;
  final int dataBytes;

  int get frames => blockAlign > 0 ? dataBytes ~/ blockAlign : 0;

  Duration get duration => sampleRate > 0
      ? Duration(microseconds: frames * Duration.microsecondsPerSecond ~/ sampleRate)
      : Duration.zero;
}

Future<WavInfo?> readWavInfo(File file) async {
  RandomAccessFile? handle;
  try {
    handle = await file.open();
    final length = await handle.length();
    if (length < 12) {
      return null;
    }
    final riff = await handle.read(12);
    if (riff.length < 12 || String.fromCharCodes(riff, 0, 4) != 'RIFF' || String.fromCharCodes(riff, 8, 12) != 'WAVE') {
      return null;
    }
    int? formatTag;
    int? sampleRate;
    int? channels;
    int? bitsPerSample;
    int? blockAlign;
    int? dataBytes;
    var offset = 12;
    while (offset + 8 <= length) {
      await handle.setPosition(offset);
      final header = await handle.read(8);
      if (header.length < 8) {
        break;
      }
      final id = String.fromCharCodes(header, 0, 4);
      final size = ByteData.sublistView(header).getUint32(4, Endian.little);
      final bodyStart = offset + 8;
      if (id == 'fmt ') {
        final body = await handle.read(math.min(size, 40));
        if (body.length < 16) {
          return null;
        }
        final view = ByteData.sublistView(body);
        formatTag = view.getUint16(0, Endian.little);
        channels = view.getUint16(2, Endian.little);
        sampleRate = view.getUint32(4, Endian.little);
        blockAlign = view.getUint16(12, Endian.little);
        bitsPerSample = view.getUint16(14, Endian.little);
        if (formatTag == 0xFFFE && body.length >= 26) {
          formatTag = view.getUint16(24, Endian.little);
        }
      } else if (id == 'data') {
        final available = length - bodyStart;
        dataBytes = size == 0 || size == 0xFFFFFFFF || size > available ? available : size;
        break;
      }
      offset = bodyStart + size + (size & 1);
    }
    if (formatTag == null ||
        sampleRate == null ||
        channels == null ||
        bitsPerSample == null ||
        blockAlign == null ||
        dataBytes == null ||
        sampleRate == 0 ||
        blockAlign == 0) {
      return null;
    }
    return WavInfo(
      formatTag: formatTag,
      sampleRate: sampleRate,
      channels: channels,
      bitsPerSample: bitsPerSample,
      blockAlign: blockAlign,
      dataBytes: math.max(0, dataBytes),
    );
  } on FileSystemException {
    return null;
  } finally {
    await handle?.close();
  }
}

class RecordingInfo {
  const RecordingInfo({required this.path, required this.sizeBytes, required this.modified, this.wav});

  final String path;
  final int sizeBytes;
  final DateTime modified;
  final WavInfo? wav;

  String get fileName => p.basename(path);

  String get name => p.basenameWithoutExtension(path);

  Duration? get duration => wav?.duration;

  @override
  bool operator ==(Object other) =>
      other is RecordingInfo &&
      other.path == path &&
      other.sizeBytes == sizeBytes &&
      other.modified == modified;

  @override
  int get hashCode => Object.hash(path, sizeBytes, modified);
}

class RecordingNameException implements Exception {
  RecordingNameException(this.message);

  final String message;

  @override
  String toString() => message;
}

Future<Directory> resolveRecordingsDirectory() async {
  final override = Platform.environment['REVOICE_RECORDINGS_DIR'];
  if (override != null && override.isNotEmpty) {
    return Directory(override);
  }
  if (Platform.isAndroid) {
    Directory? base;
    try {
      base = await getExternalStorageDirectory();
    } on Object {
      base = null;
    }
    base ??= await getApplicationDocumentsDirectory();
    return Directory(p.join(base.path, 'Recordings'));
  }
  Directory base;
  try {
    base = await getApplicationDocumentsDirectory();
  } on Object {
    base = await getApplicationSupportDirectory();
  }
  return Directory(p.join(base.path, 'Re-Voice'));
}

class RecordingsRepository {
  RecordingsRepository({required this._resolveDirectory});

  factory RecordingsRepository.forPlatform() => RecordingsRepository(resolveDirectory: resolveRecordingsDirectory);

  static const int maxNameLength = 100;
  static const String extension = '.wav';
  static final RegExp _invalidCharacters = RegExp(r'[<>:"/\\|?*\x00-\x1F]');
  static final RegExp _reservedNames = RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$', caseSensitive: false);

  final Future<Directory> Function() _resolveDirectory;
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  Directory? _directory;

  Future<Directory> directory() async {
    final cached = _directory;
    if (cached != null && await cached.exists()) {
      return cached;
    }
    final dir = cached ?? await _resolveDirectory();
    await dir.create(recursive: true);
    _directory = dir;
    return dir;
  }

  void notifyChanged() => revision.value++;

  Future<List<RecordingInfo>> list() async {
    final dir = await directory();
    final items = <RecordingInfo>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || p.extension(entity.path).toLowerCase() != extension) {
        continue;
      }
      final info = await load(entity.path);
      if (info != null) {
        items.add(info);
      }
    }
    items.sort((a, b) {
      final byDate = b.modified.compareTo(a.modified);
      return byDate != 0 ? byDate : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return items;
  }

  Future<RecordingInfo?> load(String path) async {
    final file = File(path);
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) {
        return null;
      }
      return RecordingInfo(path: path, sizeBytes: stat.size, modified: stat.modified, wav: await readWavInfo(file));
    } on FileSystemException {
      return null;
    }
  }

  static String baseNameFor(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Rekaman_${time.year}-${two(time.month)}-${two(time.day)}_'
        '${two(time.hour)}-${two(time.minute)}-${two(time.second)}';
  }

  Future<String> newRecordingPath(DateTime time) async {
    final dir = await directory();
    final base = baseNameFor(time);
    var candidate = p.join(dir.path, '$base$extension');
    var suffix = 2;
    while (await File(candidate).exists()) {
      candidate = p.join(dir.path, '${base}_$suffix$extension');
      suffix++;
    }
    return candidate;
  }

  static String normalizeName(String input) {
    var name = input.trim();
    if (name.toLowerCase().endsWith(extension)) {
      name = name.substring(0, name.length - extension.length).trimRight();
    }
    return name;
  }

  static String? validateName(String input) {
    final name = normalizeName(input);
    if (name.isEmpty) {
      return 'Nama tidak boleh kosong.';
    }
    if (name.length > maxNameLength) {
      return 'Nama terlalu panjang (maksimal $maxNameLength karakter).';
    }
    if (_invalidCharacters.hasMatch(name)) {
      return r'Nama tidak boleh berisi karakter < > : " / \ | ? *';
    }
    if (name.startsWith('.')) {
      return 'Nama tidak boleh diawali titik.';
    }
    if (name.endsWith('.')) {
      return 'Nama tidak boleh diakhiri titik.';
    }
    if (_reservedNames.hasMatch(name)) {
      return 'Nama "$name" dicadangkan oleh sistem.';
    }
    return null;
  }

  Future<RecordingInfo> rename(RecordingInfo item, String newName) async {
    final error = validateName(newName);
    if (error != null) {
      throw RecordingNameException(error);
    }
    final name = normalizeName(newName);
    final target = p.join(p.dirname(item.path), '$name$extension');
    if (target == item.path) {
      return item;
    }
    final caseOnly = (Platform.isWindows || Platform.isMacOS) && target.toLowerCase() == item.path.toLowerCase();
    if (!caseOnly && await FileSystemEntity.type(target, followLinks: false) != FileSystemEntityType.notFound) {
      throw RecordingNameException('Nama "$name" sudah dipakai rekaman lain.');
    }
    try {
      await File(item.path).rename(target);
    } on FileSystemException catch (error) {
      throw RecordingNameException('Gagal mengganti nama: ${error.osError?.message ?? error.message}');
    }
    notifyChanged();
    return await load(target) ??
        RecordingInfo(path: target, sizeBytes: item.sizeBytes, modified: item.modified, wav: item.wav);
  }

  Future<void> delete(RecordingInfo item) async {
    final file = File(item.path);
    if (await file.exists()) {
      await file.delete();
    }
    notifyChanged();
  }

  Future<void> deletePath(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
    notifyChanged();
  }

  void dispose() => revision.dispose();
}
