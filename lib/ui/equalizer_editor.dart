import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../ffi/audio_bindings.dart';
import '../state/effect_settings.dart';
import 'effect_card.dart';

class EqualizerEditor extends StatefulWidget {
  const EqualizerEditor({super.key, required this.settings, required this.enabled, required this.onParamChanged});

  final EffectSettings settings;
  final bool enabled;
  final void Function(EngineParam param, double value) onParamChanged;

  @override
  State<EqualizerEditor> createState() => _EqualizerEditorState();
}

class _EqualizerEditorState extends State<EqualizerEditor> {
  int _band = 2;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final band = kEqBands[_band];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 8, top: 4, bottom: 8),
          child: SizedBox(
            height: 120,
            child: Semantics(
              label: 'Kurva respons equalizer',
              child: CustomPaint(
                key: const Key('eq-curve'),
                painter: EqualizerCurvePainter(
                  settings: widget.settings,
                  selected: _band,
                  line: widget.enabled ? theme.colorScheme.primary : theme.colorScheme.outline,
                  grid: theme.colorScheme.outlineVariant,
                  label: theme.colorScheme.onSurfaceVariant,
                  fill: theme.colorScheme.primary.withValues(alpha: 0.12),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: SegmentedButton<int>(
            key: const Key('eq-band-selector'),
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              for (final item in kEqBands)
                ButtonSegment<int>(
                  value: item.index,
                  label: FittedBox(fit: BoxFit.scaleDown, child: Text(item.shortLabel)),
                  tooltip: item.label,
                ),
            ],
            selected: {_band},
            onSelectionChanged: (selection) => setState(() => _band = selection.first),
          ),
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(right: 8, top: 4),
          child: Text(
            band.label,
            style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
        for (final param in [band.frequency, band.gain, band.q])
          ParamSlider(
            param: param,
            value: widget.settings[param],
            enabled: widget.enabled,
            onChanged: (value) => widget.onParamChanged(param, value),
          ),
      ],
    );
  }
}

class EqualizerCurvePainter extends CustomPainter {
  EqualizerCurvePainter({
    required this.settings,
    required this.selected,
    required this.line,
    required this.grid,
    required this.label,
    required this.fill,
  });

  static const double minHz = 20;
  static const double maxHz = 20000;
  static const double rangeDb = 18;

  final EffectSettings settings;
  final int selected;
  final Color line;
  final Color grid;
  final Color label;
  final Color fill;

  double _x(double hz, double width) => width * math.log(hz / minHz) / math.log(maxHz / minHz);

  double _y(double db, double height) => height / 2 - (db.clamp(-rangeDb, rangeDb) / rangeDb) * (height / 2 - 4);

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (final hz in const [100.0, 1000.0, 10000.0]) {
      final x = _x(hz, size.width);
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (final db in const [-12.0, 0.0, 12.0]) {
      final y = _y(db, size.height);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint..strokeWidth = db == 0 ? 1.5 : 1);
    }
    final style = TextStyle(color: label, fontSize: 10);
    for (final (hz, text) in const [(100.0, '100'), (1000.0, '1k'), (10000.0, '10k')]) {
      final painter = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr)
        ..layout();
      painter.paint(canvas, Offset(_x(hz, size.width) + 2, size.height - painter.height));
    }
    final path = Path();
    final area = Path();
    final zero = _y(0, size.height);
    const steps = 160;
    for (var i = 0; i <= steps; i++) {
      final hz = minHz * math.pow(maxHz / minHz, i / steps);
      final x = size.width * i / steps;
      final y = _y(eqResponseDb(settings, hz.toDouble()), size.height);
      if (i == 0) {
        path.moveTo(x, y);
        area.moveTo(x, zero);
        area.lineTo(x, y);
      } else {
        path.lineTo(x, y);
        area.lineTo(x, y);
      }
    }
    area
      ..lineTo(size.width, zero)
      ..close();
    canvas.drawPath(area, Paint()..color = fill);
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (final band in kEqBands) {
      final hz = settings[band.frequency];
      final center = Offset(_x(hz, size.width), _y(settings[band.gain], size.height));
      final active = band.index == selected;
      canvas.drawCircle(center, active ? 6 : 4, Paint()..color = active ? line : line.withValues(alpha: 0.5));
    }
  }

  @override
  bool shouldRepaint(EqualizerCurvePainter oldDelegate) =>
      oldDelegate.settings != settings ||
      oldDelegate.selected != selected ||
      oldDelegate.line != line ||
      oldDelegate.grid != grid ||
      oldDelegate.label != label ||
      oldDelegate.fill != fill;
}
