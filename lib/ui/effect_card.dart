import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../ffi/audio_bindings.dart';
import '../state/effect_settings.dart';
import '../state/meter_state.dart';
import 'equalizer_editor.dart';
import 'theme.dart';

IconData effectIcon(EffectKind kind) => switch (kind) {
      EffectKind.highPass => Icons.filter_alt_outlined,
      EffectKind.gain => Icons.tune_rounded,
      EffectKind.noiseSuppression => Icons.noise_aware_rounded,
      EffectKind.gate => Icons.door_front_door_outlined,
      EffectKind.equalizer => Icons.equalizer_rounded,
      EffectKind.compressor => Icons.compress_rounded,
    };

class EffectCard extends StatelessWidget {
  const EffectCard({
    super.key,
    required this.kind,
    required this.settings,
    required this.meters,
    required this.onEnabledChanged,
    required this.onParamChanged,
    required this.onReset,
  });

  final EffectKind kind;
  final EffectSettings settings;
  final ValueListenable<MeterState> meters;
  final ValueChanged<bool> onEnabledChanged;
  final void Function(EngineParam param, double value) onParamChanged;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = settings.isEnabled(kind);
    final status = switch (kind) {
      EffectKind.highPass => _GainBadge(
          key: const Key('hpf-status'),
          text: enabled ? '${settings[EngineParam.hpfCutoffHz].round()} Hz' : 'Bypass',
        ),
      EffectKind.gain => _GainBadge(key: const Key('gain-status'), text: enabled ? 'Aktif' : 'Bypass'),
      EffectKind.noiseSuppression => _GainBadge(
          key: const Key('ns-status'),
          text: enabled ? 'Aktif ${settings[EngineParam.nsAmount].round()}%' : 'Bypass',
        ),
      EffectKind.gate => GateIndicator(meters: meters, enabled: enabled),
      EffectKind.equalizer => _GainBadge(
          key: const Key('eq-status'),
          text: enabled ? '${kEqBands.where((band) => settings[band.gain].abs() >= 0.05).length} band aktif' : 'Bypass',
        ),
      EffectKind.compressor => GainReductionMeter(meters: meters, enabled: enabled),
    };
    return Card(
      key: Key('effect-card-${kind.name}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(effectIcon(kind), color: enabled ? theme.colorScheme.primary : theme.colorScheme.outline),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(kind.title, style: theme.textTheme.titleMedium),
                      Text(
                        kind.description,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                Semantics(
                  label: '${kind.title} ${enabled ? 'aktif' : 'nonaktif'}',
                  toggled: enabled,
                  child: Switch(
                    key: Key('switch-${kind.name}'),
                    value: enabled,
                    onChanged: onEnabledChanged,
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 8, right: 8),
              child: Align(alignment: Alignment.centerRight, child: status),
            ),
            AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: enabled ? 1 : 0.38,
              child: kind == EffectKind.equalizer
                  ? EqualizerEditor(settings: settings, enabled: enabled, onParamChanged: onParamChanged)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final param in kind.params)
                          ParamSlider(
                            param: param,
                            value: settings[param],
                            enabled: enabled,
                            onChanged: (value) => onParamChanged(param, value),
                          ),
                      ],
                    ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: Key('reset-${kind.name}'),
                onPressed: enabled ? onReset : null,
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: const Text('Reset'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ParamSlider extends StatelessWidget {
  const ParamSlider({super.key, required this.param, required this.value, required this.enabled, required this.onChanged});

  final EngineParam param;
  final double value;
  final bool enabled;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final presentation = param.presentation;
    return Padding(
      padding: const EdgeInsets.only(right: 8, top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(presentation.label, style: theme.textTheme.bodyMedium),
              const Spacer(),
              Text(
                param.formatValue(value),
                key: Key('value-${param.name}'),
                style: theme.textTheme.labelLarge?.copyWith(fontFeatures: kTabularFigures),
              ),
            ],
          ),
          Slider(
            key: Key('slider-${param.name}'),
            value: param.toSliderPosition(value),
            onChanged: enabled ? (position) => onChanged(param.fromSliderPosition(position)) : null,
            semanticFormatterCallback: (position) => param.formatValue(param.fromSliderPosition(position)),
          ),
        ],
      ),
    );
  }
}

class _GainBadge extends StatelessWidget {
  const _GainBadge({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.labelLarge?.copyWith(
        fontFeatures: kTabularFigures,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class GateIndicator extends StatelessWidget {
  const GateIndicator({super.key, required this.meters, required this.enabled});

  final ValueListenable<MeterState> meters;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<MeterState>(
      valueListenable: meters,
      builder: (context, state, _) {
        final (String label, Color color, bool lit) = switch ((enabled, state.active, state.gateOpen)) {
          (false, _, _) => ('Bypass', theme.colorScheme.outline, false),
          (true, false, _) => ('Idle', theme.colorScheme.outline, false),
          (true, true, true) => ('Terbuka', RevoiceColors.gateOpen, true),
          (true, true, false) => ('Tertutup', RevoiceColors.gateClosed, true),
        };
        return Semantics(
          label: 'Status gate $label',
          child: Row(
            key: const Key('gate-status'),
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 80),
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  boxShadow: lit ? [BoxShadow(color: color.withValues(alpha: 0.7), blurRadius: 8)] : const [],
                ),
              ),
              const SizedBox(width: 8),
              Text(label, style: theme.textTheme.labelLarge),
            ],
          ),
        );
      },
    );
  }
}

class GainReductionMeter extends StatelessWidget {
  const GainReductionMeter({super.key, required this.meters, required this.enabled});

  static const double rangeDb = 24;

  final ValueListenable<MeterState> meters;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<MeterState>(
      valueListenable: meters,
      builder: (context, state, _) {
        final reduction = enabled && state.active ? state.gainReductionDb : 0.0;
        final text = !enabled
            ? 'Bypass'
            : reduction < 0.05
                ? '0.0 dB'
                : '-${reduction.toStringAsFixed(1)} dB';
        return Semantics(
          label: 'Gain reduction $text',
          child: Row(
            key: const Key('gr-meter'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('GR', style: theme.textTheme.labelMedium),
              const SizedBox(width: 8),
              SizedBox(
                width: 96,
                height: 10,
                child: CustomPaint(
                  painter: _ReductionPainter(
                    fraction: (reduction / rangeDb).clamp(0.0, 1.0),
                    track: theme.colorScheme.surfaceContainerHighest,
                    fill: Colors.orangeAccent,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 64,
                child: Text(
                  text,
                  textAlign: TextAlign.right,
                  style: theme.textTheme.labelLarge?.copyWith(fontFeatures: kTabularFigures),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ReductionPainter extends CustomPainter {
  _ReductionPainter({required this.fraction, required this.track, required this.fill});

  final double fraction;
  final Color track;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(size.height / 2));
    canvas.drawRRect(rect, Paint()..color = track);
    if (fraction <= 0) {
      return;
    }
    canvas.save();
    canvas.clipRRect(rect);
    canvas.drawRect(
      Rect.fromLTWH(size.width * (1 - fraction), 0, size.width * fraction, size.height),
      Paint()..color = fill,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ReductionPainter oldDelegate) =>
      oldDelegate.fraction != fraction || oldDelegate.track != track || oldDelegate.fill != fill;
}
