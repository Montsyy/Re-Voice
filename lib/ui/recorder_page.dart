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
        final scheme = Theme.of(context).colorScheme;
        return Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
                children: [
                  InputStatusBanner(recorder: recorder),
                  WaveformCard(recorder: recorder, height: 120),
                  const SizedBox(height: 10),
                  MetersCard(recorder: recorder),
                  const SizedBox(height: 10),
                  InputMonitorCard(recorder: recorder),
                  const SizedBox(height: 10),
                  LiveTranscriptCard(transcription: transcription, recorder: recorder),
                  const SizedBox(height: 14),
                  EffectsPanel(recorder: recorder, scrollable: false),
                ],
              ),
            ),
            Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainer,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                border: Border(
                  top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
                ),
                boxShadow: [
                  BoxShadow(
                    color: scheme.shadow.withValues(alpha: 0.08),
                    blurRadius: 16,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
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

class WaveformCard extends StatefulWidget {
  const WaveformCard({super.key, required this.recorder, required this.height});

  final RecorderController recorder;
  final double height;

  @override
  State<WaveformCard> createState() => _WaveformCardState();
}

class _WaveformCardState extends State<WaveformCard> {
  bool _visible = true;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 8, _visible ? 12 : 8),
        child: ListenableBuilder(
          listenable: widget.recorder,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text('Waveform', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.recorder.backendName,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                  TextButton.icon(
                    key: const Key('waveform-toggle'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    ),
                    onPressed: () => setState(() => _visible = !_visible),
                    icon: Icon(
                      _visible ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      size: 16,
                    ),
                    label: Text(_visible ? 'Sembunyikan' : 'Tampilkan'),
                  ),
                ],
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeInOut,
                child: _visible
                    ? Padding(
                        padding: const EdgeInsets.only(top: 6, right: 8),
                        child: SizedBox(
                          height: widget.height,
                          child: WaveformView(
                            history: widget.recorder.waveform,
                            active: widget.recorder.isInputActive,
                            recording: widget.recorder.isRecording && !widget.recorder.isPaused,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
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
