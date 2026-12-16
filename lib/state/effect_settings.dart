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
  equalizer(
    EngineParam.eqEnabled,
    [
      EngineParam.eqLowFreq,
      EngineParam.eqLowGain,
      EngineParam.eqLowQ,
      EngineParam.eqLowMidFreq,
      EngineParam.eqLowMidGain,
      EngineParam.eqLowMidQ,
      EngineParam.eqMidFreq,
      EngineParam.eqMidGain,
      EngineParam.eqMidQ,
      EngineParam.eqHighMidFreq,
      EngineParam.eqHighMidGain,
      EngineParam.eqHighMidQ,
      EngineParam.eqHighFreq,
      EngineParam.eqHighGain,
      EngineParam.eqHighQ,
    ],
    'Equalizer',
    'EQ parametrik 5 band: low shelf, tiga band peak, dan high shelf.',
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

enum ParamUnit { decibel, milliseconds, ratio, hertz, percent, factor }

enum EqBandShape { lowShelf, peak, highShelf }

class EqBand {
  const EqBand(this.index, this.label, this.shortLabel, this.shape);

  final int index;
  final String label;
  final String shortLabel;
  final EqBandShape shape;

  EngineParam get frequency => EngineParam.eqFrequency(index);
  EngineParam get gain => EngineParam.eqGain(index);
  EngineParam get q => EngineParam.eqQ(index);
}

const List<EqBand> kEqBands = [
  EqBand(0, 'Rendah (shelf)', 'Low', EqBandShape.lowShelf),
  EqBand(1, 'Rendah-tengah', 'Lo-Mid', EqBandShape.peak),
  EqBand(2, 'Tengah', 'Mid', EqBandShape.peak),
  EqBand(3, 'Tinggi-tengah', 'Hi-Mid', EqBandShape.peak),
  EqBand(4, 'Tinggi (shelf)', 'High', EqBandShape.highShelf),
];

double eqResponseDb(EffectSettings settings, double frequency, {double sampleRate = 48000}) {
  var total = 0.0;
  for (final band in kEqBands) {
    final gain = settings[band.gain];
    if (gain.abs() < 1e-6) {
      continue;
    }
    total += _biquadMagnitudeDb(band.shape, settings[band.frequency], gain, settings[band.q], frequency, sampleRate);
  }
  return total;
}

double _biquadMagnitudeDb(EqBandShape shape, double f0, double gainDb, double q, double f, double fs) {
  final a = math.pow(10, gainDb / 40).toDouble();
  final w0 = 2 * math.pi * math.min(f0, fs * 0.45) / fs;
  final cosW0 = math.cos(w0);
  final alpha = math.sin(w0) / (2 * q);
  double b0, b1, b2, a0, a1, a2;
  switch (shape) {
    case EqBandShape.peak:
      b0 = 1 + alpha * a;
      b1 = -2 * cosW0;
      b2 = 1 - alpha * a;
      a0 = 1 + alpha / a;
      a1 = -2 * cosW0;
      a2 = 1 - alpha / a;
    case EqBandShape.lowShelf:
      final k = 2 * math.sqrt(a) * alpha;
      b0 = a * ((a + 1) - (a - 1) * cosW0 + k);
      b1 = 2 * a * ((a - 1) - (a + 1) * cosW0);
      b2 = a * ((a + 1) - (a - 1) * cosW0 - k);
      a0 = (a + 1) + (a - 1) * cosW0 + k;
      a1 = -2 * ((a - 1) + (a + 1) * cosW0);
      a2 = (a + 1) + (a - 1) * cosW0 - k;
    case EqBandShape.highShelf:
      final k = 2 * math.sqrt(a) * alpha;
      b0 = a * ((a + 1) + (a - 1) * cosW0 + k);
      b1 = -2 * a * ((a - 1) + (a + 1) * cosW0);
      b2 = a * ((a + 1) + (a - 1) * cosW0 - k);
      a0 = (a + 1) - (a - 1) * cosW0 + k;
      a1 = 2 * ((a - 1) - (a + 1) * cosW0);
      a2 = (a + 1) - (a - 1) * cosW0 - k;
  }
  final w = 2 * math.pi * f / fs;
  final c1 = math.cos(w);
  final s1 = math.sin(w);
  final c2 = math.cos(2 * w);
  final s2 = math.sin(2 * w);
  final numRe = b0 + b1 * c1 + b2 * c2;
  final numIm = -(b1 * s1 + b2 * s2);
  final denRe = a0 + a1 * c1 + a2 * c2;
  final denIm = -(a1 * s1 + a2 * s2);
  final numMag = numRe * numRe + numIm * numIm;
  final denMag = denRe * denRe + denIm * denIm;
  if (numMag <= 0 || denMag <= 0) {
    return 0;
  }
  return 10 * math.log(numMag / denMag) / math.ln10;
}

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
        EngineParam.eqLowFreq ||
        EngineParam.eqLowMidFreq ||
        EngineParam.eqMidFreq ||
        EngineParam.eqHighMidFreq ||
        EngineParam.eqHighFreq =>
          const ParamPresentation(label: 'Frekuensi', unit: ParamUnit.hertz, scale: SliderScale.logarithmic),
        EngineParam.eqLowGain ||
        EngineParam.eqLowMidGain ||
        EngineParam.eqMidGain ||
        EngineParam.eqHighMidGain ||
        EngineParam.eqHighGain =>
          const ParamPresentation(label: 'Gain', unit: ParamUnit.decibel, signed: true),
        EngineParam.eqLowQ ||
        EngineParam.eqLowMidQ ||
        EngineParam.eqMidQ ||
        EngineParam.eqHighMidQ ||
        EngineParam.eqHighQ =>
          const ParamPresentation(label: 'Q', unit: ParamUnit.factor, scale: SliderScale.logarithmic),
        EngineParam.gainEnabled ||
        EngineParam.gateEnabled ||
        EngineParam.compEnabled ||
        EngineParam.hpfEnabled ||
        EngineParam.nsEnabled ||
        EngineParam.eqEnabled =>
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
      ParamUnit.hertz => v >= 1000 ? 10.0 : 1.0,
      ParamUnit.percent => 1.0,
      ParamUnit.factor => 0.01,
    };
    final snapped = (v / step).roundToDouble() * step;
    return clamp(double.parse(snapped.toStringAsFixed(step < 0.1 ? 2 : 1)));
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
        if (v >= 1000) {
          final khz = v / 1000;
          return '${khz >= 10 ? khz.toStringAsFixed(1) : khz.toStringAsFixed(2)} kHz';
        }
        return '${v.round()} Hz';
      case ParamUnit.percent:
        return '${v.round()}%';
      case ParamUnit.factor:
        return v.toStringAsFixed(2);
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

const Set<EffectKind> _allEffects = {
  EffectKind.highPass,
  EffectKind.gain,
  EffectKind.noiseSuppression,
  EffectKind.gate,
  EffectKind.equalizer,
  EffectKind.compressor,
};

const Set<EffectKind> _tonalEffects = {
  EffectKind.highPass,
  EffectKind.noiseSuppression,
  EffectKind.gate,
  EffectKind.equalizer,
  EffectKind.compressor,
};

Map<EngineParam, double> eqCurve({
  double? low,
  double lowFreq = 100,
  double? lowMid,
  double lowMidFreq = 250,
  double lowMidQ = 1,
  double? mid,
  double midFreq = 1000,
  double midQ = 1,
  double? highMid,
  double highMidFreq = 3500,
  double highMidQ = 1,
  double? high,
  double highFreq = 8000,
}) =>
    {
      EngineParam.eqEnabled: 1,
      EngineParam.eqLowFreq: lowFreq,
      EngineParam.eqLowGain: low ?? 0,
      EngineParam.eqLowMidFreq: lowMidFreq,
      EngineParam.eqLowMidGain: lowMid ?? 0,
      EngineParam.eqLowMidQ: lowMidQ,
      EngineParam.eqMidFreq: midFreq,
      EngineParam.eqMidGain: mid ?? 0,
      EngineParam.eqMidQ: midQ,
      EngineParam.eqHighMidFreq: highMidFreq,
      EngineParam.eqHighMidGain: highMid ?? 0,
      EngineParam.eqHighMidQ: highMidQ,
      EngineParam.eqHighFreq: highFreq,
      EngineParam.eqHighGain: high ?? 0,
    };

final List<EffectPreset> kEffectPresets = [
  const EffectPreset(
    id: 'neutral',
    name: 'Netral',
    description: 'Semua efek kembali ke pengaturan bawaan.',
    scope: _allEffects,
    values: {},
  ),
  EffectPreset(
    id: 'podcast',
    name: 'Podcast',
    description: 'Suara bicara hangat dan jelas: lumpur 300 Hz dikurangi, presence dinaikkan, kompresi sedang.',
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 90,
      EngineParam.gateEnabled: 1,
      EngineParam.gateThresholdDb: -55,
      EngineParam.gateAttackMs: 2,
      EngineParam.gateHoldMs: 150,
      EngineParam.gateReleaseMs: 250,
      ...eqCurve(low: 2, lowFreq: 120, lowMid: -3, lowMidFreq: 300, lowMidQ: 1.2, highMid: 3, highMidFreq: 4000, high: 2, highFreq: 10000),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -20,
      EngineParam.compRatio: 3,
      EngineParam.compAttackMs: 10,
      EngineParam.compReleaseMs: 150,
      EngineParam.compMakeupDb: 5,
    },
  ),
  EffectPreset(
    id: 'vocal',
    name: 'Vokal / Nyanyi',
    description: 'Tanpa gate agar ekor nada utuh, sedikit "air" di frekuensi tinggi, kompresi lembut.',
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 80,
      ...eqCurve(lowMid: -2, lowMidFreq: 250, highMid: 2, highMidFreq: 3000, highMidQ: 0.9, high: 3, highFreq: 12000),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -18,
      EngineParam.compRatio: 2.5,
      EngineParam.compAttackMs: 15,
      EngineParam.compReleaseMs: 200,
      EngineParam.compMakeupDb: 3,
    },
  ),
  EffectPreset(
    id: 'interview',
    name: 'Wawancara',
    description: 'Dua orang atau lebih di satu ruangan: peredam bising, bass dipangkas, kejelasan kata dinaikkan.',
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 120,
      EngineParam.nsEnabled: 1,
      EngineParam.nsAmount: 80,
      EngineParam.gateEnabled: 1,
      EngineParam.gateThresholdDb: -50,
      EngineParam.gateAttackMs: 2,
      EngineParam.gateHoldMs: 200,
      EngineParam.gateReleaseMs: 300,
      ...eqCurve(low: -3, lowFreq: 150, lowMid: -2, lowMidFreq: 400, lowMidQ: 1.4, highMid: 3, highMidFreq: 3000, highMidQ: 1.2),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -22,
      EngineParam.compRatio: 3.5,
      EngineParam.compAttackMs: 8,
      EngineParam.compReleaseMs: 150,
      EngineParam.compMakeupDb: 6,
    },
  ),
  EffectPreset(
    id: 'warm',
    name: 'Suara Hangat',
    description: 'Nuansa radio: bass dan badan suara ditebalkan, desis tinggi dilembutkan.',
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 70,
      ...eqCurve(low: 4, lowFreq: 150, lowMid: -1, lowMidFreq: 350, highMid: 1, highMidFreq: 3500, high: -2, highFreq: 9000),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -20,
      EngineParam.compRatio: 3,
      EngineParam.compAttackMs: 12,
      EngineParam.compReleaseMs: 180,
      EngineParam.compMakeupDb: 4,
    },
  ),
  EffectPreset(
    id: 'clear',
    name: 'Jernih / Presentasi',
    description: 'Menonjolkan kejelasan kata untuk kuliah, presentasi, dan catatan suara.',
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 100,
      ...eqCurve(low: -2, lowFreq: 200, highMid: 4, highMidFreq: 3500, high: 3, highFreq: 8000),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -22,
      EngineParam.compRatio: 2.5,
      EngineParam.compAttackMs: 10,
      EngineParam.compReleaseMs: 150,
      EngineParam.compMakeupDb: 4,
    },
  ),
  EffectPreset(
    id: 'meeting',
    name: 'Rapat / Kelas',
    description: 'Pembicara jauh dari mikrofon: peredam bising penuh dan kompresi kuat agar semua suara terdengar.',
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 100,
      EngineParam.nsEnabled: 1,
      EngineParam.nsAmount: 100,
      ...eqCurve(lowMid: -2, lowMidFreq: 300, highMid: 3, highMidFreq: 2500),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -30,
      EngineParam.compRatio: 4,
      EngineParam.compAttackMs: 5,
      EngineParam.compReleaseMs: 250,
      EngineParam.compMakeupDb: 10,
    },
  ),
  EffectPreset(
    id: 'noisy-room',
    name: 'Ruang Bising',
    description: 'Noise suppression, high-pass, dan gate untuk menekan kebisingan ruangan.',
    scope: _tonalEffects,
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
      ...eqCurve(lowMid: -2, lowMidFreq: 300, highMid: 2, highMidFreq: 3000),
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
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 50,
      ...eqCurve(low: 1, lowFreq: 80, high: 2, highFreq: 10000),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -18,
      EngineParam.compRatio: 2,
      EngineParam.compAttackMs: 25,
      EngineParam.compReleaseMs: 250,
      EngineParam.compMakeupDb: 2,
    },
  ),
  EffectPreset(
    id: 'telephone',
    name: 'Telepon / Radio Lama',
    description: 'Efek kreatif lo-fi: hanya pita 300 Hz sampai 3 kHz yang tersisa.',
    scope: _tonalEffects,
    values: {
      EngineParam.hpfEnabled: 1,
      EngineParam.hpfCutoffHz: 250,
      ...eqCurve(low: -12, lowFreq: 400, mid: 6, midFreq: 1200, midQ: 0.8, high: -15, highFreq: 3500),
      EngineParam.compEnabled: 1,
      EngineParam.compThresholdDb: -24,
      EngineParam.compRatio: 6,
      EngineParam.compAttackMs: 5,
      EngineParam.compReleaseMs: 100,
      EngineParam.compMakeupDb: 6,
    },
  ),
];
