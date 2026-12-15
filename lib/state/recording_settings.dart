import '../ffi/audio_bindings.dart';

class RecordingSettings {
  const RecordingSettings({this.sampleRate = 48000, this.channels = 1, this.deviceName});

  static const List<int> supportedSampleRates = [44100, 48000];
  static const List<int> supportedChannels = [1, 2];
  static const SampleFormat sampleFormat = SampleFormat.pcm16;
  static const String formatLabel = 'WAV 16-bit PCM';

  final int sampleRate;
  final int channels;
  final String? deviceName;

  static RecordingSettings? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final rate = json['sampleRate'];
    final channels = json['channels'];
    final device = json['deviceName'];
    return RecordingSettings(
      sampleRate: rate is int && supportedSampleRates.contains(rate) ? rate : 48000,
      channels: channels is int && supportedChannels.contains(channels) ? channels : 1,
      deviceName: device is String && device.isNotEmpty ? device : null,
    );
  }

  RecordingSettings copyWith({int? sampleRate, int? channels}) => RecordingSettings(
        sampleRate: sampleRate ?? this.sampleRate,
        channels: channels ?? this.channels,
        deviceName: deviceName,
      );

  RecordingSettings withDevice(String? name) =>
      RecordingSettings(sampleRate: sampleRate, channels: channels, deviceName: name);

  Map<String, Object?> toJson() => {
        'sampleRate': sampleRate,
        'channels': channels,
        'deviceName': deviceName,
      };

  String get channelLabel => channels == 1 ? 'Mono' : 'Stereo';

  @override
  bool operator ==(Object other) =>
      other is RecordingSettings &&
      other.sampleRate == sampleRate &&
      other.channels == channels &&
      other.deviceName == deviceName;

  @override
  int get hashCode => Object.hash(sampleRate, channels, deviceName);
}
