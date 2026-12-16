import 'package:material_ui/material_ui.dart';

import '../ffi/audio_bindings.dart';
import '../state/recording_settings.dart';
import 'app_scope.dart';
import 'formatters.dart';
import 'theme.dart';

Future<void> showRecordingSettingsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (context) => const RecordingSettingsSheet(),
  );
}

class RecordingSettingsSheet extends StatelessWidget {
  const RecordingSettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final recorder = services.recorder;
    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        final theme = Theme.of(context);
        final settings = recorder.recordingSettings;
        final locked = recorder.isRecording || recorder.isBusy;
        final names = <String>{for (final device in recorder.devices) device.name}.toList();
        final defaults = {for (final device in recorder.devices) if (device.isDefault) device.name};
        final selected = settings.deviceName != null && names.contains(settings.deviceName) ? settings.deviceName : null;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Pengaturan Rekaman', style: theme.textTheme.titleLarge),
              if (locked) ...[
                const SizedBox(height: 8),
                Text(
                  'Pengaturan tidak dapat diubah saat sedang merekam.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ],
              const SizedBox(height: 20),
              Text('Perangkat input', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: InputDecorator(
                      decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String?>(
                          key: const Key('device-dropdown'),
                          isExpanded: true,
                          isDense: true,
                          value: selected,
                          onChanged: locked ? null : recorder.selectDevice,
                          items: [
                            const DropdownMenuItem<String?>(value: null, child: Text('Default sistem')),
                            for (final name in names)
                              DropdownMenuItem<String?>(
                                value: name,
                                child: Text(
                                  defaults.contains(name) ? '$name (default)' : name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Muat ulang daftar perangkat',
                    onPressed: locked ? null : recorder.refreshDevices,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
              if (recorder.selectedDeviceMissing) ...[
                const SizedBox(height: 6),
                Text(
                  'Perangkat "${settings.deviceName}" tidak ditemukan. Memakai perangkat default sistem.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.tertiary),
                ),
              ],
              const SizedBox(height: 20),
              Text('Sample rate', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                key: const Key('sample-rate-selector'),
                segments: [
                  for (final rate in RecordingSettings.supportedSampleRates)
                    ButtonSegment<int>(value: rate, label: Text(formatSampleRate(rate))),
                ],
                selected: {settings.sampleRate},
                onSelectionChanged: locked
                    ? null
                    : (selection) => recorder.updateRecordingSettings(settings.copyWith(sampleRate: selection.first)),
              ),
              const SizedBox(height: 20),
              Text('Kanal', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                key: const Key('channel-selector'),
                segments: [
                  for (final channels in RecordingSettings.supportedChannels)
                    ButtonSegment<int>(value: channels, label: Text(formatChannels(channels))),
                ],
                selected: {settings.channels},
                onSelectionChanged: locked
                    ? null
                    : (selection) => recorder.updateRecordingSettings(settings.copyWith(channels: selection.first)),
              ),
              const SizedBox(height: 20),
              Text('Format file rekaman', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              RecordingFormatSelector(
                settings: settings,
                enabled: !locked,
                onChanged: recorder.updateRecordingSettings,
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.graphic_eq_rounded),
                title: const Text('Backend audio'),
                subtitle: Text(recorder.backendName.isEmpty ? '-' : recorder.backendName),
              ),
              const StorageLocationTile(),
            ],
          ),
        );
      },
    );
  }
}

class RecordingFormatSelector extends StatelessWidget {
  const RecordingFormatSelector({super.key, required this.settings, required this.enabled, required this.onChanged});

  static const List<AudioFormat> order = [
    AudioFormat.opus,
    AudioFormat.flac,
    AudioFormat.wav16,
    AudioFormat.wav24,
    AudioFormat.wavFloat,
  ];

  final RecordingSettings settings;
  final bool enabled;
  final ValueChanged<RecordingSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      key: const Key('format-selector'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final format in order)
          _FormatTile(
            format: format,
            selected: settings.format == format,
            sizePerMinute: settings.copyWith(format: format).bytesPerMinute(),
            enabled: enabled,
            onTap: () => onChanged(settings.copyWith(format: format)),
          ),
        if (settings.format == AudioFormat.opus) ...[
          const SizedBox(height: 12),
          Text('Bitrate Opus', style: theme.textTheme.labelLarge),
          const SizedBox(height: 8),
          Wrap(
            key: const Key('opus-bitrate-selector'),
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final kbps in RecordingSettings.opusBitrates)
                ChoiceChip(
                  key: Key('opus-bitrate-$kbps'),
                  label: Text('$kbps kbps'),
                  selected: settings.opusBitrateKbps == kbps,
                  onSelected: enabled ? (_) => onChanged(settings.copyWith(opusBitrateKbps: kbps)) : null,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            opusBitrateHint(settings.opusBitrateKbps),
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

String opusBitrateHint(int kbps) {
  if (kbps <= 16) {
    return 'Paling hemat. Cukup untuk catatan suara dan rapat, kualitas mirip telepon jernih.';
  }
  if (kbps <= 32) {
    return 'Disarankan untuk suara: jernih dan sangat hemat ruang.';
  }
  if (kbps <= 64) {
    return 'Kualitas tinggi untuk podcast dan suara dengan musik latar.';
  }
  return 'Hampir transparan, cocok untuk musik.';
}

class _FormatTile extends StatelessWidget {
  const _FormatTile({
    required this.format,
    required this.selected,
    required this.sizePerMinute,
    required this.enabled,
    required this.onTap,
  });

  final AudioFormat format;
  final bool selected;
  final int sizePerMinute;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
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
          key: Key('format-${format.name}'),
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
                      Row(
                        children: [
                          Flexible(child: Text(format.label, style: theme.textTheme.titleSmall)),
                          if (format.spaceSaving) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: scheme.tertiary.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                format == AudioFormat.opus ? 'Paling hemat' : 'Hemat',
                                style: theme.textTheme.labelSmall?.copyWith(color: scheme.tertiary),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        format.recordingDescription,
                        style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  format == AudioFormat.flac ? '~${formatBytes(sizePerMinute)}/mnt' : '${formatBytes(sizePerMinute)}/mnt',
                  key: Key('format-size-${format.name}'),
                  style: theme.textTheme.labelMedium?.copyWith(fontFeatures: kTabularFigures),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class StorageLocationTile extends StatefulWidget {
  const StorageLocationTile({super.key});

  @override
  State<StorageLocationTile> createState() => _StorageLocationTileState();
}

class _StorageLocationTileState extends State<StorageLocationTile> {
  Future<String>? _path;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _path ??= AppScope.of(context).repository.directory().then((dir) => dir.path);
  }

  @override
  Widget build(BuildContext context) {
    final actions = AppScope.of(context).fileActions;
    return FutureBuilder<String>(
      future: _path,
      builder: (context, snapshot) {
        final path = snapshot.data;
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder_outlined),
          title: const Text('Lokasi penyimpanan'),
          subtitle: SelectableText(path ?? (snapshot.hasError ? 'Tidak tersedia' : 'Memuat...')),
          trailing: path != null && actions.canOpenFolder
              ? IconButton(
                  tooltip: 'Buka folder',
                  onPressed: () => actions.openFolder(path),
                  icon: const Icon(Icons.open_in_new_rounded),
                )
              : null,
        );
      },
    );
  }
}
