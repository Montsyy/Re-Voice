import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../ffi/audio_bindings.dart';
import '../state/audio_export.dart';
import '../state/engine_messages.dart';
import '../state/model_downloader.dart';
import '../state/playback_controller.dart';
import '../state/recordings_repository.dart';
import '../state/transcript.dart';
import 'app_scope.dart';
import 'export_dialog.dart';
import 'theme.dart';

const int kTrimPeakBuckets = 1200;
const Duration kMinTrimLength = Duration(milliseconds: 100);

int trimOptionFor(RecordingInfo item) {
  final format = item.format;
  if (format == AudioFormat.opus) {
    final duration = item.duration;
    if (duration == null || duration.inMilliseconds <= 0) {
      return 32;
    }
    final kbps = (item.sizeBytes * 8 / duration.inMilliseconds).round();
    return kbps.clamp(12, 256);
  }
  if (format == AudioFormat.flac) {
    final bits = item.audio?.bitsPerSample ?? 16;
    return bits > 16 ? 24 : 16;
  }
  return 0;
}

enum TrimSaveMode { copy, overwrite }

class TrimResult {
  const TrimResult(this.path, this.mode);

  final String path;
  final TrimSaveMode mode;
}

Future<TrimResult> saveTrimmedRecording({
  required AudioConverter converter,
  required RecordingsRepository repository,
  required PlaybackController playback,
  required RecordingInfo item,
  required int startFrame,
  required int endFrame,
  required int sampleRate,
  required TrimSaveMode mode,
}) async {
  final format = item.format ?? AudioFormat.wav16;
  final directory = p.dirname(item.path);
  final extension = p.extension(item.path);
  final target = mode == TrimSaveMode.copy
      ? await RecordingsRepository.uniquePath(directory, '${item.name}_potong', extension)
      : '${item.path}.trim.tmp';
  final result = await converter.trim(
    source: item.path,
    target: target,
    startFrame: startFrame,
    endFrame: endFrame,
    formatCode: format.code,
    option: trimOptionFor(item),
  );
  if (result != EngineResult.ok) {
    await deleteQuietly(File(target));
    throw ExportException('Pemangkasan gagal. ${describeEngineError(result)}');
  }
  final transcript = await TranscriptStore.load(item.path);
  final rate = sampleRate <= 0 ? 1 : sampleRate;
  final from = Duration(microseconds: startFrame * Duration.microsecondsPerSecond ~/ rate);
  final to = Duration(microseconds: endFrame * Duration.microsecondsPerSecond ~/ rate);
  var finalPath = target;
  if (mode == TrimSaveMode.overwrite) {
    playback.release(item.path);
    final original = File(item.path);
    final backup = File('${item.path}.trim.bak');
    try {
      await deleteQuietly(backup);
      await original.rename(backup.path);
      await File(target).rename(item.path);
      await deleteQuietly(backup);
    } on FileSystemException catch (error) {
      if (!await original.exists() && await backup.exists()) {
        await backup.rename(item.path);
      }
      await deleteQuietly(File(target));
      throw ExportException('File asli tidak dapat ditimpa: ${error.osError?.message ?? error.message}');
    }
    finalPath = item.path;
  }
  if (transcript != null) {
    final clipped = transcript.clipped(from, to);
    if (clipped.isEmpty) {
      if (mode == TrimSaveMode.overwrite) {
        await TranscriptStore.delete(finalPath);
      }
    } else {
      await TranscriptStore.save(finalPath, clipped);
    }
  }
  repository.notifyChanged();
  return TrimResult(finalPath, mode);
}

Future<TrimResult?> openTrimEditor(BuildContext context, RecordingInfo item) => Navigator.of(context).push(
      MaterialPageRoute<TrimResult>(builder: (context) => TrimEditorPage(item: item)),
    );

class TrimEditorPage extends StatefulWidget {
  const TrimEditorPage({super.key, required this.item});

  final RecordingInfo item;

  @override
  State<TrimEditorPage> createState() => _TrimEditorPageState();
}

class _TrimEditorPageState extends State<TrimEditorPage> {
  NativeAudioInfo? _info;
  WaveformPeaks? _peaks;
  String? _error;
  bool _loading = true;
  bool _saving = false;
  double _start = 0;
  double _end = 1;
  bool _previewing = false;
  PlaybackController? _playback;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_playback == null) {
      final services = AppScope.of(context);
      _playback = services.playback..addListener(_onPlayback);
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _playback?.removeListener(_onPlayback);
    if (_previewing) {
      _playback?.close();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final converter = AppScope.of(context).converter;
    if (converter == null) {
      setState(() {
        _loading = false;
        _error = 'Pemangkasan tidak tersedia pada platform ini.';
      });
      return;
    }
    try {
      final info = await converter.info(widget.item.path);
      if (info == null || info.lengthFrames <= 0) {
        throw const ExportException('File audio tidak dapat dibaca.');
      }
      final peaks = await converter.peaks(widget.item.path, kTrimPeakBuckets);
      if (!mounted) {
        return;
      }
      setState(() {
        _info = info;
        _peaks = peaks;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Duration get _total => _info?.duration ?? Duration.zero;

  Duration _at(double fraction) => Duration(microseconds: (_total.inMicroseconds * fraction).round());

  int _frameAt(double fraction) => ((_info?.lengthFrames ?? 0) * fraction).round();

  double get _minFraction {
    final total = _total.inMicroseconds;
    return total <= 0 ? 0 : (kMinTrimLength.inMicroseconds / total).clamp(0.0, 1.0);
  }

  bool get _isCurrent => _playback?.isCurrent(widget.item.path) ?? false;

  double? get _playhead {
    final playback = _playback;
    if (playback == null || !_isCurrent) {
      return null;
    }
    final total = playback.status.duration.inMicroseconds;
    return total <= 0 ? null : (playback.status.position.inMicroseconds / total).clamp(0.0, 1.0);
  }

  void _onPlayback() {
    final playback = _playback;
    if (playback == null || !mounted) {
      return;
    }
    if (_previewing && _isCurrent && playback.isPlaying) {
      final head = _playhead;
      if (head != null && head >= _end) {
        playback.togglePlayPause();
        _previewing = false;
      }
    }
    if (_previewing && (!_isCurrent || !playback.isPlaying)) {
      _previewing = false;
    }
    setState(() {});
  }

  void _setStart(double value) {
    setState(() => _start = value.clamp(0.0, math.max(0.0, _end - _minFraction)));
  }

  void _setEnd(double value) {
    setState(() => _end = value.clamp(math.min(1.0, _start + _minFraction), 1.0));
  }

  void _togglePreview() {
    final services = AppScope.of(context);
    final playback = services.playback;
    if (services.recorder.isRecording) {
      showSnack('Pemutaran tidak tersedia saat sedang merekam.');
      return;
    }
    if (_previewing && playback.isPlaying) {
      playback.togglePlayPause();
      _previewing = false;
      setState(() {});
      return;
    }
    final error = playback.play(widget.item.path);
    if (error != null) {
      showSnack(error, error: true);
      return;
    }
    playback.seek(_at(_start));
    _previewing = true;
    setState(() {});
  }

  void showSnack(String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(content: Text(message), backgroundColor: error ? Theme.of(context).colorScheme.error : null),
    );
  }

  Future<void> _save() async {
    final services = AppScope.of(context);
    final converter = services.converter;
    final info = _info;
    if (converter == null || info == null) {
      return;
    }
    final mode = await showDialog<TrimSaveMode>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Simpan hasil pangkas'),
        content: Text(
          'Bagian ${formatTrimTime(_at(_start))} sampai ${formatTrimTime(_at(_end))} '
          '(${formatTrimTime(_at(_end) - _at(_start))}) akan disimpan dalam format '
          '${widget.item.audio?.formatLabel ?? 'asli'}.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Batal')),
          OutlinedButton(
            key: const Key('trim-overwrite'),
            onPressed: () => Navigator.of(context).pop(TrimSaveMode.overwrite),
            child: const Text('Timpa asli'),
          ),
          FilledButton(
            key: const Key('trim-save-copy'),
            onPressed: () => Navigator.of(context).pop(TrimSaveMode.copy),
            child: const Text('Simpan sebagai baru'),
          ),
        ],
      ),
    );
    if (mode == null || !mounted) {
      return;
    }
    if (services.transcription.busy && services.transcription.sessionPath == widget.item.path) {
      showSnack('Tunggu transkrip rekaman ini selesai sebelum memangkas.', error: true);
      return;
    }
    if (_previewing) {
      services.playback.close();
      _previewing = false;
    }
    setState(() => _saving = true);
    try {
      final result = await runWithProgress(
        context,
        'Memangkas rekaman...',
        () => saveTrimmedRecording(
          converter: converter,
          repository: services.repository,
          playback: services.playback,
          item: widget.item,
          startFrame: _frameAt(_start),
          endFrame: _frameAt(_end),
          sampleRate: info.sampleRate,
          mode: mode,
        ),
      );
      if (mounted) {
        Navigator.of(context).pop(result);
      }
    } on Object catch (error) {
      if (mounted) {
        setState(() => _saving = false);
        showSnack('$error', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ready = _info != null && !_loading;
    final whole = _start <= 0 && _end >= 1;
    return Scaffold(
      appBar: AppBar(
        title: Text('Pangkas · ${widget.item.name}', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton.icon(
              key: const Key('trim-save'),
              onPressed: ready && !_saving && !whole ? _save : null,
              icon: const Icon(Icons.content_cut_rounded, size: 18),
              label: const Text('Simpan'),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: theme.colorScheme.error)),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      'Geser pegangan kiri dan kanan untuk memilih bagian yang ingin disimpan.',
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 180,
                      child: TrimWaveform(
                        peaks: _peaks,
                        start: _start,
                        end: _end,
                        playhead: _playhead,
                        onStartChanged: _setStart,
                        onEndChanged: _setEnd,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(child: _TimeBox(label: 'Awal', value: _at(_start))),
                        const SizedBox(width: 8),
                        Expanded(child: _TimeBox(label: 'Durasi', value: _at(_end) - _at(_start), highlight: true)),
                        const SizedBox(width: 8),
                        Expanded(child: _TimeBox(label: 'Akhir', value: _at(_end))),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(
                          key: const Key('trim-preview'),
                          onPressed: _togglePreview,
                          icon: Icon(_previewing && (_playback?.isPlaying ?? false)
                              ? Icons.stop_rounded
                              : Icons.play_arrow_rounded),
                          label: Text(_previewing && (_playback?.isPlaying ?? false) ? 'Stop' : 'Putar seleksi'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _playhead == null ? null : () => _setStart(_playhead!),
                          icon: const Icon(Icons.first_page_rounded),
                          label: const Text('Awal di posisi putar'),
                        ),
                        OutlinedButton.icon(
                          onPressed: _playhead == null ? null : () => _setEnd(_playhead!),
                          icon: const Icon(Icons.last_page_rounded),
                          label: const Text('Akhir di posisi putar'),
                        ),
                        TextButton.icon(
                          key: const Key('trim-reset'),
                          onPressed: whole
                              ? null
                              : () => setState(() {
                                    _start = 0;
                                    _end = 1;
                                  }),
                          icon: const Icon(Icons.restart_alt_rounded),
                          label: const Text('Reset'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Hasil disimpan dalam format yang sama dengan rekaman asli dengan fade 3 ms di tiap ujung '
                      'agar tidak ada bunyi klik. Transkrip ikut dipangkas bila ada.',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
    );
  }
}

String formatTrimTime(Duration value) {
  final ms = value.inMilliseconds < 0 ? 0 : value.inMilliseconds;
  final minutes = ms ~/ 60000;
  final seconds = (ms % 60000) ~/ 1000;
  final tenths = (ms % 1000) ~/ 100;
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}.$tenths';
}

class _TimeBox extends StatelessWidget {
  const _TimeBox({required this.label, required this.value, this.highlight = false});

  final String label;
  final Duration value;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: highlight ? theme.colorScheme.primary.withValues(alpha: 0.12) : theme.colorScheme.surfaceContainerHigh,
      ),
      child: Column(
        children: [
          Text(label, style: theme.textTheme.labelSmall),
          Text(
            formatTrimTime(value),
            key: Key('trim-time-${label.toLowerCase()}'),
            style: theme.textTheme.titleMedium?.copyWith(fontFeatures: kTabularFigures),
          ),
        ],
      ),
    );
  }
}

class TrimWaveform extends StatefulWidget {
  const TrimWaveform({
    super.key,
    required this.peaks,
    required this.start,
    required this.end,
    required this.onStartChanged,
    required this.onEndChanged,
    this.playhead,
  });

  final WaveformPeaks? peaks;
  final double start;
  final double end;
  final double? playhead;
  final ValueChanged<double> onStartChanged;
  final ValueChanged<double> onEndChanged;

  @override
  State<TrimWaveform> createState() => _TrimWaveformState();
}

enum _Handle { start, end }

class _TrimWaveformState extends State<TrimWaveform> {
  _Handle? _active;

  _Handle _nearest(double fraction) =>
      (fraction - widget.start).abs() <= (fraction - widget.end).abs() ? _Handle.start : _Handle.end;

  void _update(double fraction) {
    switch (_active) {
      case _Handle.start:
        widget.onStartChanged(fraction);
      case _Handle.end:
        widget.onEndChanged(fraction);
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = math.max(1.0, constraints.maxWidth);
        double fractionOf(Offset local) => (local.dx / width).clamp(0.0, 1.0);
        return Semantics(
          label: 'Seleksi pangkas',
          child: GestureDetector(
            key: const Key('trim-waveform'),
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (details) {
              final fraction = fractionOf(details.localPosition);
              _active = _nearest(fraction);
              _update(fraction);
            },
            onHorizontalDragUpdate: (details) => _update(fractionOf(details.localPosition)),
            onHorizontalDragEnd: (_) => _active = null,
            onTapUp: (details) {
              final fraction = fractionOf(details.localPosition);
              _active = _nearest(fraction);
              _update(fraction);
              _active = null;
            },
            child: CustomPaint(
              size: Size(width, constraints.maxHeight),
              painter: TrimWaveformPainter(
                peaks: widget.peaks,
                start: widget.start,
                end: widget.end,
                playhead: widget.playhead,
                wave: scheme.primary,
                dimmed: scheme.outline.withValues(alpha: 0.45),
                handle: scheme.tertiary,
                background: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                playheadColor: scheme.onSurface,
              ),
            ),
          ),
        );
      },
    );
  }
}

class TrimWaveformPainter extends CustomPainter {
  TrimWaveformPainter({
    required this.peaks,
    required this.start,
    required this.end,
    required this.playhead,
    required this.wave,
    required this.dimmed,
    required this.handle,
    required this.background,
    required this.playheadColor,
  });

  final WaveformPeaks? peaks;
  final double start;
  final double end;
  final double? playhead;
  final Color wave;
  final Color dimmed;
  final Color handle;
  final Color background;
  final Color playheadColor;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(12)), Paint()..color = background);
    final data = peaks;
    final mid = size.height / 2;
    final amplitude = size.height / 2 - 12;
    if (data != null && data.length > 0) {
      final columns = math.max(1, size.width.floor());
      final inside = Paint()
        ..color = wave
        ..strokeWidth = 1;
      final outside = Paint()
        ..color = dimmed
        ..strokeWidth = 1;
      for (var x = 0; x < columns; x++) {
        final from = x * data.length ~/ columns;
        final to = math.max(from + 1, (x + 1) * data.length ~/ columns);
        var low = 0.0;
        var high = 0.0;
        for (var i = from; i < to && i < data.length; i++) {
          low = math.min(low, data.min[i]);
          high = math.max(high, data.max[i]);
        }
        final fraction = (x + 0.5) / columns;
        final selected = fraction >= start && fraction <= end;
        final top = mid - high.clamp(0.0, 1.0) * amplitude;
        final bottom = mid - low.clamp(-1.0, 0.0) * amplitude;
        canvas.drawLine(
          Offset(x + 0.5, math.min(top, mid - 0.5)),
          Offset(x + 0.5, math.max(bottom, mid + 0.5)),
          selected ? inside : outside,
        );
      }
    }
    final startX = start * size.width;
    final endX = end * size.width;
    final shade = Paint()..color = Colors.black.withValues(alpha: 0.25);
    canvas.drawRect(Rect.fromLTRB(0, 0, startX, size.height), shade);
    canvas.drawRect(Rect.fromLTRB(endX, 0, size.width, size.height), shade);
    final handlePaint = Paint()
      ..color = handle
      ..strokeWidth = 3;
    for (final x in [startX, endX]) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), handlePaint);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, mid), width: 14, height: 36), const Radius.circular(7)),
        Paint()..color = handle,
      );
    }
    final head = playhead;
    if (head != null) {
      final x = head * size.width;
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = playheadColor
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(TrimWaveformPainter oldDelegate) =>
      !identical(oldDelegate.peaks, peaks) ||
      oldDelegate.start != start ||
      oldDelegate.end != end ||
      oldDelegate.playhead != playhead ||
      oldDelegate.wave != wave ||
      oldDelegate.handle != handle;
}
