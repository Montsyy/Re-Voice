import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../state/meter_state.dart';
import 'formatters.dart';
import 'theme.dart';

const double _labelWidth = 40;
const double _readoutWidth = 76;
const double _meterFloorDb = -60;
const List<double> _scaleMarks = [-60, -48, -36, -24, -18, -12, -6, -3, 0];

double meterPosition(double db) => ((db - _meterFloorDb) / -_meterFloorDb).clamp(0.0, 1.0);

class LevelMeters extends StatelessWidget {
  const LevelMeters({super.key, required this.meters, required this.onResetClip});

  final ValueListenable<MeterState> meters;
  final VoidCallback onResetClip;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<MeterState>(
      valueListenable: meters,
      builder: (context, state, _) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text('Level (dBFS)', style: Theme.of(context).textTheme.titleSmall),
                const Spacer(),
                ClipIndicator(clipped: state.clipped, onReset: onResetClip),
              ],
            ),
            const SizedBox(height: 12),
            MeterBar(
              label: 'IN',
              peakDb: state.inputPeakDb,
              rmsDb: state.inputRmsDb,
              holdDb: state.inputHoldDb,
              active: state.active,
            ),
            const SizedBox(height: 8),
            MeterBar(
              label: 'OUT',
              peakDb: state.outputPeakDb,
              rmsDb: state.outputRmsDb,
              holdDb: state.outputHoldDb,
              active: state.active,
            ),
            const SizedBox(height: 4),
            const MeterScale(),
          ],
        );
      },
    );
  }
}

class MeterBar extends StatelessWidget {
  const MeterBar({
    super.key,
    required this.label,
    required this.peakDb,
    required this.rmsDb,
    required this.holdDb,
    required this.active,
  });

  final String label;
  final double peakDb;
  final double rmsDb;
  final double holdDb;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hot = active && peakDb >= -0.1;
    final readoutStyle = theme.textTheme.labelLarge?.copyWith(
      fontFeatures: kTabularFigures,
      color: hot ? ReVoiceColors.meterRed : theme.colorScheme.onSurface,
    );
    return Semantics(
      label: 'Meter $label',
      value: active ? '${formatDb(peakDb)} dBFS' : 'tidak aktif',
      child: Row(
        children: [
          SizedBox(width: _labelWidth, child: Text(label, style: theme.textTheme.labelMedium)),
          Expanded(
            child: SizedBox(
              height: 16,
              child: CustomPaint(
                painter: MeterBarPainter(
                  peakDb: active ? peakDb : kSilenceDb,
                  rmsDb: active ? rmsDb : kSilenceDb,
                  holdDb: active ? holdDb : kSilenceDb,
                  trackColor: theme.colorScheme.surfaceContainerHighest,
                  holdColor: theme.colorScheme.onSurface,
                ),
              ),
            ),
          ),
          SizedBox(
            width: _readoutWidth,
            child: Text(
              active ? formatDb(peakDb) : '-inf',
              textAlign: TextAlign.right,
              style: readoutStyle,
            ),
          ),
        ],
      ),
    );
  }
}

class MeterBarPainter extends CustomPainter {
  MeterBarPainter({
    required this.peakDb,
    required this.rmsDb,
    required this.holdDb,
    required this.trackColor,
    required this.holdColor,
  });

  final double peakDb;
  final double rmsDb;
  final double holdDb;
  final Color trackColor;
  final Color holdColor;

  static const List<(double, double, Color)> zones = [
    (-60, -18, ReVoiceColors.meterGreen),
    (-18, -6, ReVoiceColors.meterYellow),
    (-6, 0, ReVoiceColors.meterRed),
  ];

  void _paintLevel(Canvas canvas, Size size, double db, double alpha, double top, double height) {
    final limit = meterPosition(db) * size.width;
    if (limit <= 0) {
      return;
    }
    for (final (from, to, color) in zones) {
      final start = meterPosition(from) * size.width;
      final end = meterPosition(to) * size.width;
      if (start >= limit) {
        break;
      }
      canvas.drawRect(
        Rect.fromLTRB(start, top, end < limit ? end : limit, top + height),
        Paint()..color = color.withValues(alpha: alpha),
      );
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 4);
    final track = RRect.fromRectAndRadius(Offset.zero & size, radius);
    canvas.drawRRect(track, Paint()..color = trackColor);
    canvas.save();
    canvas.clipRRect(track);
    _paintLevel(canvas, size, peakDb, 0.45, 0, size.height);
    _paintLevel(canvas, size, rmsDb, 1.0, size.height * 0.2, size.height * 0.6);
    canvas.restore();
    if (holdDb > _meterFloorDb) {
      final x = meterPosition(holdDb) * size.width;
      canvas.drawRect(
        Rect.fromLTWH((x - 1.5).clamp(0.0, size.width - 2), 0, 2, size.height),
        Paint()..color = holdDb >= -0.1 ? ReVoiceColors.meterRed : holdColor,
      );
    }
  }

  @override
  bool shouldRepaint(MeterBarPainter oldDelegate) =>
      oldDelegate.peakDb != peakDb ||
      oldDelegate.rmsDb != rmsDb ||
      oldDelegate.holdDb != holdDb ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.holdColor != holdColor;
}

class MeterScale extends StatelessWidget {
  const MeterScale({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontFeatures: kTabularFigures,
    );
    return ExcludeSemantics(
      child: Row(
        children: [
          const SizedBox(width: _labelWidth),
          Expanded(
            child: SizedBox(
              height: 16,
              child: CustomPaint(painter: _ScalePainter(style: style ?? const TextStyle(fontSize: 10))),
            ),
          ),
          const SizedBox(width: _readoutWidth),
        ],
      ),
    );
  }
}

class _ScalePainter extends CustomPainter {
  _ScalePainter({required this.style});

  final TextStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    double lastRight = -double.infinity;
    for (final mark in _scaleMarks) {
      final x = meterPosition(mark) * size.width;
      final painter = TextPainter(
        text: TextSpan(text: mark == 0 ? '0' : mark.toStringAsFixed(0), style: style),
        textDirection: TextDirection.ltr,
      )..layout();
      final left = (x - painter.width / 2).clamp(0.0, size.width - painter.width);
      if (left > lastRight + 4) {
        painter.paint(canvas, Offset(left, 0));
        lastRight = left + painter.width;
      }
      painter.dispose();
    }
  }

  @override
  bool shouldRepaint(_ScalePainter oldDelegate) => oldDelegate.style != style;
}

class ClipIndicator extends StatelessWidget {
  const ClipIndicator({super.key, required this.clipped, required this.onReset});

  final bool clipped;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = clipped ? ReVoiceColors.meterRed : scheme.surfaceContainerHighest;
    return Tooltip(
      message: clipped ? 'Klipping terdeteksi. Ketuk untuk reset.' : 'Tidak ada klipping',
      child: Semantics(
        button: true,
        label: clipped ? 'Indikator klipping menyala, ketuk untuk reset' : 'Indikator klipping',
        child: InkWell(
          key: const Key('clip-indicator'),
          borderRadius: BorderRadius.circular(8),
          onTap: onReset,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(8),
              boxShadow: clipped
                  ? [BoxShadow(color: ReVoiceColors.meterRed.withValues(alpha: 0.6), blurRadius: 10)]
                  : const [],
            ),
            child: Text(
              'CLIP',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: clipped ? Colors.white : scheme.onSurfaceVariant,
                  ),
            ),
          ),
        ),
      ),
    );
  }
}
