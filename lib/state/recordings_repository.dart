import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../ffi/audio_bindings.dart';
import 'transcript.dart';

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

class AudioInfo {
  const AudioInfo({
    required this.container,
    required this.sampleRate,
    required this.channels,
    required this.frames,
    this.bitsPerSample = 0,
    this.formatTag = 0,
    this.inputSampleRate,
  });

  factory AudioInfo.fromWav(WavInfo wav) => AudioInfo(
        container: AudioContainer.wav,
        sampleRate: wav.sampleRate,
        channels: wav.channels,
        frames: wav.frames,
        bitsPerSample: wav.bitsPerSample,
        formatTag: wav.formatTag,
      );

  final AudioContainer container;
  final int sampleRate;
  final int channels;
  final int? frames;
  final int bitsPerSample;
  final int formatTag;
  final int? inputSampleRate;

  int get displaySampleRate => inputSampleRate ?? sampleRate;

  Duration? get duration {
    final count = frames;
    if (count == null || sampleRate <= 0) {
      return null;
    }
    return Duration(microseconds: count * Duration.microsecondsPerSecond ~/ sampleRate);
  }

  AudioFormat? get format => switch (container) {
        AudioContainer.wav => switch ((formatTag, bitsPerSample)) {
            (1, 16) => AudioFormat.wav16,
            (1, 24) => AudioFormat.wav24,
            (3, 32) => AudioFormat.wavFloat,
            _ => null,
          },
        AudioContainer.flac => AudioFormat.flac,
        AudioContainer.opus => AudioFormat.opus,
        AudioContainer.other => null,
      };

  String get formatLabel => switch (container) {
        AudioContainer.wav => format?.label ?? 'WAV',
        AudioContainer.flac => bitsPerSample > 0 ? 'FLAC $bitsPerSample-bit' : 'FLAC',
        AudioContainer.opus => 'Opus',
        AudioContainer.other => 'Audio',
      };
}

Future<AudioInfo?> readFlacInfo(File file) async {
  RandomAccessFile? handle;
  try {
    handle = await file.open();
    final head = await handle.read(42);
    if (head.length < 42 || String.fromCharCodes(head, 0, 4) != 'fLaC' || (head[4] & 0x7F) != 0) {
      return null;
    }
    final info = head.sublist(8, 42);
    final sampleRate = (info[10] << 12) | (info[11] << 4) | (info[12] >> 4);
    final channels = ((info[12] >> 1) & 0x07) + 1;
    final bits = (((info[12] & 0x01) << 4) | (info[13] >> 4)) + 1;
    final total = ((info[13] & 0x0F) * 0x100000000) + ((info[14] << 24) | (info[15] << 16) | (info[16] << 8) | info[17]);
    if (sampleRate == 0) {
      return null;
    }
    return AudioInfo(
      container: AudioContainer.flac,
      sampleRate: sampleRate,
      channels: channels,
      frames: total > 0 ? total : null,
      bitsPerSample: bits,
    );
  } on FileSystemException {
    return null;
  } finally {
    await handle?.close();
  }
}

Future<AudioInfo?> readOpusInfo(File file) async {
  RandomAccessFile? handle;
  try {
    handle = await file.open();
    final length = await handle.length();
    final head = await handle.read(math.min(length, 4096));
    if (head.length < 47 || String.fromCharCodes(head, 0, 4) != 'OggS') {
      return null;
    }
    final headIndex = _indexOf(head, 'OpusHead'.codeUnits, 0);
    if (headIndex < 0 || headIndex + 19 > head.length) {
      return null;
    }
    final view = ByteData.sublistView(head);
    final channels = head[headIndex + 9];
    final preSkip = view.getUint16(headIndex + 10, Endian.little);
    final inputRate = view.getUint32(headIndex + 12, Endian.little);
    final serial = view.getUint32(14, Endian.little);
    final tailSize = math.min(length, 65536);
    await handle.setPosition(length - tailSize);
    final tail = await handle.read(tailSize);
    final tailView = ByteData.sublistView(tail);
    int? granule;
    var index = _lastIndexOf(tail, 'OggS'.codeUnits, tail.length - 27);
    while (index >= 0) {
      if (index + 27 <= tail.length && tailView.getUint32(index + 14, Endian.little) == serial) {
        final value = tailView.getInt64(index + 6, Endian.little);
        if (value >= 0) {
          granule = value;
          break;
        }
      }
      index = _lastIndexOf(tail, 'OggS'.codeUnits, index - 1);
    }
    final frames = granule == null ? null : math.max(0, granule - preSkip);
    return AudioInfo(
      container: AudioContainer.opus,
      sampleRate: 48000,
      channels: channels == 0 ? 1 : channels,
      frames: frames,
      inputSampleRate: inputRate > 0 ? inputRate : null,
    );
  } on FileSystemException {
    return null;
  } finally {
    await handle?.close();
  }
}

int _indexOf(List<int> data, List<int> pattern, int from) {
  for (var i = math.max(0, from); i + pattern.length <= data.length; i++) {
    var match = true;
    for (var j = 0; j < pattern.length; j++) {
      if (data[i + j] != pattern[j]) {
        match = false;
        break;
      }
    }
    if (match) {
      return i;
    }
  }
  return -1;
}

int _lastIndexOf(List<int> data, List<int> pattern, int from) {
  for (var i = math.min(from, data.length - pattern.length); i >= 0; i--) {
    var match = true;
    for (var j = 0; j < pattern.length; j++) {
      if (data[i + j] != pattern[j]) {
        match = false;
        break;
      }
    }
    if (match) {
      return i;
    }
  }
  return -1;
}

AudioContainer containerForPath(String path) => switch (p.extension(path).toLowerCase()) {
      '.wav' => AudioContainer.wav,
      '.flac' => AudioContainer.flac,
      '.opus' || '.ogg' => AudioContainer.opus,
      _ => AudioContainer.other,
    };

Future<AudioInfo?> readAudioInfo(File file) async {
  switch (containerForPath(file.path)) {
    case AudioContainer.wav:
      final wav = await readWavInfo(file);
      return wav == null ? null : AudioInfo.fromWav(wav);
    case AudioContainer.flac:
      return readFlacInfo(file);
    case AudioContainer.opus:
      return readOpusInfo(file);
    case AudioContainer.other:
      return null;
  }
}

class RecordingInfo {
  const RecordingInfo({required this.path, required this.sizeBytes, required this.modified, this.audio, this.hasTranscript = false});

  final String path;
  final int sizeBytes;
  final DateTime modified;
  final AudioInfo? audio;
  final bool hasTranscript;

  String get fileName => p.basename(path);

  String get name => p.basenameWithoutExtension(path);

  String get extension => p.extension(path).toLowerCase();

  Duration? get duration => audio?.duration;

  AudioFormat? get format => audio?.format;

  @override
  bool operator ==(Object other) =>
      other is RecordingInfo &&
      other.path == path &&
      other.sizeBytes == sizeBytes &&
      other.modified == modified &&
      other.hasTranscript == hasTranscript;

  @override
  int get hashCode => Object.hash(path, sizeBytes, modified, hasTranscript);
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
  return Directory(p.join(base.path, 'Revoice'));
}

class RecordingsRepository {
  RecordingsRepository({required this._resolveDirectory});

  factory RecordingsRepository.forPlatform() => RecordingsRepository(resolveDirectory: resolveRecordingsDirectory);

  static const int maxNameLength = 100;
  static const List<String> audioExtensions = ['.wav', '.flac', '.opus'];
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
      if (entity is! File || !audioExtensions.contains(p.extension(entity.path).toLowerCase())) {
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
      return RecordingInfo(
        path: path,
        sizeBytes: stat.size,
        modified: stat.modified,
        audio: await readAudioInfo(file),
        hasTranscript: await File(TranscriptStore.sidecarPath(path)).exists(),
      );
    } on FileSystemException {
      return null;
    }
  }

  static String baseNameFor(DateTime time) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Rekaman_${time.year}-${two(time.month)}-${two(time.day)}_'
        '${two(time.hour)}-${two(time.minute)}-${two(time.second)}';
  }

  Future<String> newRecordingPath(DateTime time, {String extension = '.wav'}) async {
    final dir = await directory();
    final base = baseNameFor(time);
    return uniquePath(dir.path, base, extension);
  }

  static Future<String> uniquePath(String directory, String base, String extension) async {
    var candidate = p.join(directory, '$base$extension');
    var suffix = 2;
    while (await File(candidate).exists()) {
      candidate = p.join(directory, '${base}_$suffix$extension');
      suffix++;
    }
    return candidate;
  }

  static String normalizeName(String input) {
    var name = input.trim();
    final lower = name.toLowerCase();
    for (final extension in audioExtensions) {
      if (lower.endsWith(extension)) {
        name = name.substring(0, name.length - extension.length).trimRight();
        break;
      }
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
    final target = p.join(p.dirname(item.path), '$name${p.extension(item.path)}');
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
    await TranscriptStore.move(item.path, target);
    notifyChanged();
    return await load(target) ??
        RecordingInfo(path: target, sizeBytes: item.sizeBytes, modified: item.modified, audio: item.audio);
  }

  Future<void> delete(RecordingInfo item) => deletePath(item.path);

  Future<void> deletePath(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
    await TranscriptStore.delete(path);
    notifyChanged();
  }

  void dispose() => revision.dispose();
}
