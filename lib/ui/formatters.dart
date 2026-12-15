const List<String> _months = ['Jan', 'Feb', 'Mar', 'Apr', 'Mei', 'Jun', 'Jul', 'Agu', 'Sep', 'Okt', 'Nov', 'Des'];

String _two(int value) => value.toString().padLeft(2, '0');

String formatElapsed(Duration duration) {
  final totalTenths = duration.inMilliseconds ~/ 100;
  final tenths = totalTenths % 10;
  final totalSeconds = totalTenths ~/ 10;
  final seconds = totalSeconds % 60;
  final minutes = (totalSeconds ~/ 60) % 60;
  final hours = totalSeconds ~/ 3600;
  final base = hours > 0 ? '$hours:${_two(minutes)}:${_two(seconds)}' : '${_two(minutes)}:${_two(seconds)}';
  return '$base.$tenths';
}

String formatDuration(Duration duration) {
  final totalSeconds = duration.inSeconds;
  final seconds = totalSeconds % 60;
  final minutes = (totalSeconds ~/ 60) % 60;
  final hours = totalSeconds ~/ 3600;
  return hours > 0 ? '$hours:${_two(minutes)}:${_two(seconds)}' : '${_two(minutes)}:${_two(seconds)}';
}

String formatBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

String formatDateTime(DateTime time) {
  final local = time.toLocal();
  return '${local.day} ${_months[local.month - 1]} ${local.year} ${_two(local.hour)}:${_two(local.minute)}';
}

String formatSampleRate(int sampleRate) {
  if (sampleRate <= 0) {
    return '-';
  }
  final khz = sampleRate / 1000;
  return khz == khz.roundToDouble() ? '${khz.round()} kHz' : '${khz.toStringAsFixed(1)} kHz';
}

String formatChannels(int channels) => switch (channels) {
      1 => 'Mono',
      2 => 'Stereo',
      _ => '$channels kanal',
    };

String formatDb(double db, {int decimals = 1}) {
  if (db <= -119.5) {
    return '-inf';
  }
  return db.toStringAsFixed(decimals);
}
