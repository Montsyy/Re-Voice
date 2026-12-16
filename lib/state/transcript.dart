import 'dart:convert';
import 'dart:io';

import '../ffi/audio_bindings.dart';

class TranscriptSegment {
  const TranscriptSegment({required this.start, required this.end, required this.text});

  factory TranscriptSegment.fromPiece(TranscriptPiece piece) =>
      TranscriptSegment(start: piece.start, end: piece.end, text: piece.text);

  final Duration start;
  final Duration end;
  final String text;

  static TranscriptSegment? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final start = json['start'];
    final end = json['end'];
    final text = json['text'];
    if (start is! int || end is! int || text is! String || start < 0 || end < start) {
      return null;
    }
    return TranscriptSegment(start: Duration(milliseconds: start), end: Duration(milliseconds: end), text: text);
  }

  Map<String, Object> toJson() => {'start': start.inMilliseconds, 'end': end.inMilliseconds, 'text': text};

  @override
  bool operator ==(Object other) =>
      other is TranscriptSegment && other.start == start && other.end == end && other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);
}

class Transcript {
  const Transcript({required this.segments, this.language = 'auto', this.model = '', this.created});

  static const Transcript empty = Transcript(segments: []);

  final List<TranscriptSegment> segments;
  final String language;
  final String model;
  final DateTime? created;

  bool get isEmpty => segments.isEmpty;

  static Transcript? fromJson(Object? json) {
    if (json is! Map || json['segments'] is! List) {
      return null;
    }
    final segments = <TranscriptSegment>[];
    for (final item in json['segments'] as List) {
      final segment = TranscriptSegment.fromJson(item);
      if (segment != null) {
        segments.add(segment);
      }
    }
    final language = json['language'];
    final model = json['model'];
    final created = json['created'];
    return Transcript(
      segments: segments,
      language: language is String ? language : 'auto',
      model: model is String ? model : '',
      created: created is String ? DateTime.tryParse(created) : null,
    );
  }

  Map<String, Object?> toJson() => {
        'version': 1,
        'language': language,
        'model': model,
        'created': created?.toIso8601String(),
        'segments': [for (final segment in segments) segment.toJson()],
      };

  String toPlainText() => segments.map((segment) => segment.text.trim()).where((text) => text.isNotEmpty).join(' ');

  String toTimedText() => segments
      .where((segment) => segment.text.trim().isNotEmpty)
      .map((segment) => '[${formatTranscriptTime(segment.start)}] ${segment.text.trim()}')
      .join('\n');

  String toSrt() {
    final buffer = StringBuffer();
    var index = 1;
    for (final segment in segments) {
      final text = segment.text.trim();
      if (text.isEmpty) {
        continue;
      }
      final end = segment.end > segment.start ? segment.end : segment.start + const Duration(milliseconds: 500);
      buffer
        ..writeln(index++)
        ..writeln('${formatSrtTime(segment.start)} --> ${formatSrtTime(end)}')
        ..writeln(text)
        ..writeln();
    }
    return buffer.toString();
  }

  Transcript clipped(Duration from, Duration to) {
    final result = <TranscriptSegment>[];
    for (final segment in segments) {
      if (segment.end <= from || segment.start >= to) {
        continue;
      }
      final start = segment.start < from ? from : segment.start;
      final end = segment.end > to ? to : segment.end;
      result.add(TranscriptSegment(start: start - from, end: end - from, text: segment.text));
    }
    return Transcript(segments: result, language: language, model: model, created: created);
  }
}

String _two(int value) => value.toString().padLeft(2, '0');

String formatTranscriptTime(Duration time) {
  final totalSeconds = time.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  return hours > 0 ? '$hours:${_two(minutes)}:${_two(seconds)}' : '${_two(minutes)}:${_two(seconds)}';
}

String formatSrtTime(Duration time) {
  final ms = time.inMilliseconds < 0 ? 0 : time.inMilliseconds;
  final hours = ms ~/ 3600000;
  final minutes = (ms % 3600000) ~/ 60000;
  final seconds = (ms % 60000) ~/ 1000;
  final millis = ms % 1000;
  return '${_two(hours)}:${_two(minutes)}:${_two(seconds)},${millis.toString().padLeft(3, '0')}';
}

abstract final class TranscriptStore {
  static const String suffix = '.transcript.json';

  static String sidecarPath(String audioPath) => '$audioPath$suffix';

  static Future<Transcript?> load(String audioPath) async {
    final file = File(sidecarPath(audioPath));
    try {
      if (!await file.exists()) {
        return null;
      }
      return Transcript.fromJson(jsonDecode(await file.readAsString()));
    } on Object {
      return null;
    }
  }

  static Future<void> save(String audioPath, Transcript transcript) async {
    final file = File(sidecarPath(audioPath));
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(const JsonEncoder.withIndent('  ').convert(transcript.toJson()), flush: true);
    await temp.rename(file.path);
  }

  static Future<void> delete(String audioPath) async {
    final file = File(sidecarPath(audioPath));
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on FileSystemException {
      return;
    }
  }

  static Future<void> move(String fromAudioPath, String toAudioPath) async {
    final file = File(sidecarPath(fromAudioPath));
    try {
      if (await file.exists()) {
        await file.rename(sidecarPath(toAudioPath));
      }
    } on FileSystemException {
      return;
    }
  }
}
