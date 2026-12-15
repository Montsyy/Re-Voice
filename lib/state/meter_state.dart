import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../ffi/audio_bindings.dart';

const double kMeterFloorDb = -60;
const double kSilenceDb = -120;

double clampMeterDb(double db) => db.isNaN ? kSilenceDb : db.clamp(kSilenceDb, 6.0).toDouble();

double linearToDb(double value) => value <= 1e-6 ? kSilenceDb : 20 * math.log(value) / math.ln10;

class MeterState {
  const MeterState({
    required this.active,
    required this.inputPeakDb,
    required this.inputRmsDb,
    required this.inputHoldDb,
    required this.outputPeakDb,
    required this.outputRmsDb,
    required this.outputHoldDb,
    required this.gateOpen,
    required this.gateGainDb,
    required this.gainReductionDb,
    required this.clipped,
  });

  static const MeterState silent = MeterState(
    active: false,
    inputPeakDb: kSilenceDb,
    inputRmsDb: kSilenceDb,
    inputHoldDb: kSilenceDb,
    outputPeakDb: kSilenceDb,
    outputRmsDb: kSilenceDb,
    outputHoldDb: kSilenceDb,
    gateOpen: false,
    gateGainDb: 0,
    gainReductionDb: 0,
    clipped: false,
  );

  final bool active;
  final double inputPeakDb;
  final double inputRmsDb;
  final double inputHoldDb;
  final double outputPeakDb;
  final double outputRmsDb;
  final double outputHoldDb;
  final bool gateOpen;
  final double gateGainDb;
  final double gainReductionDb;
  final bool clipped;

  MeterState withoutClip() => MeterState(
        active: active,
        inputPeakDb: inputPeakDb,
        inputRmsDb: inputRmsDb,
        inputHoldDb: inputHoldDb,
        outputPeakDb: outputPeakDb,
        outputRmsDb: outputRmsDb,
        outputHoldDb: outputHoldDb,
        gateOpen: gateOpen,
        gateGainDb: gateGainDb,
        gainReductionDb: gainReductionDb,
        clipped: false,
      );
}

class PeakHold {
  PeakHold({this.holdTime = const Duration(milliseconds: 1500), this.fallDbPerSecond = 20});

  final Duration holdTime;
  final double fallDbPerSecond;
  double _value = kSilenceDb;
  Duration _heldAt = Duration.zero;
  Duration _lastUpdate = Duration.zero;

  double get value => _value;

  double update(double peakDb, Duration now) {
    final peak = clampMeterDb(peakDb);
    if (peak >= _value) {
      _value = peak;
      _heldAt = now;
    } else if (now - _heldAt > holdTime) {
      final dt = (now - _lastUpdate).inMicroseconds / Duration.microsecondsPerSecond;
      _value = math.max(peak, _value - fallDbPerSecond * dt.clamp(0.0, 1.0));
    }
    _lastUpdate = now;
    return _value;
  }

  void reset() {
    _value = kSilenceDb;
    _heldAt = Duration.zero;
    _lastUpdate = Duration.zero;
  }
}

class MeterTracker {
  final PeakHold _input = PeakHold();
  final PeakHold _output = PeakHold();

  MeterState update(EngineSnapshot snapshot, Duration now) => MeterState(
        active: snapshot.deviceRunning,
        inputPeakDb: clampMeterDb(snapshot.inputPeakDb),
        inputRmsDb: clampMeterDb(snapshot.inputRmsDb),
        inputHoldDb: _input.update(snapshot.inputPeakDb, now),
        outputPeakDb: clampMeterDb(snapshot.outputPeakDb),
        outputRmsDb: clampMeterDb(snapshot.outputRmsDb),
        outputHoldDb: _output.update(snapshot.outputPeakDb, now),
        gateOpen: snapshot.gateOpen,
        gateGainDb: clampMeterDb(snapshot.gateGainDb),
        gainReductionDb: snapshot.gainReductionDb.isNaN ? 0 : snapshot.gainReductionDb.clamp(0.0, 96.0).toDouble(),
        clipped: snapshot.clipped,
      );

  void reset() {
    _input.reset();
    _output.reset();
  }
}

class WaveformHistory extends ChangeNotifier {
  WaveformHistory({this.capacity = 600}) : _data = Float32List(capacity);

  final int capacity;
  final Float32List _data;
  int _start = 0;
  int _length = 0;

  int get length => _length;

  double operator [](int index) => _data[(_start + index) % capacity];

  void addAll(Float32List points, [int? count]) {
    final n = math.min(count ?? points.length, points.length);
    if (n <= 0) {
      return;
    }
    final skip = math.max(0, n - capacity);
    for (var i = skip; i < n; i++) {
      final value = points[i];
      final sample = value.isFinite ? value.abs().clamp(0.0, 1.0).toDouble() : 0.0;
      if (_length < capacity) {
        _data[(_start + _length) % capacity] = sample;
        _length++;
      } else {
        _data[_start] = sample;
        _start = (_start + 1) % capacity;
      }
    }
    notifyListeners();
  }

  void clear() {
    if (_length == 0) {
      return;
    }
    _start = 0;
    _length = 0;
    notifyListeners();
  }
}
