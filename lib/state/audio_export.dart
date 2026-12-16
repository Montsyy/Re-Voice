import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../ffi/audio_bindings.dart';
import 'engine_messages.dart';
import 'recordings_repository.dart';

typedef ExportFormat = AudioFormat;

class ExportOptions {
  const ExportOptions({this.format = ExportFormat.wav16, this.opusBitrateKbps = 96});

  static const List<int> opusBitrates = [32, 64, 96, 128, 192];

  final ExportFormat format;
  final int opusBitrateKbps;

  ExportOptions copyWith({ExportFormat? format, int? opusBitrateKbps}) => ExportOptions(
        format: format ?? this.format,
        opusBitrateKbps: opusBitrateKbps ?? this.opusBitrateKbps,
      );

  int? estimateBytes(RecordingInfo item) {
    final audio = item.audio;
    final duration = audio?.duration;
    if (audio == null || duration == null) {
      return null;
    }
    if (audio.format == format && !(format == ExportFormat.opus)) {
      return item.sizeBytes;
    }
    final seconds = duration.inMicroseconds / Duration.microsecondsPerSecond;
    final rate = audio.displaySampleRate;
    final samples = (seconds * rate).round() * audio.channels;
    return switch (format) {
      ExportFormat.wav16 => 44 + samples * 2,
      ExportFormat.wav24 => 44 + samples * 3,
      ExportFormat.wavFloat => 58 + samples * 4,
      ExportFormat.flac => (samples * (audio.bitsPerSample > 16 ? 3 : 2) * 0.55).round(),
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
  Future<int> trim({
    required String source,
    required String target,
    required int startFrame,
    required int endFrame,
    required int formatCode,
    required int option,
  });
  Future<NativeAudioInfo?> info(String path);
  Future<WaveformPeaks?> peaks(String path, int buckets);
}

class NativeAudioConverter implements AudioConverter {
  const NativeAudioConverter(this.libraryPath);

  final String libraryPath;

  @override
  Future<int> convert({required String source, required String target, required int formatCode, required int option}) {
    final library = libraryPath;
    return Isolate.run(() => exportAudioWithLibrary(library, source, target, formatCode, option));
  }

  @override
  Future<int> trim({
    required String source,
    required String target,
    required int startFrame,
    required int endFrame,
    required int formatCode,
    required int option,
  }) {
    final library = libraryPath;
    return Isolate.run(
      () => trimAudioWithLibrary(library, source, target, startFrame, endFrame, formatCode, option),
    );
  }

  @override
  Future<NativeAudioInfo?> info(String path) {
    final library = libraryPath;
    return Isolate.run(() => audioInfoWithLibrary(library, path));
  }

  @override
  Future<WaveformPeaks?> peaks(String path, int buckets) {
    final library = libraryPath;
    return Isolate.run(() => audioPeaksWithLibrary(library, path, buckets));
  }
}

int defaultOptionFor(ExportFormat format, {AudioInfo? source, int opusBitrateKbps = 64}) => switch (format) {
      ExportFormat.flac => source != null && source.bitsPerSample > 16 && source.container != AudioContainer.opus ? 24 : 16,
      ExportFormat.opus => opusBitrateKbps,
      _ => 0,
    };

class AudioExporter {
  const AudioExporter(this._converter);

  final AudioConverter? _converter;

  bool get canConvert => _converter != null;

  static String targetName(RecordingInfo item, ExportFormat format) => '${item.name}.${format.extension}';

  bool needsConversion(RecordingInfo item, ExportOptions options) {
    final format = item.format;
    if (format == null || format != options.format) {
      return true;
    }
    return false;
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
    final option = defaultOptionFor(options.format, source: item.audio, opusBitrateKbps: options.opusBitrateKbps);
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
