import 'package:material_ui/material_ui.dart';

import '../state/recorder_controller.dart';
import 'formatters.dart';
import 'theme.dart';

class TransportControls extends StatelessWidget {
  const TransportControls({super.key, required this.recorder, this.compact = false});

  final RecorderController recorder;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        final theme = Theme.of(context);
        final recording = recorder.isRecording;
        final paused = recorder.isPaused;
        final busy = recorder.isBusy || !recorder.isInitialized;
        final settings = recorder.recordingSettings;
        final active = recorder.isInputActive;
        final rate = active && recorder.activeSampleRate > 0 ? recorder.activeSampleRate : settings.sampleRate;
        final channels = active && recorder.activeChannels > 0 ? recorder.activeChannels : settings.channels;
        final timerStyle = (compact ? theme.textTheme.headlineMedium : theme.textTheme.displaySmall)?.copyWith(
          fontFeatures: kTabularFigures,
          fontWeight: FontWeight.w600,
          color: recording && !paused ? RevoiceColors.record : theme.colorScheme.onSurface,
        );
        final timer = ValueListenableBuilder<Duration>(
          valueListenable: recorder.elapsed,
          builder: (context, elapsed, _) => Text(
            formatElapsed(elapsed),
            key: const Key('elapsed-text'),
            style: timerStyle,
            semanticsLabel: 'Durasi rekaman ${formatDuration(elapsed)}',
          ),
        );
        final info = Text(
          '${recorder.recordingSettings.formatLabel} · ${formatSampleRate(rate)} · ${formatChannels(channels)}',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          textAlign: TextAlign.center,
        );
        final buttons = Row(
          mainAxisAlignment: compact ? MainAxisAlignment.spaceEvenly : MainAxisAlignment.center,
          children: [
            IconButton.filledTonal(
              key: const Key('pause-button'),
              iconSize: 28,
              style: compact ? IconButton.styleFrom(minimumSize: const Size(52, 52)) : null,
              tooltip: paused ? 'Lanjutkan' : 'Jeda',
              onPressed: recording && !busy ? recorder.togglePause : null,
              icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
            ),
            if (!compact) const SizedBox(width: 24),
            RecordButton(
              key: const Key('record-button'),
              recording: recording,
              paused: paused,
              size: compact ? 68 : 76,
              onPressed: !recording && !busy ? () => recorder.startRecording() : null,
            ),
            if (!compact) const SizedBox(width: 24),
            IconButton.filledTonal(
              key: const Key('stop-button'),
              iconSize: 28,
              style: compact ? IconButton.styleFrom(minimumSize: const Size(52, 52)) : null,
              tooltip: 'Stop dan simpan',
              onPressed: recording && !busy ? () => recorder.stopRecording() : null,
              icon: const Icon(Icons.stop_rounded),
            ),
          ],
        );
        final status = RecorderStatusChip(recorder: recorder);
        if (compact) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  status,
                  const SizedBox(width: 10),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: info,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              timer,
              const SizedBox(height: 10),
              buttons,
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            status,
            const SizedBox(height: 8),
            timer,
            const SizedBox(height: 4),
            info,
            const SizedBox(height: 20),
            buttons,
          ],
        );
      },
    );
  }
}

class RecorderStatusChip extends StatelessWidget {
  const RecorderStatusChip({super.key, required this.recorder});

  final RecorderController recorder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (String label, Color color) = switch (recorder) {
      RecorderController(isRecording: true, isPaused: true) => ('DIJEDA', RevoiceColors.meterYellow),
      RecorderController(isRecording: true) => ('MEREKAM', RevoiceColors.record),
      RecorderController(isInputActive: true) => ('MONITOR', RevoiceColors.meterGreen),
      RecorderController(isInitialized: false) => ('MEMUAT', theme.colorScheme.outline),
      _ => ('INPUT MATI', theme.colorScheme.outline),
    };
    return Container(
      key: const Key('status-chip'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.8)),
        ],
      ),
    );
  }
}

class RecordButton extends StatelessWidget {
  const RecordButton({super.key, required this.recording, required this.paused, required this.onPressed, this.size = 76});

  final bool recording;
  final bool paused;
  final VoidCallback? onPressed;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final fill = enabled || recording ? RevoiceColors.record : scheme.onSurface.withValues(alpha: 0.12);
    return Tooltip(
      message: recording ? 'Sedang merekam' : 'Mulai merekam',
      child: Semantics(
        button: true,
        enabled: enabled,
        label: recording ? 'Sedang merekam' : 'Mulai merekam',
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          width: size,
          height: size,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: recording && !paused ? RevoiceColors.record : scheme.outlineVariant,
              width: recording && !paused ? 4 : 2,
            ),
          ),
          child: Material(
            color: fill,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: recording ? size * 0.3 : size * 0.36,
                  height: recording ? size * 0.3 : size * 0.36,
                  decoration: BoxDecoration(
                    color: enabled || recording ? Colors.white : scheme.onSurface.withValues(alpha: 0.38),
                    borderRadius: BorderRadius.circular(recording ? 4 : size),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
