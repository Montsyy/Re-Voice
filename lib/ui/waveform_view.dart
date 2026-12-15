import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../state/meter_state.dart';
import 'theme.dart';

class WaveformView extends StatelessWidget {
  const WaveformView({super.key, required this.history, required this.active, required this.recording});

  final WaveformHistory history;
  final bool active;
  final bool recording;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = recording ? RevoiceColors.record : scheme.primary;
    return Semantics(
      label: 'Waveform input',
      child: RepaintBoundary(
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              painter: WaveformPainter(
                history: history,
                color: active ? color : scheme.outline,
                guideColor: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            if (!active)
              Center(
                child: Text(
                  'Input tidak aktif',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class WaveformPainter extends CustomPainter {
  WaveformPainter({required this.history, required this.color, required this.guideColor}) : super(repaint: history);

  static const double floorDb = -60;

  final WaveformHistory history;
  final Color color;
  final Color guideColor;

  static double normalize(double amplitude) {
    if (amplitude <= 0) {
      return 0;
    }
    final db = 20 * math.log(amplitude) / math.ln10;
    return ((db - floorDb) / -floorDb).clamp(0.0, 1.0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final centerLine = Paint()
      ..color = guideColor
      ..strokeWidth = 1;
    final levelLine = Paint()
      ..color = guideColor.withValues(alpha: 0.25)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, mid), Offset(size.width, mid), centerLine);
    for (final level in const [-6.0, -24.0]) {
      final offset = mid * ((level - floorDb) / -floorDb);
      canvas.drawLine(Offset(0, mid - offset), Offset(size.width, mid - offset), levelLine);
      canvas.drawLine(Offset(0, mid + offset), Offset(size.width, mid + offset), levelLine);
    }
    final count = history.length;
    if (count == 0 || size.width <= 0) {
      return;
    }
    final step = size.width / history.capacity;
    final stroke = math.max(1.0, step * 0.75);
    final path = Path();
    for (var i = 0; i < count; i++) {
      final x = size.width - (count - i) * step + step / 2;
      final h = math.max(0.5, normalize(history[i]) * (mid - 1));
      path
        ..moveTo(x, mid - h)
        ..lineTo(x, mid + h);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = stroke
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.butt,
    );
  }

  @override
  bool shouldRepaint(WaveformPainter oldDelegate) =>
      oldDelegate.history != history || oldDelegate.color != color || oldDelegate.guideColor != guideColor;
}
