import 'package:material_ui/material_ui.dart';

import '../state/platform_bridge.dart';
import '../state/recorder_controller.dart';
import 'app_scope.dart';
import 'effects_panel.dart';
import 'input_monitor_card.dart';
import 'settings_sheet.dart';
import 'transcript_ui.dart';
import 'transport_controls.dart';
import 'vu_meter.dart';
import 'waveform_view.dart';

class RecorderPage extends StatelessWidget {
  const RecorderPage({super.key});

  static const double wideBreakpoint = 960;

  @override
  Widget build(BuildContext context) {
    final services = AppScope.of(context);
    final recorder = services.recorder;
    final transcription = services.transcription;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= wideBreakpoint) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    InputStatusBanner(recorder: recorder),
                    WaveformCard(recorder: recorder, height: 200),
                    const SizedBox(height: 12),
                    MetersCard(recorder: recorder),
                    const SizedBox(height: 12),
                    InputMonitorCard(recorder: recorder),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                        child: TransportControls(recorder: recorder),
                      ),
                    ),
                    const SizedBox(height: 12),
                    LiveTranscriptCard(transcription: transcription, recorder: recorder),
                  ],
                ),
              ),
              SizedBox(
                width: 440,
                child: EffectsPanel(recorder: recorder, padding: const EdgeInsets.fromLTRB(0, 16, 16, 16)),
              ),
            ],
          );
        }
        return Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  InputStatusBanner(recorder: recorder),
                  WaveformCard(recorder: recorder, height: 120),
                  const SizedBox(height: 12),
                  MetersCard(recorder: recorder),
                  const SizedBox(height: 12),
                  InputMonitorCard(recorder: recorder),
                  const SizedBox(height: 12),
                  LiveTranscriptCard(transcription: transcription, recorder: recorder),
                  const SizedBox(height: 16),
                  EffectsPanel(recorder: recorder, scrollable: false),
                ],
              ),
            ),
            Material(
              elevation: 3,
              color: Theme.of(context).colorScheme.surfaceContainer,
              child: SafeArea(
                top: false,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: TransportControls(recorder: recorder, compact: true),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class WaveformCard extends StatelessWidget {
  const WaveformCard({super.key, required this.recorder, required this.height});

  final RecorderController recorder;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: ListenableBuilder(
          listenable: recorder,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text('Waveform', style: theme.textTheme.titleSmall),
                  const Spacer(),
                  Flexible(
                    child: Text(
                      recorder.backendName,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: height,
                child: WaveformView(
                  history: recorder.waveform,
                  active: recorder.isInputActive,
                  recording: recorder.isRecording && !recorder.isPaused,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MetersCard extends StatelessWidget {
  const MetersCard({super.key, required this.recorder});

  final RecorderController recorder;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LevelMeters(meters: recorder.meters, onResetClip: recorder.resetClip),
      ),
    );
  }
}

class InputStatusBanner extends StatelessWidget {
  const InputStatusBanner({super.key, required this.recorder});

  final RecorderController recorder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        if (!recorder.isInitialized || recorder.isInputActive) {
          return const SizedBox.shrink();
        }
        if (recorder.permission == MicPermissionStatus.permanentlyDenied) {
          return _Banner(
            icon: Icons.mic_off_rounded,
            message: 'Izin mikrofon ditolak permanen. Aktifkan izin Mikrofon untuk Revoice melalui pengaturan aplikasi.',
            actions: [
              FilledButton(onPressed: recorder.openAppSettings, child: const Text('Buka Pengaturan')),
            ],
          );
        }
        if (recorder.permission != MicPermissionStatus.granted) {
          return _Banner(
            icon: Icons.mic_none_rounded,
            message: 'Revoice memerlukan izin mikrofon untuk memantau level dan merekam suara.',
            actions: [
              FilledButton(
                key: const Key('grant-permission'),
                onPressed: () => recorder.setInputEnabled(true),
                child: const Text('Izinkan Mikrofon'),
              ),
            ],
          );
        }
        final error = recorder.inputError;
        if (error != null) {
          return _Banner(
            icon: Icons.error_outline_rounded,
            error: true,
            message: error,
            actions: [
              TextButton(onPressed: () => showRecordingSettingsSheet(context), child: const Text('Pengaturan')),
              FilledButton(onPressed: () => recorder.setInputEnabled(true), child: const Text('Coba Lagi')),
            ],
          );
        }
        return _Banner(
          icon: Icons.mic_off_outlined,
          message: 'Input mikrofon sedang dimatikan. Meter dan waveform tidak aktif.',
          actions: [
            FilledButton.tonal(
              key: const Key('enable-input'),
              onPressed: () => recorder.setInputEnabled(true),
              child: const Text('Aktifkan Input'),
            ),
          ],
        );
      },
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.message, required this.actions, this.error = false});

  final IconData icon;
  final String message;
  final List<Widget> actions;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = error ? scheme.errorContainer : scheme.secondaryContainer;
    final foreground = error ? scheme.onErrorContainer : scheme.onSecondaryContainer;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: foreground),
                  const SizedBox(width: 12),
                  Expanded(child: Text(message, style: TextStyle(color: foreground))),
                ],
              ),
              const SizedBox(height: 4),
              Wrap(alignment: WrapAlignment.end, spacing: 8, children: actions),
            ],
          ),
        ),
      ),
    );
  }
}
