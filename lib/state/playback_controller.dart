import 'package:flutter/foundation.dart';

import '../ffi/audio_bindings.dart';
import 'engine_messages.dart';

class PlaybackController extends ChangeNotifier {
  PlaybackController({required this._engine});

  final AudioEngineApi _engine;
  String? _path;
  PlayerStatus _status = PlayerStatus.closed;
  bool _disposed = false;

  String? get currentPath => _path;
  PlayerStatus get status => _status;
  bool get isOpen => _path != null;
  bool get isPlaying => _status.state == PlayerState.playing;

  bool isCurrent(String path) => _path == path;

  String? play(String path) {
    if (_disposed) {
      return null;
    }
    if (_path != path) {
      close();
      final opened = _engine.playerOpen(path);
      if (opened != EngineResult.ok) {
        _refresh(force: true);
        return describeEngineError(opened);
      }
      _path = path;
    } else if (_status.state == PlayerState.finished) {
      _engine.playerSeek(0);
    }
    final result = _engine.playerPlay();
    _refresh(force: true);
    return result == EngineResult.ok ? null : describeEngineError(result);
  }

  String? togglePlayPause() {
    final path = _path;
    if (path == null) {
      return null;
    }
    if (isPlaying) {
      final result = _engine.playerPause();
      _refresh(force: true);
      return result == EngineResult.ok ? null : describeEngineError(result);
    }
    return play(path);
  }

  void seek(Duration position) {
    if (_path == null || _status.sampleRate <= 0) {
      return;
    }
    final frame = position.inMicroseconds * _status.sampleRate ~/ Duration.microsecondsPerSecond;
    _engine.playerSeek(frame.clamp(0, _status.lengthFrames));
    _refresh(force: true);
  }

  void close() {
    if (_path == null) {
      return;
    }
    _engine.playerClose();
    _path = null;
    _status = PlayerStatus.closed;
    if (!_disposed) {
      notifyListeners();
    }
  }

  void release(String path) {
    if (_path == path) {
      close();
    }
  }

  void poll() {
    if (_path == null || _disposed) {
      return;
    }
    _refresh();
  }

  void _refresh({bool force = false}) {
    final next = _engine.playerStatus();
    final changed = force ||
        next.state != _status.state ||
        next.positionFrames != _status.positionFrames ||
        next.lengthFrames != _status.lengthFrames;
    _status = next;
    if (changed && !_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_path != null) {
      _engine.playerClose();
      _path = null;
    }
    super.dispose();
  }
}
