import 'package:material_ui/material_ui.dart';

import '../state/audio_export.dart';
import '../state/recordings_repository.dart';
import 'formatters.dart';

class ExportOptionsDialog extends StatefulWidget {
  const ExportOptionsDialog({
    super.key,
    required this.title,
    required this.confirmLabel,
    required this.item,
    required this.initial,
    required this.canConvert,
  });

  final String title;
  final String confirmLabel;
  final RecordingInfo item;
  final ExportOptions initial;
  final bool canConvert;

  @override
  State<ExportOptionsDialog> createState() => _ExportOptionsDialogState();
}

class _ExportOptionsDialogState extends State<ExportOptionsDialog> {
  late ExportOptions _options = widget.initial;

  bool _available(ExportFormat format) {
    if (widget.canConvert) {
      return true;
    }
    final wav = widget.item.wav;
    return wav != null && ExportFormat.matchingWav(wav) == format;
  }

  String _subtitle(ExportFormat format) {
    final wav = widget.item.wav;
    final original = wav != null && ExportFormat.matchingWav(wav) == format;
    final estimate = _options.copyWith(format: format).estimateBytes(widget.item);
    final size = estimate == null ? '' : ' · ${format == ExportFormat.flac || format == ExportFormat.opus ? '±' : ''}${formatBytes(estimate)}';
    return '${format.description}${original ? ' Format asli rekaman.' : ''}$size';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectable = ExportFormat.values.where(_available).toList();
    final format = selectable.contains(_options.format) ? _options.format : selectable.first;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: RadioGroup<ExportFormat>(
            groupValue: format,
            onChanged: (value) {
              if (value != null) {
                setState(() => _options = _options.copyWith(format: value));
              }
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final value in ExportFormat.values)
                  RadioListTile<ExportFormat>(
                    key: Key('export-format-${value.name}'),
                    value: value,
                    enabled: _available(value),
                    contentPadding: EdgeInsets.zero,
                    title: Text(value.label),
                    subtitle: Text(_subtitle(value), style: theme.textTheme.bodySmall),
                  ),
                if (format == ExportFormat.opus) ...[
                  const SizedBox(height: 8),
                  Text('Bitrate Opus', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 8),
                  SegmentedButton<int>(
                    key: const Key('opus-bitrate'),
                    segments: [
                      for (final kbps in ExportOptions.opusBitrates)
                        ButtonSegment<int>(value: kbps, label: Text('$kbps')),
                    ],
                    selected: {_options.opusBitrateKbps},
                    onSelectionChanged: (selection) =>
                        setState(() => _options = _options.copyWith(opusBitrateKbps: selection.first)),
                  ),
                  const SizedBox(height: 4),
                  Text('kbps. 64 cukup untuk suara, 128 ke atas untuk musik.', style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Batal')),
        FilledButton(
          key: const Key('confirm-export'),
          onPressed: () => Navigator.of(context).pop(_options.copyWith(format: format)),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

Future<T> runWithProgress<T>(BuildContext context, String message, Future<T> Function() task) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  var open = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        key: const Key('export-progress'),
        content: Row(
          children: [
            const SizedBox.square(dimension: 28, child: CircularProgressIndicator(strokeWidth: 3)),
            const SizedBox(width: 20),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    ),
  ).whenComplete(() => open = false);
  try {
    return await task();
  } finally {
    if (open && navigator.mounted) {
      navigator.pop();
    }
  }
}
