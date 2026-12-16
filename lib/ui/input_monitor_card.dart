import 'package:material_ui/material_ui.dart';

import '../ffi/audio_bindings.dart';
import '../state/recorder_controller.dart';
import '../state/recording_settings.dart';

IconData inputKindIcon(InputKind kind) => switch (kind) {
      InputKind.builtIn => Icons.smartphone_rounded,
      InputKind.wired => Icons.headset_mic_rounded,
      InputKind.usb => Icons.usb_rounded,
      InputKind.bluetooth => Icons.bluetooth_audio_rounded,
      InputKind.system || InputKind.other => Icons.mic_rounded,
    };

class InputDeviceSelector extends StatelessWidget {
  const InputDeviceSelector({super.key, required this.recorder});

  final RecorderController recorder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locked = recorder.isRecording || recorder.isBusy;
    final seen = <String>{};
    final devices = [
      for (final device in recorder.devices)
        if (seen.add(device.key)) device,
    ];
    final selected = recorder.selectedDevice?.key;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Row(
                          children: [
                            Icon(Icons.mic_rounded, size: 18),
                            SizedBox(width: 8),
                            Expanded(child: Text('Default sistem', overflow: TextOverflow.ellipsis)),
                          ],
                        ),
                      ),
                      for (final device in devices)
                        DropdownMenuItem<String?>(
                          value: device.key,
                          child: Row(
                            children: [
                              Icon(inputKindIcon(device.kind), size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  device.isDefault && !device.isPlatform ? '${device.name} (default)' : device.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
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
            'Perangkat yang dipilih tidak ditemukan. Memakai perangkat default sistem.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.tertiary),
          ),
        ] else if (recorder.usingFallbackInput && recorder.isInputActive) ...[
          const SizedBox(height: 6),
          Text(
            'Perangkat yang dipilih tidak dapat dibuka. Sementara memakai mikrofon default.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.tertiary),
          ),
        ],
        if (recorder.selectedDevice?.kind == InputKind.bluetooth) ...[
          const SizedBox(height: 6),
          Text(
            'Mikrofon Bluetooth memakai mode panggilan (kualitas 16 kHz) dan menambah latensi.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

Future<bool> confirmMonitorWithoutHeadphones(BuildContext context, {required bool? headphones}) async {
  if (headphones == true) {
    return true;
  }
  final detected = headphones == false;
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.hearing_disabled_rounded),
      title: Text(detected ? 'Headphone tidak terdeteksi' : 'Gunakan headphone'),
      content: Text(
        detected
            ? 'Output audio saat ini adalah speaker. Suara monitoring akan masuk lagi ke mikrofon dan menimbulkan '
                'feedback (dengung keras). Colokkan headphone terlebih dahulu.'
            : 'Monitoring memutar suara mikrofon secara langsung. Bila memakai speaker, suara akan masuk lagi ke '
                'mikrofon dan menimbulkan feedback. Pastikan headphone terpasang.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Batal')),
        FilledButton(
          key: const Key('monitor-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(detected ? 'Tetap nyalakan' : 'Nyalakan'),
        ),
      ],
    ),
  );
  return result ?? false;
}

class InputMonitorCard extends StatelessWidget {
  const InputMonitorCard({super.key, required this.recorder});

  final RecorderController recorder;

  Future<void> _toggle(BuildContext context, bool enabled) async {
    if (enabled && !await confirmMonitorWithoutHeadphones(context, headphones: recorder.headphonesConnected)) {
      return;
    }
    await recorder.setMonitorEnabled(enabled);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: ListenableBuilder(
          listenable: recorder,
          builder: (context, _) {
            final gain = recorder.recordingSettings.monitorGainDb;
            final enabled = recorder.monitorEnabled;
            final speakerRisk = recorder.headphonesConnected == false;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Input & Monitoring', style: theme.textTheme.titleSmall),
                const SizedBox(height: 10),
                InputDeviceSelector(recorder: recorder),
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const Key('monitor-switch'),
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(enabled ? Icons.headphones_rounded : Icons.headset_off_rounded),
                  title: const Text('Monitoring headphone'),
                  subtitle: ValueListenableBuilder<int>(
                    valueListenable: recorder.monitorLatencyMs,
                    builder: (context, latency, _) => Text(
                      enabled
                          ? recorder.isInputActive
                              ? latency > 0
                                  ? 'Dengar langsung hasil efek, latensi sekitar $latency ms.'
                                  : 'Dengar langsung hasil efek.'
                              : 'Aktif saat input mikrofon menyala.'
                          : 'Dengarkan hasil rantai efek secara langsung.',
                    ),
                  ),
                  value: enabled,
                  onChanged: (value) => _toggle(context, value),
                ),
                if (speakerRisk)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, size: 18, color: theme.colorScheme.error),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            enabled
                                ? 'Memakai speaker: risiko feedback. Monitoring akan dimatikan otomatis bila terdeteksi.'
                                : 'Headphone tidak terdeteksi. Monitoring lewat speaker menimbulkan feedback.',
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (enabled)
                  Row(
                    children: [
                      const Icon(Icons.volume_down_rounded, size: 20),
                      Expanded(
                        child: Slider(
                          key: const Key('monitor-volume'),
                          value: gain,
                          min: RecordingSettings.minMonitorGainDb,
                          max: RecordingSettings.maxMonitorGainDb,
                          divisions: 36,
                          label: '${gain >= 0.05 ? '+' : ''}${gain.toStringAsFixed(0)} dB',
                          onChanged: recorder.setMonitorGain,
                        ),
                      ),
                      SizedBox(
                        width: 56,
                        child: Text(
                          '${gain >= 0.05 ? '+' : ''}${gain.toStringAsFixed(0)} dB',
                          textAlign: TextAlign.end,
                          style: theme.textTheme.labelMedium,
                        ),
                      ),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
