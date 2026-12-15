import '../ffi/audio_bindings.dart';

extension SampleFormatLabel on SampleFormat {
  String get label => switch (this) {
        SampleFormat.pcm16 => 'WAV 16-bit PCM',
        SampleFormat.pcm24 => 'WAV 24-bit PCM',
        SampleFormat.float32 => 'WAV 32-bit float',
      };

  String get shortLabel => switch (this) {
        SampleFormat.pcm16 => '16-bit',
        SampleFormat.pcm24 => '24-bit',
        SampleFormat.float32 => '32-bit float',
      };

  String get description => switch (this) {
        SampleFormat.pcm16 => 'Ukuran terkecil, kualitas CD, dengan dithering TPDF.',
        SampleFormat.pcm24 => 'Headroom lebih lega untuk diedit ulang, file 1,5 kali lebih besar.',
        SampleFormat.float32 => 'Tanpa clipping digital di file, file 2 kali lebih besar.',
      };
}

class RecordingSettings {
  const RecordingSettings({
    this.sampleRate = 48000,
    this.channels = 1,
    this.sampleFormat = SampleFormat.pcm16,
    this.deviceName,
  });

  static const List<int> supportedSampleRates = [44100, 48000];
  static const List<int> supportedChannels = [1, 2];

  final int sampleRate;
  final int channels;
  final SampleFormat sampleFormat;
  final String? deviceName;

  static RecordingSettings? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final rate = json['sampleRate'];
    final channels = json['channels'];
    final format = json['sampleFormat'];
    final device = json['deviceName'];
    return RecordingSettings(
      sampleRate: rate is int && supportedSampleRates.contains(rate) ? rate : 48000,
      channels: channels is int && supportedChannels.contains(channels) ? channels : 1,
      sampleFormat: SampleFormat.values.firstWhere((value) => value.name == format, orElse: () => SampleFormat.pcm16),
      deviceName: device is String && device.isNotEmpty ? device : null,
    );
  }

  RecordingSettings copyWith({int? sampleRate, int? channels, SampleFormat? sampleFormat}) => RecordingSettings(
        sampleRate: sampleRate ?? this.sampleRate,
        channels: channels ?? this.channels,
        sampleFormat: sampleFormat ?? this.sampleFormat,
        deviceName: deviceName,
      );

  RecordingSettings withDevice(String? name) =>
      RecordingSettings(sampleRate: sampleRate, channels: channels, sampleFormat: sampleFormat, deviceName: name);

  bool sameInputAs(RecordingSettings other) =>
      other.sampleRate == sampleRate && other.channels == channels && other.deviceName == deviceName;

  Map<String, Object?> toJson() => {
        'sampleRate': sampleRate,
        'channels': channels,
        'sampleFormat': sampleFormat.name,
        'deviceName': deviceName,
      };

  String get formatLabel => sampleFormat.label;

  String get channelLabel => channels == 1 ? 'Mono' : 'Stereo';

  @override
  bool operator ==(Object other) =>
      other is RecordingSettings &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.sampleFormat == sampleFormat &&
      other.deviceName == deviceName;

  @override
  int get hashCode => Object.hash(sampleRate, channels, sampleFormat, deviceName);
}
