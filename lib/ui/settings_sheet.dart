import 'package:material_ui/material_ui.dart';

import '../ffi/audio_bindings.dart';
import '../state/recording_settings.dart';
import 'app_scope.dart';
import 'formatters.dart';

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
              SegmentedButton<SampleFormat>(
                key: const Key('format-selector'),
                segments: [
                  for (final format in SampleFormat.values)
                    ButtonSegment<SampleFormat>(value: format, label: Text(format.shortLabel)),
                ],
                selected: {settings.sampleFormat},
                onSelectionChanged: locked
                    ? null
                    : (selection) =>
                        recorder.updateRecordingSettings(settings.copyWith(sampleFormat: selection.first)),
              ),
              const SizedBox(height: 6),
              Text(
                '${settings.sampleFormat.label}. ${settings.sampleFormat.description}',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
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
