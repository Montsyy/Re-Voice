import 'package:material_ui/material_ui.dart';

import '../state/effect_settings.dart';
import '../state/recorder_controller.dart';
import 'effect_card.dart';

class EffectsPanel extends StatelessWidget {
  const EffectsPanel({super.key, required this.recorder, this.scrollable = true, this.padding = EdgeInsets.zero});

  final RecorderController recorder;
  final bool scrollable;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        final settings = recorder.effects;
        final children = <Widget>[
          _PanelHeader(recorder: recorder, settings: settings),
          for (final kind in EffectKind.values)
            EffectCard(
              kind: kind,
              settings: settings,
              meters: recorder.meters,
              onEnabledChanged: (enabled) => recorder.setEffectEnabled(kind, enabled),
              onParamChanged: recorder.setParam,
              onReset: () => recorder.resetEffect(kind),
            ),
        ];
        final spaced = <Widget>[
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            children[i],
          ],
        ];
        if (scrollable) {
          return ListView(key: const Key('effects-panel'), padding: padding, children: spaced);
        }
        return Padding(
          key: const Key('effects-panel'),
          padding: padding,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: spaced),
        );
      },
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.recorder, required this.settings});

  final RecorderController recorder;
  final EffectSettings settings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('Rantai Efek', style: theme.textTheme.titleLarge)),
            PopupMenuButton<EffectPreset>(
              key: const Key('preset-menu'),
              tooltip: 'Pilih preset',
              onSelected: recorder.applyPreset,
              itemBuilder: (context) => [
                for (final preset in kEffectPresets)
                  PopupMenuItem<EffectPreset>(
                    value: preset,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(preset.name),
                      subtitle: Text(preset.description),
                    ),
                  ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_awesome_outlined, size: 18, color: theme.colorScheme.primary),
                    const SizedBox(width: 6),
                    Text('Preset', style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary)),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SignalChain(settings: settings),
      ],
    );
  }
}

class SignalChain extends StatelessWidget {
  const SignalChain({super.key, required this.settings});

  final EffectSettings settings;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget node(String label, {bool? enabled}) {
      final on = enabled ?? true;
      final color = enabled == null
          ? theme.colorScheme.secondary
          : on
              ? theme.colorScheme.primary
              : theme.colorScheme.outline;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color),
          color: on ? color.withValues(alpha: 0.12) : null,
        ),
        child: Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: on ? theme.colorScheme.onSurface : theme.colorScheme.outline,
            decoration: on ? null : TextDecoration.lineThrough,
          ),
        ),
      );
    }

    Widget arrow() => Icon(Icons.arrow_forward_rounded, size: 14, color: theme.colorScheme.outline);

    String state(EffectKind kind) => settings.isEnabled(kind) ? 'aktif' : 'bypass';
    const shortNames = {
      EffectKind.highPass: 'HPF',
      EffectKind.gain: 'Gain',
      EffectKind.noiseSuppression: 'NS',
      EffectKind.gate: 'Gate',
      EffectKind.equalizer: 'EQ',
      EffectKind.compressor: 'Comp',
    };

    return Semantics(
      label: 'Rantai sinyal: Mic, '
          '${EffectKind.values.map((kind) => '${kind.title} ${state(kind)}').join(', ')}, File',
      child: ExcludeSemantics(
        child: Wrap(
          spacing: 4,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            node('Mic'),
            for (final kind in EffectKind.values) ...[
              arrow(),
              node(shortNames[kind]!, enabled: settings.isEnabled(kind)),
            ],
            arrow(),
            node('File + Visual'),
          ],
        ),
      ),
    );
  }
}
