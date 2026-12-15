import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../ffi/audio_bindings.dart';
import 'engine_messages.dart';
import 'recordings_repository.dart';

enum ExportFormat {
  wav16(0, 'wav', 'WAV 16-bit', 'audio/wav', 'Tanpa kompresi, didukung semua aplikasi.'),
  wav24(1, 'wav', 'WAV 24-bit', 'audio/wav', 'Tanpa kompresi, resolusi lebih tinggi untuk editing.'),
  wavFloat(2, 'wav', 'WAV 32-bit float', 'audio/wav', 'Tanpa kompresi, format kerja DAW.'),
  flac(3, 'flac', 'FLAC', 'audio/flac', 'Lossless, sekitar setengah ukuran WAV.'),
  opus(4, 'opus', 'Opus', 'audio/ogg', 'Lossy, file sangat kecil, ideal untuk suara dan dibagikan.');

  const ExportFormat(this.code, this.extension, this.label, this.mimeType, this.description);

  final int code;
  final String extension;
  final String label;
  final String mimeType;
  final String description;

  bool get isWav => extension == 'wav';

  static ExportFormat? matchingWav(WavInfo info) => switch ((info.formatTag, info.bitsPerSample)) {
        (1, 16) => ExportFormat.wav16,
        (1, 24) => ExportFormat.wav24,
        (3, 32) => ExportFormat.wavFloat,
        _ => null,
      };
}

class ExportOptions {
  const ExportOptions({this.format = ExportFormat.wav16, this.opusBitrateKbps = 96});

  static const List<int> opusBitrates = [64, 96, 128, 192];

  final ExportFormat format;
  final int opusBitrateKbps;

  ExportOptions copyWith({ExportFormat? format, int? opusBitrateKbps}) => ExportOptions(
        format: format ?? this.format,
        opusBitrateKbps: opusBitrateKbps ?? this.opusBitrateKbps,
      );

  int? estimateBytes(RecordingInfo item) {
    final wav = item.wav;
    if (wav == null) {
      return null;
    }
    final seconds = wav.duration.inMicroseconds / Duration.microsecondsPerSecond;
    final samples = wav.frames * wav.channels;
    return switch (format) {
      ExportFormat.wav16 => 44 + samples * 2,
      ExportFormat.wav24 => 44 + samples * 3,
      ExportFormat.wavFloat => 58 + samples * 4,
      ExportFormat.flac => (samples * (wav.bitsPerSample > 16 ? 3 : 2) * 0.55).round(),
      ExportFormat.opus => (seconds * opusBitrateKbps * 1000 / 8).round() + 1024,
    };
  }

  @override
  bool operator ==(Object other) =>
      other is ExportOptions && other.format == format && other.opusBitrateKbps == opusBitrateKbps;

  @override
  int get hashCode => Object.hash(format, opusBitrateKbps);
}

class ExportException implements Exception {
  const ExportException(this.message);

  final String message;

  @override
  String toString() => message;
}

abstract interface class AudioConverter {
  Future<int> convert({required String source, required String target, required int formatCode, required int option});
}

class NativeAudioConverter implements AudioConverter {
  const NativeAudioConverter(this.libraryPath);

  final String libraryPath;

  @override
  Future<int> convert({required String source, required String target, required int formatCode, required int option}) {
    final library = libraryPath;
    return Isolate.run(() => exportAudioWithLibrary(library, source, target, formatCode, option));
  }
}

class AudioExporter {
  const AudioExporter(this._converter);

  final AudioConverter? _converter;

  bool get canConvert => _converter != null;

  static String targetName(RecordingInfo item, ExportFormat format) => '${item.name}.${format.extension}';

  bool needsConversion(RecordingInfo item, ExportOptions options) {
    final wav = item.wav;
    return wav == null || ExportFormat.matchingWav(wav) != options.format;
  }

  Future<void> exportTo(RecordingInfo item, ExportOptions options, String target) async {
    if (p.equals(p.normalize(p.absolute(target)), p.normalize(p.absolute(item.path)))) {
      if (!needsConversion(item, options)) {
        return;
      }
      throw const ExportException('File tujuan tidak boleh sama dengan rekaman asli.');
    }
    if (!needsConversion(item, options)) {
      await File(item.path).copy(target);
      return;
    }
    final converter = _converter;
    if (converter == null) {
      throw const ExportException('Konversi format tidak tersedia.');
    }
    final wav = item.wav;
    final option = switch (options.format) {
      ExportFormat.flac => wav != null && wav.bitsPerSample > 16 ? 24 : 16,
      ExportFormat.opus => options.opusBitrateKbps,
      _ => 0,
    };
    final result = await converter.convert(
      source: item.path,
      target: target,
      formatCode: options.format.code,
      option: option,
    );
    if (result != EngineResult.ok) {
      throw ExportException('Konversi ke ${options.format.label} gagal. ${describeEngineError(result)}');
    }
  }

  Future<String> exportToTemporary(RecordingInfo item, ExportOptions options, Directory directory) async {
    if (!needsConversion(item, options)) {
      return item.path;
    }
    if (await directory.exists()) {
      await for (final entity in directory.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } on FileSystemException {
            continue;
          }
        }
      }
    } else {
      await directory.create(recursive: true);
    }
    final target = p.join(directory.path, targetName(item, options.format));
    await exportTo(item, options, target);
    return target;
  }
}
