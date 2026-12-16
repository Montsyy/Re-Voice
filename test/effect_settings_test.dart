import 'package:flutter_test/flutter_test.dart';
import 'package:revoice/ffi/audio_bindings.dart';
import 'package:revoice/state/effect_settings.dart';

void main() {
  group('EngineParam', () {
    test('rentang parameter sesuai spesifikasi', () {
      expect((EngineParam.gainDb.min, EngineParam.gainDb.max, EngineParam.gainDb.defaultValue), (-20, 24, 0));
      expect((EngineParam.gateThresholdDb.min, EngineParam.gateThresholdDb.max), (-80, 0));
      expect((EngineParam.gateAttackMs.min, EngineParam.gateAttackMs.max), (1, 100));
      expect((EngineParam.gateHoldMs.min, EngineParam.gateHoldMs.max), (10, 500));
      expect((EngineParam.gateReleaseMs.min, EngineParam.gateReleaseMs.max), (10, 1000));
      expect((EngineParam.compThresholdDb.min, EngineParam.compThresholdDb.max), (-60, 0));
      expect((EngineParam.compRatio.min, EngineParam.compRatio.max), (1, 20));
      expect((EngineParam.compAttackMs.min, EngineParam.compAttackMs.max), (1, 100));
      expect((EngineParam.compReleaseMs.min, EngineParam.compReleaseMs.max), (10, 1000));
      expect((EngineParam.compMakeupDb.min, EngineParam.compMakeupDb.max), (0, 24));
    });

    test('id unik dan berurutan seperti ABI native', () {
      expect([for (final param in EngineParam.values) param.id], List.generate(EngineParam.values.length, (i) => i));
    });

    test('clamp membatasi nilai dan menormalkan switch', () {
      expect(EngineParam.gainDb.clamp(40), 24);
      expect(EngineParam.gainDb.clamp(-100), -20);
      expect(EngineParam.compRatio.clamp(0.2), 1);
      expect(EngineParam.gateEnabled.clamp(0.7), 1);
      expect(EngineParam.gateEnabled.clamp(0.2), 0);
      expect(EngineParam.gateHoldMs.clamp(double.nan), EngineParam.gateHoldMs.defaultValue);
    });

    test('pemetaan slider bolak-balik konsisten', () {
      for (final param in EngineParam.values.where((p) => !p.isSwitch)) {
        expect(param.fromSliderPosition(0), param.min, reason: param.name);
        expect(param.fromSliderPosition(1), param.max, reason: param.name);
        for (final t in [0.1, 0.25, 0.5, 0.75, 0.9]) {
          final value = param.fromSliderPosition(t);
          expect(value, inInclusiveRange(param.min, param.max));
          expect(param.fromSliderPosition(param.toSliderPosition(value)), closeTo(value, 1.0), reason: param.name);
        }
      }
    });

    test('slider logaritmik memberi resolusi lebih pada nilai kecil', () {
      expect(EngineParam.gateReleaseMs.fromSliderPosition(0.5), closeTo(100, 1));
      expect(EngineParam.compRatio.fromSliderPosition(0.5), closeTo(4.5, 0.1));
    });

    test('format nilai', () {
      expect(EngineParam.gainDb.formatValue(6), '+6.0 dB');
      expect(EngineParam.gainDb.formatValue(0), '0.0 dB');
      expect(EngineParam.gainDb.formatValue(-12.34), '-12.3 dB');
      expect(EngineParam.gateThresholdDb.formatValue(-50), '-50.0 dB');
      expect(EngineParam.gateAttackMs.formatValue(5), '5.0 ms');
      expect(EngineParam.gateReleaseMs.formatValue(150), '150 ms');
      expect(EngineParam.compRatio.formatValue(4), '4.0:1');
      expect(EngineParam.compMakeupDb.formatValue(3), '+3.0 dB');
    });
  });

  group('EffectKind', () {
    test('setiap parameter non-switch dimiliki tepat satu efek', () {
      final owned = [for (final kind in EffectKind.values) ...kind.params];
      expect(owned.toSet().length, owned.length);
      expect(owned.toSet(), EngineParam.values.where((p) => !p.isSwitch).toSet());
    });
  });

  group('Equalizer', () {
    test('band memetakan parameter berurutan', () {
      expect(kEqBands.length, kEqBandCount);
      for (final band in kEqBands) {
        expect(band.frequency.id, 18 + band.index * 3);
        expect(band.gain.id, 19 + band.index * 3);
        expect(band.q.id, 20 + band.index * 3);
      }
    });

    test('kurva respons datar saat gain nol dan tepat di frekuensi tengah', () {
      final flat = EffectSettings.defaults();
      for (final hz in [30.0, 300.0, 3000.0, 15000.0]) {
        expect(eqResponseDb(flat, hz), closeTo(0, 1e-9));
      }
      final peak = flat.withValue(EngineParam.eqMidGain, 9).withValue(EngineParam.eqMidQ, 2);
      expect(eqResponseDb(peak, 1000), closeTo(9, 0.01));
      expect(eqResponseDb(peak, 100), closeTo(0, 0.2));
      final shelf = flat.withValue(EngineParam.eqLowGain, -12);
      expect(eqResponseDb(shelf, 20), closeTo(-12, 0.3));
      expect(eqResponseDb(shelf, 100), closeTo(-6, 0.3));
    });

    test('format dan kuantisasi frekuensi serta Q', () {
      expect(EngineParam.eqMidFreq.formatValue(1000), '1.00 kHz');
      expect(EngineParam.eqHighFreq.formatValue(12000), '12.0 kHz');
      expect(EngineParam.eqLowFreq.formatValue(120), '120 Hz');
      expect(EngineParam.eqLowQ.formatValue(0.71), '0.71');
      expect(EngineParam.eqMidQ.quantize(1.234), 1.23);
      expect(EngineParam.eqHighFreq.quantize(12345), 12350);
      expect(EngineParam.eqLowGain.clamp(30), 15);
    });
  });

  group('EffectSettings', () {
    test('default sesuai spesifikasi', () {
      final settings = EffectSettings.defaults();
      expect(settings.isEnabled(EffectKind.gain), isTrue);
      expect(settings.isEnabled(EffectKind.gate), isFalse);
      expect(settings.isEnabled(EffectKind.compressor), isFalse);
      expect(settings[EngineParam.gainDb], 0);
    });

    test('withValue melakukan clamp', () {
      final settings = EffectSettings.defaults().withValue(EngineParam.gainDb, 50);
      expect(settings[EngineParam.gainDb], 24);
    });

    test('JSON bolak-balik', () {
      final settings = EffectSettings.defaults()
          .withEnabled(EffectKind.gate, true)
          .withValue(EngineParam.gateThresholdDb, -42.5)
          .withValue(EngineParam.compRatio, 6);
      final restored = EffectSettings.fromJson(settings.toJson());
      expect(restored, settings);
    });

    test('JSON rusak atau parsial ditangani', () {
      expect(EffectSettings.fromJson('bukan map'), isNull);
      expect(EffectSettings.fromJson({'values': 3}), isNull);
      final partial = EffectSettings.fromJson({
        'values': {'gainDb': 6, 'compRatio': 'x', 'gateHoldMs': 9999},
      })!;
      expect(partial[EngineParam.gainDb], 6);
      expect(partial[EngineParam.compRatio], EngineParam.compRatio.defaultValue);
      expect(partial[EngineParam.gateHoldMs], 500);
    });

    test('resetEffect hanya mengubah parameter efek tersebut', () {
      final settings = EffectSettings.defaults()
          .withValue(EngineParam.gainDb, 10)
          .withValue(EngineParam.gateThresholdDb, -30)
          .withEnabled(EffectKind.gate, true);
      final reset = settings.resetEffect(EffectKind.gate);
      expect(reset[EngineParam.gateThresholdDb], EngineParam.gateThresholdDb.defaultValue);
      expect(reset.isEnabled(EffectKind.gate), isTrue);
      expect(reset[EngineParam.gainDb], 10);
    });
  });

  group('EffectPreset', () {
    test('semua nilai preset berada dalam rentang', () {
      for (final preset in kEffectPresets) {
        for (final entry in preset.values.entries) {
          expect(entry.value, inInclusiveRange(entry.key.min, entry.key.max), reason: '${preset.id} ${entry.key}');
        }
      }
    });

    test('preset podcast tidak mengubah gain', () {
      final base = EffectSettings.defaults().withValue(EngineParam.gainDb, 9);
      final podcast = kEffectPresets.firstWhere((p) => p.id == 'podcast').apply(base);
      expect(podcast[EngineParam.gainDb], 9);
      expect(podcast.isEnabled(EffectKind.gate), isTrue);
      expect(podcast.isEnabled(EffectKind.compressor), isTrue);
    });

    test('preset baru tersedia dan memakai EQ', () {
      final ids = kEffectPresets.map((p) => p.id).toSet();
      expect(ids, containsAll(['podcast', 'vocal', 'interview', 'warm', 'clear', 'meeting', 'telephone']));
      expect(ids.length, kEffectPresets.length);
      for (final id in ['podcast', 'vocal', 'interview']) {
        final applied = kEffectPresets.firstWhere((p) => p.id == id).apply(EffectSettings.defaults());
        expect(applied.isEnabled(EffectKind.equalizer), isTrue, reason: id);
      }
      final podcast = kEffectPresets.firstWhere((p) => p.id == 'podcast').apply(EffectSettings.defaults());
      expect(eqResponseDb(podcast, 300), lessThan(-1.5));
      expect(eqResponseDb(podcast, 4000), greaterThan(2));
      final phone = kEffectPresets.firstWhere((p) => p.id == 'telephone').apply(EffectSettings.defaults());
      expect(eqResponseDb(phone, 1200), greaterThan(eqResponseDb(phone, 60) + 10));
      expect(eqResponseDb(phone, 10000), lessThan(-10));
    });

    test('preset menimpa EQ sebelumnya', () {
      final custom = EffectSettings.defaults()
          .withEnabled(EffectKind.equalizer, true)
          .withValue(EngineParam.eqMidGain, 12)
          .withValue(EngineParam.eqLowQ, 1.9);
      final vocal = kEffectPresets.firstWhere((p) => p.id == 'vocal').apply(custom);
      expect(vocal[EngineParam.eqMidGain], 0);
      expect(vocal[EngineParam.eqLowQ], EngineParam.eqLowQ.defaultValue);
    });

    test('preset netral mengembalikan semua default', () {
      final modified = EffectSettings.defaults()
          .withValue(EngineParam.gainDb, 9)
          .withEnabled(EffectKind.gain, false)
          .withEnabled(EffectKind.compressor, true);
      final neutral = kEffectPresets.firstWhere((p) => p.id == 'neutral').apply(modified);
      expect(neutral, EffectSettings.defaults());
    });
  });
}
