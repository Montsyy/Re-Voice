import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../ffi/audio_bindings.dart';
import '../state/file_actions.dart';
import '../state/recorder_controller.dart';
import '../state/transcript.dart';
import '../state/transcription_controller.dart';
import '../state/transcription_settings.dart';
import 'app_scope.dart';
import 'formatters.dart';
import 'theme.dart';

void showToast(BuildContext context, String message, {bool error = false}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    return;
  }
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(content: Text(message), backgroundColor: error ? Theme.of(context).colorScheme.error : null),
  );
}

Future<void> copyTranscriptText(BuildContext context, Transcript transcript, {bool timed = false}) async {
  final text = timed ? transcript.toTimedText() : transcript.toPlainText();
  if (text.isEmpty) {
    showToast(context, 'Belum ada teks untuk disalin.');
    return;
  }
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    showToast(context, timed ? 'Transkrip dengan waktu disalin.' : 'Transkrip disalin ke clipboard.');
  }
}

String transcriptFileContent(Transcript transcript, TextExportKind kind) => switch (kind) {
      TextExportKind.plain => '${transcript.toTimedText()}\n',
      TextExportKind.subtitle => transcript.toSrt(),
    };

Future<void> exportTranscript(
  BuildContext context,
  Transcript transcript,
  String baseName,
  TextExportKind kind, {
  Rect? origin,
}) async {
  final services = AppScope.of(context);
  final actions = services.fileActions;
  final content = transcriptFileContent(transcript, kind);
  final fileName = '$baseName.${kind.extension}';
  try {
    if (actions.canExport) {
      final target = await actions.pickTextTarget(fileName, kind);
      if (target == null) {
        return;
      }
      await File(target).writeAsString(content, flush: true);
      if (context.mounted) {
        showToast(context, 'Transkrip diekspor ke $target');
      }
      return;
    }
    if (actions.canShare) {
      final directory = await services.exportCacheDirectory();
      await directory.create(recursive: true);
      final file = File(p.join(directory.path, fileName));
      await file.writeAsString(content, flush: true);
      await actions.share(file.path, mimeType: kind.mimeType, origin: origin);
      return;
    }
    await Clipboard.setData(ClipboardData(text: content));
    if (context.mounted) {
      showToast(context, 'Isi ${kind.label} disalin ke clipboard.');
    }
  } on Object catch (error) {
    if (context.mounted) {
      showToast(context, 'Gagal mengekspor transkrip: $error', error: true);
    }
  }
}

class LiveTranscriptCard extends StatefulWidget {
  const LiveTranscriptCard({super.key, required this.transcription, required this.recorder});

  final TranscriptionController transcription;
  final RecorderController recorder;

  @override
  State<LiveTranscriptCard> createState() => _LiveTranscriptCardState();
}

class _LiveTranscriptCardState extends State<LiveTranscriptCard> {
  final ScrollController _scroll = ScrollController();
  int _seenRevision = -1;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToEnd(int revision) {
    if (revision == _seenRevision) {
      return;
    }
    _seenRevision = revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.transcription;
    return ListenableBuilder(
      listenable: Listenable.merge([controller, widget.recorder]),
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final settings = controller.settings;
        final enabled = settings.liveEnabled && controller.available;
        final showText = controller.phase == TranscriptionPhase.live ||
            (controller.phase == TranscriptionPhase.idle && controller.segments.isNotEmpty);
        if (showText) {
          _scrollToEnd(controller.revision);
        }
        return Card(
          key: const Key('live-transcript-card'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.subtitles_outlined, color: enabled ? scheme.primary : scheme.outline),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Transkrip Langsung', style: theme.textTheme.titleMedium),
                          Text(
                            controller.available
                                ? 'Ubah suara menjadi teks saat merekam, sepenuhnya di perangkat.'
                                : 'Tidak didukung di perangkat ini.',
                            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      key: const Key('switch-live-transcript'),
                      value: enabled,
                      onChanged: controller.available && controller.initialized && !widget.recorder.isRecording
                          ? (value) => unawaited(controller.setLiveEnabled(value))
                          : null,
                    ),
                  ],
                ),
                if (controller.available) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ActionChip(
                          key: const Key('transcript-language'),
                          avatar: const Icon(Icons.translate_rounded, size: 18),
                          label: Text(transcriptionLanguageLabel(settings.language)),
                          onPressed: () => showTranscriptionSettingsSheet(context),
                        ),
                        ActionChip(
                          key: const Key('transcript-model'),
                          avatar: const Icon(Icons.memory_rounded, size: 18),
                          label: Text('Model ${settings.model.label}'),
                          onPressed: () => showTranscriptionSettingsSheet(context),
                        ),
                      ],
                    ),
                  ),
                  if (settings.liveEnabled) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ModelStatusLine(controller: controller),
                    ),
                  ],
                ],
                if (controller.notice != null) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      controller.notice!,
                      key: const Key('transcript-notice'),
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.tertiary),
                    ),
                  ),
                ],
                if (showText) ...[
                  const SizedBox(height: 12),
                  Container(
                    constraints: const BoxConstraints(minHeight: 72, maxHeight: 220),
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: controller.segments.isEmpty
                        ? Align(
                            alignment: Alignment.topLeft,
                            child: Text(
                              controller.liveRunning ? 'Mendengarkan...' : 'Belum ada teks.',
                              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          )
                        : SingleChildScrollView(
                            controller: _scroll,
                            child: SelectableText(
                              controller.currentTranscript.toPlainText(),
                              key: const Key('live-transcript-text'),
                              style: theme.textTheme.bodyLarge,
                            ),
                          ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _progressLabel(controller),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFeatures: kTabularFigures,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('copy-live-transcript'),
                        tooltip: 'Salin teks',
                        onPressed: controller.segments.isEmpty
                            ? null
                            : () => copyTranscriptText(context, controller.currentTranscript),
                        icon: const Icon(Icons.copy_rounded),
                      ),
                      if (controller.phase == TranscriptionPhase.idle && controller.sessionPath != null)
                        IconButton(
                          tooltip: 'Buka transkrip',
                          onPressed: () => openTranscriptPage(context, controller.sessionPath!),
                          icon: const Icon(Icons.open_in_new_rounded),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  String _progressLabel(TranscriptionController controller) {
    final status = controller.status;
    if (controller.phase == TranscriptionPhase.live) {
      final pending = status.pending.inMilliseconds / 1000;
      if (!controller.liveRunning) {
        return 'Menyelesaikan transkrip...';
      }
      return pending >= 1 ? 'Memproses, tertinggal ${pending.toStringAsFixed(0)} detik' : 'Memproses';
    }
    final count = controller.segments.length;
    return count == 0 ? '' : 'Transkrip terakhir · $count segmen';
  }
}

class ModelStatusLine extends StatelessWidget {
  const ModelStatusLine({super.key, required this.controller});

  final TranscriptionController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final model = controller.settings.model;
    final style = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    if (controller.downloading != null) {
      final downloading = controller.downloading!;
      final progress = controller.downloadProgress;
      return Column(
        key: const Key('model-downloading'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Mengunduh model ${downloading.label}: ${formatBytes(controller.downloadReceived)}'
                  '${progress == null ? '' : ' (${(progress * 100).round()}%)'}',
                  style: style,
                ),
              ),
              TextButton(onPressed: controller.cancelDownload, child: const Text('Batal')),
            ],
          ),
          LinearProgressIndicator(value: progress),
        ],
      );
    }
    if (!controller.modelInstalled) {
      return Row(
        key: const Key('model-missing'),
        children: [
          Expanded(
            child: Text(
              controller.downloadError ??
                  'Model ${model.label} (±${formatBytes(model.approximateBytes)}) perlu diunduh sekali. '
                      'Setelah itu transkrip berjalan offline.',
              style: controller.downloadError == null ? style : style?.copyWith(color: scheme.error),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            key: const Key('download-model'),
            onPressed: () => unawaited(controller.downloadModel()),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(controller.downloadError == null ? 'Unduh' : 'Coba lagi'),
          ),
        ],
      );
    }
    if (controller.modelState == ModelState.loading) {
      return Row(
        children: [
          const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 8),
          Text('Memuat model ${model.label}...', style: style),
        ],
      );
    }
    if (controller.modelState == ModelState.failed || (!controller.modelReady && controller.modelError != null)) {
      return Row(
        children: [
          Expanded(
            child: Text(controller.modelError ?? 'Model gagal dimuat.', style: style?.copyWith(color: scheme.error)),
          ),
          TextButton(onPressed: () => unawaited(controller.ensureModelLoaded()), child: const Text('Coba lagi')),
        ],
      );
    }
    if (!controller.modelReady) {
      return Row(
        children: [
          Expanded(child: Text('Model ${model.label} siap dimuat.', style: style)),
          TextButton(onPressed: () => unawaited(controller.ensureModelLoaded()), child: const Text('Muat')),
        ],
      );
    }
    return Text(
      'Model ${model.label} siap. Teks muncul beberapa detik setelah Anda berbicara.',
      key: const Key('model-ready'),
      style: style,
    );
  }
}

Future<void> showTranscriptionSettingsSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => const TranscriptionSettingsSheet(),
    );

class TranscriptionSettingsSheet extends StatelessWidget {
  const TranscriptionSettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final controller = services.transcription;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final settings = controller.settings;
        final locked = controller.busy || services.recorder.isRecording;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Pengaturan Transkrip', style: theme.textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(
                'Transkrip memakai Whisper dan berjalan sepenuhnya di perangkat. Audio tidak dikirim ke internet.',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 20),
              Text('Bahasa ucapan', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              InputDecorator(
                decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const Key('language-dropdown'),
                    isExpanded: true,
                    isDense: true,
                    value: settings.language,
                    onChanged: locked ? null : (value) => value == null ? null : controller.setLanguage(value),
                    items: [
                      for (final language in kTranscriptionLanguages)
                        DropdownMenuItem<String>(value: language.code, child: Text(language.label)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Text('Model', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              for (final model in TranscriptionModel.values)
                _ModelTile(controller: controller, model: model, locked: locked),
              if (controller.downloadError != null) ...[
                const SizedBox(height: 8),
                Text(controller.downloadError!, style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
              ],
              const SizedBox(height: 12),
              Text(
                'Model diunduh dari huggingface.co (ggerganov/whisper.cpp). Untuk Bahasa Indonesia, Small atau '
                'Large v3 Turbo jauh lebih akurat. Bila transkrip langsung tertinggal, pilih model yang lebih '
                'kecil atau transkrip setelah rekaman selesai dari menu rekaman.',
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ModelTile extends StatelessWidget {
  const _ModelTile({required this.controller, required this.model, required this.locked});

  final TranscriptionController controller;
  final TranscriptionModel model;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = controller.settings.model == model;
    final installed = controller.isInstalled(model);
    final downloading = controller.downloading == model;
    Widget trailing;
    if (downloading) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(
            dimension: 22,
            child: CircularProgressIndicator(strokeWidth: 2.5, value: controller.downloadProgress),
          ),
          IconButton(
            tooltip: 'Batalkan unduhan',
            onPressed: controller.cancelDownload,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      );
    } else if (installed) {
      trailing = IconButton(
        key: Key('delete-model-${model.id}'),
        tooltip: 'Hapus model',
        onPressed: locked ? null : () => unawaited(controller.deleteModel(model)),
        icon: const Icon(Icons.delete_outline_rounded),
      );
    } else {
      trailing = IconButton(
        key: Key('download-model-${model.id}'),
        tooltip: 'Unduh model',
        onPressed: controller.downloading != null ? null : () => unawaited(controller.downloadModel(model)),
        icon: const Icon(Icons.download_rounded),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: selected ? scheme.primary.withValues(alpha: 0.12) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? scheme.primary : scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('model-${model.id}'),
          onTap: locked ? null : () => unawaited(controller.selectModel(model)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Icon(
                  selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                  color: selected ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${model.label} · ±${formatBytes(model.approximateBytes)}${installed ? ' · terunduh' : ''}',
                        style: theme.textTheme.titleSmall,
                      ),
                      Text(
                        model.description,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> openTranscriptPage(BuildContext context, String audioPath) => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (context) => TranscriptPage(audioPath: audioPath)),
    );

class TranscriptPage extends StatefulWidget {
  const TranscriptPage({super.key, required this.audioPath});

  final String audioPath;

  @override
  State<TranscriptPage> createState() => _TranscriptPageState();
}

enum _TranscriptMenu { copyPlain, copyTimed, exportText, exportSrt, redo, delete }

class _TranscriptPageState extends State<TranscriptPage> {
  Transcript? _transcript;
  bool _loading = true;
  bool _showTimes = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final transcript = await TranscriptStore.load(widget.audioPath);
    if (!mounted) {
      return;
    }
    setState(() {
      _transcript = transcript;
      _loading = false;
    });
  }

  String get _baseName => p.basenameWithoutExtension(widget.audioPath);

  Future<void> _handle(_TranscriptMenu action, Rect? origin) async {
    final transcript = _transcript;
    switch (action) {
      case _TranscriptMenu.copyPlain:
        if (transcript != null) {
          await copyTranscriptText(context, transcript);
        }
      case _TranscriptMenu.copyTimed:
        if (transcript != null) {
          await copyTranscriptText(context, transcript, timed: true);
        }
      case _TranscriptMenu.exportText:
        if (transcript != null) {
          await exportTranscript(context, transcript, _baseName, TextExportKind.plain, origin: origin);
        }
      case _TranscriptMenu.exportSrt:
        if (transcript != null) {
          await exportTranscript(context, transcript, _baseName, TextExportKind.subtitle, origin: origin);
        }
      case _TranscriptMenu.redo:
        final result = await runFileTranscription(context, widget.audioPath);
        if (result != null && mounted) {
          await _load();
        }
      case _TranscriptMenu.delete:
        final services = AppScope.of(context);
        await TranscriptStore.delete(widget.audioPath);
        services.repository.notifyChanged();
        if (mounted) {
          Navigator.of(context).pop();
        }
    }
  }

  void _playFrom(Duration start) {
    final services = AppScope.of(context);
    if (services.recorder.isRecording) {
      showToast(context, 'Pemutaran tidak tersedia saat sedang merekam.');
      return;
    }
    final playback = services.playback;
    final error = playback.play(widget.audioPath);
    if (error != null) {
      showToast(context, error, error: true);
      return;
    }
    playback.seek(start);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final transcript = _transcript;
    final segments = transcript?.segments ?? const <TranscriptSegment>[];
    return Scaffold(
      appBar: AppBar(
        title: Text(_baseName, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            key: const Key('copy-transcript'),
            tooltip: 'Salin teks',
            onPressed: transcript == null || transcript.isEmpty ? null : () => copyTranscriptText(context, transcript),
            icon: const Icon(Icons.copy_rounded),
          ),
          Builder(
            builder: (context) => PopupMenuButton<_TranscriptMenu>(
              key: const Key('transcript-menu'),
              tooltip: 'Aksi transkrip',
              onSelected: (action) {
                final box = context.findRenderObject();
                final origin = box is RenderBox && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
                unawaited(_handle(action, origin));
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: _TranscriptMenu.copyPlain,
                  child: ListTile(leading: Icon(Icons.copy_rounded), title: Text('Salin teks')),
                ),
                const PopupMenuItem(
                  value: _TranscriptMenu.copyTimed,
                  child: ListTile(leading: Icon(Icons.schedule_rounded), title: Text('Salin dengan waktu')),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: _TranscriptMenu.exportText,
                  child: ListTile(leading: Icon(Icons.description_outlined), title: Text('Ekspor .txt')),
                ),
                const PopupMenuItem(
                  value: _TranscriptMenu.exportSrt,
                  child: ListTile(leading: Icon(Icons.closed_caption_outlined), title: Text('Ekspor subtitle .srt')),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: _TranscriptMenu.redo,
                  child: ListTile(leading: Icon(Icons.refresh_rounded), title: Text('Transkrip ulang')),
                ),
                PopupMenuItem(
                  value: _TranscriptMenu.delete,
                  child: ListTile(
                    leading: Icon(Icons.delete_outline_rounded, color: theme.colorScheme.error),
                    title: Text('Hapus transkrip', style: TextStyle(color: theme.colorScheme.error)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : segments.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      transcript == null ? 'Transkrip tidak ditemukan.' : 'Tidak ada ucapan yang terdeteksi.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${segments.length} segmen · ${transcriptionLanguageLabel(transcript!.language)}',
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                          const Text('Waktu'),
                          Switch(
                            key: const Key('toggle-times'),
                            value: _showTimes,
                            onChanged: (value) => setState(() => _showTimes = value),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: _showTimes
                          ? ListView.builder(
                              key: const Key('transcript-segments'),
                              padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                              itemCount: segments.length,
                              itemBuilder: (context, index) {
                                final segment = segments[index];
                                return ListTile(
                                  dense: true,
                                  leading: TextButton(
                                    onPressed: () => _playFrom(segment.start),
                                    child: Text(
                                      formatTranscriptTime(segment.start),
                                      style: theme.textTheme.labelLarge?.copyWith(fontFeatures: kTabularFigures),
                                    ),
                                  ),
                                  title: SelectableText(segment.text, style: theme.textTheme.bodyLarge),
                                );
                              },
                            )
                          : SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                              child: SelectableText(transcript.toPlainText(), style: theme.textTheme.bodyLarge),
                            ),
                    ),
                  ],
                ),
    );
  }
}

Future<Transcript?> runFileTranscription(BuildContext context, String path) async {
  final services = AppScope.of(context);
  final controller = services.transcription;
  if (!controller.available) {
    showToast(context, describeTranscriptionUnavailable(), error: true);
    return null;
  }
  if (!controller.modelInstalled) {
    final download = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unduh model transkrip?'),
        content: Text(
          'Transkrip membutuhkan model ${controller.settings.model.label} '
          '(±${formatBytes(controller.settings.model.approximateBytes)}). Model diunduh sekali, '
          'selanjutnya transkrip berjalan tanpa internet.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Batal')),
          FilledButton(
            key: const Key('confirm-download-model'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Unduh'),
          ),
        ],
      ),
    );
    if (download != true || !context.mounted) {
      return null;
    }
    final progress = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const _DownloadDialog(),
    );
    final ok = await controller.downloadModel();
    if (context.mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    await progress;
    if (!ok) {
      if (context.mounted && controller.downloadError != null) {
        showToast(context, controller.downloadError!, error: true);
      }
      return null;
    }
  }
  if (!context.mounted) {
    return null;
  }
  final item = await services.repository.load(path);
  if (item == null || !context.mounted) {
    return null;
  }
  final dialog = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _FileTranscriptionDialog(controller: controller),
  );
  Transcript? transcript;
  String? failure;
  try {
    transcript = await controller.transcribeFile(item);
  } on TranscriptionException catch (error) {
    failure = error.message;
  }
  if (context.mounted) {
    Navigator.of(context, rootNavigator: true).pop();
  }
  await dialog;
  if (failure != null && context.mounted) {
    showToast(context, failure, error: true);
  }
  if (transcript != null && context.mounted) {
    showToast(
      context,
      transcript.isEmpty ? 'Tidak ada ucapan yang terdeteksi.' : 'Transkrip selesai: ${transcript.segments.length} segmen.',
    );
  }
  return transcript;
}

String describeTranscriptionUnavailable() =>
    'Transkrip tidak didukung di perangkat ini. Di PC, transkrip membutuhkan CPU dengan AVX2.';

class _DownloadDialog extends StatelessWidget {
  const _DownloadDialog();

  @override
  Widget build(BuildContext context) {
    final controller = AppScope.of(context).transcription;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('Mengunduh model'),
        content: SizedBox(width: 360, child: ModelStatusLine(controller: controller)),
      ),
    );
  }
}

class _FileTranscriptionDialog extends StatelessWidget {
  const _FileTranscriptionDialog({required this.controller});

  final TranscriptionController controller;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final theme = Theme.of(context);
          final progress = controller.fileProgress;
          final loading = controller.modelState == ModelState.loading;
          final last = controller.segments.isEmpty ? null : controller.segments.last.text;
          return AlertDialog(
            key: const Key('transcribe-progress'),
            title: const Text('Membuat transkrip'),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    loading
                        ? 'Memuat model...'
                        : progress == null
                            ? 'Memproses audio...'
                            : 'Memproses audio ${(progress * 100).round()}%',
                  ),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: loading ? null : progress),
                  if (last != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      last,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: controller.phase == TranscriptionPhase.file ? controller.cancelFile : null,
                child: const Text('Batal'),
              ),
            ],
          );
        },
      ),
    );
  }
}
