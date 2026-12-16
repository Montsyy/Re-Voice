import 'dart:math' as math;

import '../ffi/audio_bindings.dart';

enum EffectKind {
  highPass(
    EngineParam.hpfEnabled,
    [EngineParam.hpfCutoffHz],
    'High-Pass Filter',
    'Membuang dengung, rumble, dan suara angin di frekuensi rendah.',
  ),
  gain(
    EngineParam.gainEnabled,
    [EngineParam.gainDb],
    'Gain',
    'Pre-amp digital sebelum efek lain.',
  ),
  noiseSuppression(
    EngineParam.nsEnabled,
    [EngineParam.nsAmount],
    'Noise Suppression',
    'Peredam bising berbasis RNNoise untuk kipas, AC, dan dengung konstan.',
  ),
  gate(
    EngineParam.gateEnabled,
    [EngineParam.gateThresholdDb, EngineParam.gateAttackMs, EngineParam.gateHoldMs, EngineParam.gateReleaseMs],
    'Noise Gate',
    'Meredam suara latar saat tidak ada suara utama.',
  ),
  compressor(
    EngineParam.compEnabled,
    [
      EngineParam.compThresholdDb,
      EngineParam.compRatio,
      EngineParam.compAttackMs,
      EngineParam.compReleaseMs,
      EngineParam.compMakeupDb,
    ],
    'Compressor',
    'Meratakan dinamika agar volume lebih konsisten.',
  );

  const EffectKind(this.enableParam, this.params, this.title, this.description);

  final EngineParam enableParam;
  final List<EngineParam> params;
  final String title;
  final String description;
}

enum SliderScale { linear, logarithmic }

enum ParamUnit { decibel, milliseconds, ratio, hertz, percent }

class ParamPresentation {
  const ParamPresentation({required this.label, required this.unit, this.scale = SliderScale.linear, this.signed = false});

  final String label;
  final ParamUnit unit;
  final SliderScale scale;
  final bool signed;
}

extension EngineParamPresentation on EngineParam {
  ParamPresentation get presentation => switch (this) {
        EngineParam.gainDb => const ParamPresentation(label: 'Gain', unit: ParamUnit.decibel, signed: true),
        EngineParam.gateThresholdDb => const ParamPresentation(label: 'Threshold', unit: ParamUnit.decibel),
        EngineParam.gateAttackMs =>
          const ParamPresentation(label: 'Attack', unit: ParamUnit.milliseconds, scale: SliderScale.logarithmic),
        EngineParam.gateHoldMs =>
          const ParamPresentation(label: 'Hold', unit: ParamUnit.milliseconds, scale: SliderScale.logarithmic),
        EngineParam.gateReleaseMs =>
          const ParamPresentation(label: 'Release', unit: ParamUnit.milliseconds, scale: SliderScale.logarithmic),
        EngineParam.compThresholdDb => const ParamPresentation(label: 'Threshold', unit: ParamUnit.decibel),
        EngineParam.compRatio =>
          const ParamPresentation(label: 'Ratio', unit: ParamUnit.ratio, scale: SliderScale.logarithmic),
        EngineParam.compAttackMs =>
          const ParamPresentation(label: 'Attack', unit: ParamUnit.milliseconds, scale: SliderScale.logarithmic),
        EngineParam.compReleaseMs =>
          const ParamPresentation(label: 'Release', unit: ParamUnit.milliseconds, scale: SliderScale.logarithmic),
        EngineParam.compMakeupDb => const ParamPresentation(label: 'Makeup', unit: ParamUnit.decibel, signed: true),
        EngineParam.hpfCutoffHz =>
          const ParamPresentation(label: 'Cutoff', unit: ParamUnit.hertz, scale: SliderScale.logarithmic),
        EngineParam.nsAmount => const ParamPresentation(label: 'Kekuatan', unit: ParamUnit.percent),
        EngineParam.gainEnabled ||
        EngineParam.gateEnabled ||
        EngineParam.compEnabled ||
        EngineParam.hpfEnabled ||
        EngineParam.nsEnabled =>
          const ParamPresentation(label: 'Aktif', unit: ParamUnit.ratio),
      };

  double toSliderPosition(double value) {
    final v = clamp(value);
    if (presentation.scale == SliderScale.logarithmic && min > 0) {
      return (math.log(v / min) / math.log(max / min)).clamp(0.0, 1.0);
    }
    return ((v - min) / (max - min)).clamp(0.0, 1.0);
  }

  double fromSliderPosition(double position) {
    final t = position.clamp(0.0, 1.0);
    final raw = presentation.scale == SliderScale.logarithmic && min > 0
        ? min * math.pow(max / min, t)
        : min + (max - min) * t;
    return quantize(raw.toDouble());
  }

  double quantize(double value) {
    final v = clamp(value);
    if (isSwitch) {
      return v;
    }
    final step = switch (presentation.unit) {
      ParamUnit.decibel => 0.1,
      ParamUnit.milliseconds => v < 10 ? 0.1 : 1.0,
      ParamUnit.ratio => 0.1,
      ParamUnit.hertz => 1.0,
      ParamUnit.percent => 1.0,
    };
    final snapped = (v / step).roundToDouble() * step;
    return clamp(double.parse(snapped.toStringAsFixed(1)));
  }

  String formatValue(double value) {
    final v = clamp(value);
    switch (presentation.unit) {
      case ParamUnit.decibel:
        final text = v.abs() < 0.05 ? '0.0' : v.toStringAsFixed(1);
        final prefix = presentation.signed && v >= 0.05 ? '+' : '';
        return '$prefix$text dB';
      case ParamUnit.milliseconds:
        return v < 10 ? '${v.toStringAsFixed(1)} ms' : '${v.round()} ms';
      case ParamUnit.ratio:
        return '${v.toStringAsFixed(1)}:1';
      case ParamUnit.hertz:
        return '${v.round()} Hz';
      case ParamUnit.percent:
        return '${v.round()}%';
    }
  }
}

class EffectSettings {
  EffectSettings._(Map<EngineParam, double> values) : _values = Map.unmodifiable(values);

  factory EffectSettings.defaults() =>
      EffectSettings._({for (final param in EngineParam.values) param: param.defaultValue});

  factory EffectSettings.fromValues(Map<EngineParam, double> values) => EffectSettings._({
        for (final param in EngineParam.values) param: param.clamp(values[param] ?? param.defaultValue),
      });

  static EffectSettings? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final raw = json['values'];
    if (raw is! Map) {
      return null;
    }
    final values = <EngineParam, double>{};
    for (final param in EngineParam.values) {
      final value = raw[param.name];
      if (value is num && value.isFinite) {
        values[param] = value.toDouble();
      }
    }
    return EffectSettings.fromValues(values);
  }

  final Map<EngineParam, double> _values;

  double operator [](EngineParam param) => _values[param] ?? param.defaultValue;

  Map<EngineParam, double> get values => _values;

  bool isEnabled(EffectKind kind) => this[kind.enableParam] >= 0.5;

  EffectSettings withValue(EngineParam param, double value) =>
      EffectSettings._({..._values, param: param.clamp(value)});

  EffectSettings withValues(Map<EngineParam, double> updates) => EffectSettings._({
        ..._values,
        for (final entry in updates.entries) entry.key: entry.key.clamp(entry.value),
      });

  EffectSettings withEnabled(EffectKind kind, bool enabled) => withValue(kind.enableParam, enabled ? 1 : 0);

  EffectSettings resetEffect(EffectKind kind) =>
      withValues({for (final param in kind.params) param: param.defaultValue});

  Map<String, Object> toJson() => {
        'version': 1,
        'values': {for (final param in EngineParam.values) param.name: this[param]},
      };

  @override
  bool operator ==(Object other) {
    if (other is! EffectSettings) {
      return false;
    }
    for (final param in EngineParam.values) {
      if (this[param] != other[param]) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(EngineParam.values.map((param) => this[param]));
}

class EffectPreset {
  const EffectPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.scope,
    required this.values,
  });

  final String id;
  final String name;
  final String description;
  final Set<EffectKind> scope;
  final Map<EngineParam, double> values;

  EffectSettings apply(EffectSettings base) {
    var result = base;
    for (final kind in scope) {
      result = result.resetEffect(kind).withValue(kind.enableParam, kind.enableParam.defaultValue);
    }
    return result.withValues(values);
  }
}

const List<EffectPreset> kEffectPresets = [
  EffectPreset(
    id: 'neutral',
    name: 'Netral',
    description: 'Semua efek kembali ke pengaturan bawaan.',
    scope: {EffectKind.highPass, EffectKind.gain, EffectKind.noiseSuppression, EffectKind.gate, EffectKind.compressor},
    values: {},
  ),
  EffectPreset(
    id: 'podcast',
    name: 'Vokal / Podcast',
    description: 'High-pass, gate lembut, dan kompresi sedang untuk suara bicara.',
    scope: {EffectKind.highPass, EffectKind.gate, EffectKind.compressor},
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 90,
      EngineParam.gateEnabled: 1,
      EngineParam.gateThresholdDb: -55,
      EngineParam.gateAttackMs: 2,
      EngineParam.gateHoldMs: 150,
      EngineParam.gateReleaseMs: 250,
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -20,
      EngineParam.compRatio: 3,
      EngineParam.compAttackMs: 10,
      EngineParam.compReleaseMs: 150,
      EngineParam.compMakeupDb: 5,
    },
  ),
  EffectPreset(
    id: 'noisy-room',
    name: 'Ruang Bising',
    description: 'Noise suppression, high-pass, dan gate untuk menekan kebisingan ruangan.',
    scope: {EffectKind.highPass, EffectKind.noiseSuppression, EffectKind.gate, EffectKind.compressor},
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 110,
      EngineParam.nsEnabled: 1,
      EngineParam.nsAmount: 100,
      EngineParam.gateEnabled: 1,
      EngineParam.gateThresholdDb: -42,
      EngineParam.gateAttackMs: 1,
      EngineParam.gateHoldMs: 200,
      EngineParam.gateReleaseMs: 300,
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -24,
      EngineParam.compRatio: 4,
      EngineParam.compAttackMs: 5,
      EngineParam.compReleaseMs: 120,
      EngineParam.compMakeupDb: 6,
    },
  ),
  EffectPreset(
    id: 'acoustic',
    name: 'Musik Akustik',
    description: 'Tanpa gate dan peredam bising, kompresi ringan agar transien tetap alami.',
    scope: {EffectKind.highPass, EffectKind.noiseSuppression, EffectKind.gate, EffectKind.compressor},
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 50,
      EngineParam.gateEnabled: 0,
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -18,
      EngineParam.compRatio: 2,
      EngineParam.compAttackMs: 25,
      EngineParam.compReleaseMs: 250,
      EngineParam.compMakeupDb: 2,
    },
  ),
];
