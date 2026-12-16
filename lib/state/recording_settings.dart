import '../ffi/audio_bindings.dart';

extension RecordingFormatLabel on AudioFormat {
  String get shortLabel => switch (this) {
        AudioFormat.wav16 => 'WAV 16',
        AudioFormat.wav24 => 'WAV 24',
        AudioFormat.wavFloat => 'WAV float',
        AudioFormat.flac => 'FLAC',
        AudioFormat.opus => 'Opus',
      };

  String get recordingDescription => switch (this) {
        AudioFormat.wav16 => 'Tanpa kompresi, kualitas CD, dengan dithering TPDF.',
        AudioFormat.wav24 => 'Tanpa kompresi, headroom lebih lega untuk diedit ulang.',
        AudioFormat.wavFloat => 'Tanpa kompresi dan tanpa clipping digital di file. Paling besar.',
        AudioFormat.flac => 'Lossless 16-bit, kualitas sama dengan WAV 16 dengan ukuran sekitar setengahnya.',
        AudioFormat.opus => 'Terkompresi untuk suara. File jauh lebih kecil, kualitas tetap jernih.',
      };

  bool get spaceSaving => this == AudioFormat.opus || this == AudioFormat.flac;
}

class RecordingSettings {
  const RecordingSettings({
    this.sampleRate = 48000,
    this.channels = 1,
    this.format = AudioFormat.wav16,
    this.opusBitrateKbps = 32,
    this.deviceName,
    this.monitorGainDb = 0,
  });

  static const double minMonitorGainDb = -30;
  static const double maxMonitorGainDb = 6;

  static double clampMonitorGain(double value) =>
      value.isFinite ? value.clamp(minMonitorGainDb, maxMonitorGainDb).toDouble() : 0;

  static const List<int> supportedSampleRates = [44100, 48000];
  static const List<int> supportedChannels = [1, 2];
  static const List<int> opusBitrates = [16, 24, 32, 48, 64, 96];

  final int sampleRate;
  final int channels;
  final AudioFormat format;
  final int opusBitrateKbps;
  final String? deviceName;
  final double monitorGainDb;

  static RecordingSettings? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final rate = json['sampleRate'];
    final channels = json['channels'];
    final device = json['deviceName'];
    final bitrate = json['opusBitrateKbps'];
    final monitor = json['monitorGainDb'];
    return RecordingSettings(
      sampleRate: rate is int && supportedSampleRates.contains(rate) ? rate : 48000,
      channels: channels is int && supportedChannels.contains(channels) ? channels : 1,
      format: _formatFromJson(json['format'], json['sampleFormat']),
      opusBitrateKbps: bitrate is int && opusBitrates.contains(bitrate) ? bitrate : 32,
      deviceName: device is String && device.isNotEmpty ? device : null,
      monitorGainDb: monitor is num ? clampMonitorGain(monitor.toDouble()) : 0,
    );
  }

  static AudioFormat _formatFromJson(Object? format, Object? legacy) {
    for (final value in AudioFormat.values) {
      if (value.name == format) {
        return value;
      }
    }
    return switch (legacy) {
      'pcm24' => AudioFormat.wav24,
      'float32' => AudioFormat.wavFloat,
      _ => AudioFormat.wav16,
    };
  }

  RecordingSettings copyWith({int? sampleRate, int? channels, AudioFormat? format, int? opusBitrateKbps}) =>
      RecordingSettings(
        sampleRate: sampleRate ?? this.sampleRate,
        channels: channels ?? this.channels,
        format: format ?? this.format,
        opusBitrateKbps: opusBitrateKbps ?? this.opusBitrateKbps,
        deviceName: deviceName,
        monitorGainDb: monitorGainDb,
      );

  RecordingSettings withMonitorGain(double gainDb) => RecordingSettings(
        sampleRate: sampleRate,
        channels: channels,
        format: format,
        opusBitrateKbps: opusBitrateKbps,
        deviceName: deviceName,
        monitorGainDb: clampMonitorGain(gainDb),
      );

  RecordingSettings withDevice(String? name) => RecordingSettings(
        sampleRate: sampleRate,
        channels: channels,
        format: format,
        opusBitrateKbps: opusBitrateKbps,
        deviceName: name,
        monitorGainDb: monitorGainDb,
      );

  bool sameInputAs(RecordingSettings other) =>
      other.sampleRate == sampleRate && other.channels == channels && other.deviceName == deviceName;

  int get engineOption => switch (format) {
        AudioFormat.flac => 16,
        AudioFormat.opus => opusBitrateKbps,
        _ => 0,
      };

  String get fileExtension => '.${format.extension}';

  int bytesPerMinute() {
    final samplesPerMinute = sampleRate * channels * 60;
    return switch (format) {
      AudioFormat.wav16 => samplesPerMinute * 2,
      AudioFormat.wav24 => samplesPerMinute * 3,
      AudioFormat.wavFloat => samplesPerMinute * 4,
      AudioFormat.flac => (samplesPerMinute * 2 * 0.5).round(),
      AudioFormat.opus => opusBitrateKbps * 1000 * 60 ~/ 8,
    };
  }

  Map<String, Object?> toJson() => {
        'sampleRate': sampleRate,
        'channels': channels,
        'format': format.name,
        'opusBitrateKbps': opusBitrateKbps,
        'deviceName': deviceName,
        'monitorGainDb': monitorGainDb,
      };

  String get formatLabel => format == AudioFormat.opus ? 'Opus $opusBitrateKbps kbps' : format.label;

  String get channelLabel => channels == 1 ? 'Mono' : 'Stereo';

  @override
  bool operator ==(Object other) =>
      other is RecordingSettings &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.format == format &&
      other.opusBitrateKbps == opusBitrateKbps &&
      other.deviceName == deviceName &&
      other.monitorGainDb == monitorGainDb;

  @override
  int get hashCode => Object.hash(sampleRate, channels, format, opusBitrateKbps, deviceName, monitorGainDb);
}
