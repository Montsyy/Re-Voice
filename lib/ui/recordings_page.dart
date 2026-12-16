import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../ffi/audio_bindings.dart';
import '../state/audio_export.dart';
import '../state/recordings_repository.dart';
import 'app_scope.dart';
import 'export_dialog.dart';
import 'formatters.dart';
import 'theme.dart';
import 'transcript_ui.dart';
import 'trim_editor_page.dart';

enum RecordingAction { play, rename, trim, transcript, share, export, delete }

class RecordingsPage extends StatefulWidget {
  const RecordingsPage({super.key});

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends State<RecordingsPage> {
  AppServices? _services;
  List<RecordingInfo> _items = const [];
  bool _loading = true;
  String? _error;
  int _loadToken = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = AppScope.of(context);
    if (!identical(services, _services)) {
      _services?.repository.revision.removeListener(_reload);
      _services = services;
      services.repository.revision.addListener(_reload);
      _reload();
    }
  }

  @override
  void dispose() {
    _services?.repository.revision.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final services = _services;
    if (services == null) {
      return;
    }
    final token = ++_loadToken;
    setState(() => _loading = true);
    try {
      final items = await services.repository.list();
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _items = items;
        _error = null;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || token != _loadToken) {
        return;
      }
      setState(() {
        _error = 'Daftar rekaman tidak dapat dibaca: $error';
        _loading = false;
      });
    }
  }

  void _toast(String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      return;
    }
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
      ),
    );
  }

  Future<void> _handle(RecordingAction action, RecordingInfo item, Rect? origin) async {
    switch (action) {
      case RecordingAction.play:
        _play(item);
      case RecordingAction.rename:
        await _rename(item);
      case RecordingAction.trim:
        await _trim(item);
      case RecordingAction.transcript:
        await _transcript(item);
      case RecordingAction.share:
        await _share(item, origin);
      case RecordingAction.export:
        await _export(item);
      case RecordingAction.delete:
        await _delete(item);
    }
  }

  Future<ExportOptions?> _askOptions(RecordingInfo item, {required String title, required String confirm}) async {
    final services = _services!;
    final options = await showDialog<ExportOptions>(
      context: context,
      builder: (context) => ExportOptionsDialog(
        title: title,
        confirmLabel: confirm,
        item: item,
        initial: services.lastExportOptions,
        canConvert: services.exporter.canConvert,
      ),
    );
    if (options != null) {
      services.lastExportOptions = options;
    }
    return options;
  }

  Future<void> _share(RecordingInfo item, Rect? origin) async {
    final services = _services!;
    final options = await _askOptions(item, title: 'Bagikan sebagai', confirm: 'Bagikan');
    if (options == null || !mounted) {
      return;
    }
    try {
      final String path;
      if (services.exporter.needsConversion(item, options)) {
        final directory = await services.exportCacheDirectory();
        if (!mounted) {
          return;
        }
        path = await runWithProgress(
          context,
          'Mengonversi ke ${options.format.label}...',
          () => services.exporter.exportToTemporary(item, options, directory),
        );
      } else {
        path = item.path;
      }
      await services.fileActions.share(path, mimeType: options.format.mimeType, origin: origin);
    } on Object catch (error) {
      _toast('Gagal membagikan rekaman: $error', error: true);
    }
  }

  Future<void> _export(RecordingInfo item) async {
    final services = _services!;
    final options = await _askOptions(item, title: 'Ekspor sebagai', confirm: 'Pilih lokasi...');
    if (options == null || !mounted) {
      return;
    }
    try {
      final target = await services.fileActions.pickExportTarget(
        AudioExporter.targetName(item, options.format),
        options.format,
      );
      if (target == null || !mounted) {
        return;
      }
      await runWithProgress(
        context,
        services.exporter.needsConversion(item, options)
            ? 'Mengonversi ke ${options.format.label}...'
            : 'Menyalin rekaman...',
        () => services.exporter.exportTo(item, options, target),
      );
      _toast('Diekspor ke $target');
    } on Object catch (error) {
      _toast('Gagal mengekspor rekaman: $error', error: true);
    }
  }

  Future<void> _trim(RecordingInfo item) async {
    final services = _services!;
    if (services.converter == null) {
      _toast('Pemangkasan tidak tersedia pada platform ini.', error: true);
      return;
    }
    final result = await openTrimEditor(context, item);
    if (result == null || !mounted) {
      return;
    }
    _toast(
      result.mode == TrimSaveMode.copy
          ? 'Hasil pangkas disimpan sebagai "${p.basenameWithoutExtension(result.path)}".'
          : 'Rekaman "${item.name}" berhasil dipangkas.',
    );
  }

  Future<void> _transcript(RecordingInfo item) async {
    if (item.hasTranscript) {
      await openTranscriptPage(context, item.path);
      return;
    }
    final transcript = await runFileTranscription(context, item.path);
    if (transcript != null && !transcript.isEmpty && mounted) {
      await openTranscriptPage(context, item.path);
    }
  }

  void _play(RecordingInfo item) {
    final services = _services!;
    if (services.recorder.isRecording) {
      _toast('Pemutaran tidak tersedia saat sedang merekam.');
      return;
    }
    final playback = services.playback;
    final error = playback.isCurrent(item.path) ? playback.togglePlayPause() : playback.play(item.path);
    if (error != null) {
      _toast(error, error: true);
    }
  }

  Future<void> _rename(RecordingInfo item) async {
    final services = _services!;
    final newName = await showDialog<String>(
      context: context,
      builder: (context) => RenameDialog(
        initialName: item.name,
        extension: item.extension,
        onSubmit: (name) async {
          services.playback.release(item.path);
          try {
            await services.repository.rename(item, name);
            return null;
          } on RecordingNameException catch (error) {
            return error.message;
          }
        },
      ),
    );
    if (newName != null && mounted) {
      _toast('Nama rekaman diganti menjadi "$newName".');
    }
  }

  Future<void> _delete(RecordingInfo item) async {
    final services = _services!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Hapus rekaman?'),
        content: Text(
          'File "${item.fileName}"${item.hasTranscript ? ' beserta transkripnya' : ''} akan dihapus secara permanen '
          'dari perangkat.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Batal')),
          FilledButton(
            key: const Key('confirm-delete'),
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    services.playback.release(item.path);
    try {
      await services.repository.delete(item);
      _toast('Rekaman "${item.name}" dihapus.');
    } on Object catch (error) {
      _toast('Gagal menghapus rekaman: $error', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final theme = Theme.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _loading && _items.isEmpty ? 'Memuat rekaman...' : recordingsSummary(_items),
                  style: theme.textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Muat ulang',
                onPressed: _reload,
                icon: const Icon(Icons.refresh_rounded),
              ),
              if (services.fileActions.canOpenFolder)
                IconButton(
                  tooltip: 'Buka folder rekaman',
                  onPressed: () async {
                    final dir = await services.repository.directory();
                    final opened = await services.fileActions.openFolder(dir.path);
                    if (!opened) {
                      _toast('Folder tidak dapat dibuka: ${dir.path}', error: true);
                    }
                  },
                  icon: const Icon(Icons.folder_open_outlined),
                ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ),
        Expanded(
          child: _items.isEmpty && !_loading
              ? const _EmptyState()
              : ListenableBuilder(
                  listenable: Listenable.merge([services.recorder, services.playback, services.transcription]),
                  builder: (context, _) => ListView.separated(
                    key: const Key('recordings-list'),
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                    itemCount: _items.length,
                    separatorBuilder: (context, index) => const Divider(height: 1, indent: 72),
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      return RecordingTile(
                        item: item,
                        active: services.recorder.activeRecordingPath == item.path,
                        playbackBlocked: services.recorder.isRecording,
                        current: services.playback.isCurrent(item.path),
                        playing: services.playback.isCurrent(item.path) && services.playback.isPlaying,
                        canShare: services.fileActions.canShare,
                        canExport: services.fileActions.canExport,
                        canTrim: services.converter != null && !services.recorder.isRecording,
                        canTranscribe: services.transcription.available &&
                            !services.transcription.busy &&
                            !services.recorder.isRecording,
                        onAction: (action, origin) => _handle(action, item, origin),
                      );
                    },
                  ),
                ),
        ),
        PlayerBar(onError: (message) => _toast(message, error: true)),
      ],
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.library_music_outlined, size: 64, color: theme.colorScheme.outline),
            const SizedBox(height: 16),
            Text('Belum ada rekaman', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              'Rekaman yang Anda buat akan muncul di sini.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class RecordingTile extends StatelessWidget {
  const RecordingTile({
    super.key,
    required this.item,
    required this.active,
    required this.playbackBlocked,
    required this.current,
    required this.playing,
    required this.canShare,
    required this.canExport,
    required this.onAction,
    this.canTrim = true,
    this.canTranscribe = true,
  });

  final RecordingInfo item;
  final bool active;
  final bool playbackBlocked;
  final bool current;
  final bool playing;
  final bool canShare;
  final bool canExport;
  final bool canTrim;
  final bool canTranscribe;
  final void Function(RecordingAction action, Rect? origin) onAction;

  String _subtitle() {
    if (active) {
      return 'Sedang merekam...';
    }
    final audio = item.audio;
    final duration = audio?.duration;
    final parts = <String>[
      formatDateTime(item.modified),
      if (duration != null) formatDuration(duration),
      if (audio != null) '${audio.formatLabel} ${formatSampleRate(audio.displaySampleRate)} ${formatChannels(audio.channels)}',
      formatBytes(item.sizeBytes),
      if (item.hasTranscript) 'Transkrip',
    ];
    return parts.join(' · ');
  }

  Rect? _originOf(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      return box.localToGlobal(Offset.zero) & box.size;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canPlay = !active && !playbackBlocked;
    return ListTile(
      key: Key('recording-${item.fileName}'),
      selected: current,
      leading: active
          ? const Icon(Icons.fiber_manual_record_rounded, color: RevoiceColors.record)
          : IconButton.filledTonal(
              tooltip: playing ? 'Jeda' : 'Putar',
              onPressed: canPlay ? () => onAction(RecordingAction.play, null) : null,
              icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
            ),
      title: Row(
        children: [
          Flexible(child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (item.hasTranscript) ...[
            const SizedBox(width: 6),
            Icon(Icons.subtitles_outlined, size: 16, color: theme.colorScheme.primary),
          ],
        ],
      ),
      subtitle: Text(
        _subtitle(),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall?.copyWith(fontFeatures: kTabularFigures),
      ),
      onTap: canPlay ? () => onAction(RecordingAction.play, null) : null,
      trailing: active
          ? null
          : Builder(
              builder: (context) => PopupMenuButton<RecordingAction>(
                key: Key('menu-${item.fileName}'),
                tooltip: 'Aksi rekaman',
                onSelected: (action) => onAction(action, _originOf(context)),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: RecordingAction.play,
                    enabled: canPlay,
                    child: ListTile(
                      leading: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                      title: Text(playing ? 'Jeda' : 'Putar'),
                    ),
                  ),
                  const PopupMenuItem(
                    value: RecordingAction.rename,
                    child: ListTile(leading: Icon(Icons.drive_file_rename_outline_rounded), title: Text('Ganti nama')),
                  ),
                  PopupMenuItem(
                    value: RecordingAction.trim,
                    enabled: canTrim,
                    child: const ListTile(leading: Icon(Icons.content_cut_rounded), title: Text('Pangkas...')),
                  ),
                  PopupMenuItem(
                    value: RecordingAction.transcript,
                    enabled: item.hasTranscript || canTranscribe,
                    child: ListTile(
                      leading: const Icon(Icons.subtitles_outlined),
                      title: Text(item.hasTranscript ? 'Lihat transkrip' : 'Buat transkrip'),
                    ),
                  ),
                  if (canShare)
                    const PopupMenuItem(
                      value: RecordingAction.share,
                      child: ListTile(leading: Icon(Icons.share_rounded), title: Text('Bagikan...')),
                    ),
                  if (canExport)
                    const PopupMenuItem(
                      value: RecordingAction.export,
                      child: ListTile(leading: Icon(Icons.save_alt_rounded), title: Text('Ekspor...')),
                    ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: RecordingAction.delete,
                    child: ListTile(
                      leading: Icon(Icons.delete_outline_rounded, color: theme.colorScheme.error),
                      title: Text('Hapus', style: TextStyle(color: theme.colorScheme.error)),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class RenameDialog extends StatefulWidget {
  const RenameDialog({super.key, required this.initialName, required this.onSubmit, this.extension = '.wav'});

  final String initialName;
  final String extension;
  final Future<String?> Function(String name) onSubmit;

  @override
  State<RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<RenameDialog> {
  late final TextEditingController _controller = TextEditingController(text: widget.initialName)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initialName.length);
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final validation = RecordingsRepository.validateName(_controller.text);
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    final name = RecordingsRepository.normalizeName(_controller.text);
    if (name == widget.initialName) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _saving = true);
    final error = await widget.onSubmit(name);
    if (!mounted) {
      return;
    }
    if (error != null) {
      setState(() {
        _error = error;
        _saving = false;
      });
      return;
    }
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Ganti nama rekaman'),
      content: TextField(
        key: const Key('rename-field'),
        controller: _controller,
        autofocus: true,
        enabled: !_saving,
        decoration: InputDecoration(
          labelText: 'Nama file',
          suffixText: widget.extension,
          errorText: _error,
          errorMaxLines: 3,
        ),
        onChanged: (_) {
          if (_error != null) {
            setState(() => _error = null);
          }
        },
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.of(context).pop(), child: const Text('Batal')),
        FilledButton(
          key: const Key('confirm-rename'),
          onPressed: _saving ? null : _submit,
          child: const Text('Simpan'),
        ),
      ],
    );
  }
}

class PlayerBar extends StatelessWidget {
  const PlayerBar({super.key, required this.onError});

  final ValueChanged<String> onError;

  @override
  Widget build(BuildContext context) {
    final playback = AppScope.of(context).playback;
    return ListenableBuilder(
      listenable: playback,
      builder: (context, _) {
        final path = playback.currentPath;
        if (path == null) {
          return const SizedBox.shrink();
        }
        final theme = Theme.of(context);
        final status = playback.status;
        final finished = status.state == PlayerState.finished;
        return Material(
          key: const Key('player-bar'),
          color: theme.colorScheme.surfaceContainerHigh,
          elevation: 2,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
            child: Row(
              children: [
                IconButton.filled(
                  tooltip: playback.isPlaying ? 'Jeda' : 'Putar',
                  onPressed: () {
                    final error = playback.togglePlayPause();
                    if (error != null) {
                      onError(error);
                    }
                  },
                  icon: Icon(
                    playback.isPlaying
                        ? Icons.pause_rounded
                        : finished
                            ? Icons.replay_rounded
                            : Icons.play_arrow_rounded,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          p.basenameWithoutExtension(path),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      SeekBar(
                        position: status.position,
                        duration: status.duration,
                        onSeek: playback.seek,
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Tutup pemutar',
                  onPressed: playback.close,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class SeekBar extends StatefulWidget {
  const SeekBar({super.key, required this.position, required this.duration, required this.onSeek});

  final Duration position;
  final Duration duration;
  final ValueChanged<Duration> onSeek;

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = widget.duration.inMicroseconds;
    final current = total > 0 ? (widget.position.inMicroseconds / total).clamp(0.0, 1.0) : 0.0;
    final value = _dragValue ?? current;
    final shown = Duration(microseconds: (value * total).round());
    final style = theme.textTheme.labelSmall?.copyWith(fontFeatures: kTabularFigures);
    return Row(
      children: [
        SizedBox(width: 48, child: Text(formatDuration(shown), textAlign: TextAlign.right, style: style)),
        Expanded(
          child: Slider(
            key: const Key('seek-slider'),
            value: value,
            onChanged: total > 0 ? (v) => setState(() => _dragValue = v) : null,
            onChangeEnd: total > 0
                ? (v) {
                    setState(() => _dragValue = null);
                    widget.onSeek(Duration(microseconds: (v * total).round()));
                  }
                : null,
            semanticFormatterCallback: (v) => formatDuration(Duration(microseconds: (v * total).round())),
          ),
        ),
        SizedBox(width: 48, child: Text(formatDuration(widget.duration), style: style)),
      ],
    );
  }
}

String recordingsSummary(List<RecordingInfo> items) {
  final total = items.fold<Duration>(Duration.zero, (sum, item) => sum + (item.duration ?? Duration.zero));
  return '${items.length} rekaman · ${formatDuration(total)}';
}
