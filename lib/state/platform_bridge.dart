import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../ffi/audio_bindings.dart';

enum MicPermissionStatus { granted, denied, permanentlyDenied }

enum RemoteAction {
  record,
  pause,
  resume,
  stop;

  static RemoteAction? parse(Object? value) {
    for (final action in values) {
      if (action.name == value) {
        return action;
      }
    }
    return null;
  }
}

abstract interface class PlatformBridge {
  Future<MicPermissionStatus> micPermissionStatus();
  Future<MicPermissionStatus> requestMicPermission();
  Future<bool> requestNotificationPermission();
  Future<bool> openAppSettings();
  Future<void> startRecordingService({required String title, required String text});
  Future<void> updateRecordingService({required bool paused, required Duration elapsed});
  Future<void> stopRecordingService();
  Stream<RemoteAction> get remoteActions;
  Future<RemoteAction?> takePendingRemoteAction();
  bool get supportsInputSelection;
  Future<List<InputDevice>> listAudioInputs();
  Future<bool?> hasHeadphoneOutput();
  Future<bool> prepareAudioInput(InputDevice device);
  Future<void> releaseAudioInput();
  Stream<void> get audioDevicesChanged;
}

class DefaultPlatformBridge implements PlatformBridge {
  DefaultPlatformBridge({bool? isAndroid}) : _isAndroid = isAndroid ?? Platform.isAndroid {
    if (_isAndroid) {
      channel.setMethodCallHandler(_onMethodCall);
    }
  }

  static const MethodChannel channel = MethodChannel('revoice/platform');

  final bool _isAndroid;
  final StreamController<RemoteAction> _remoteActions = StreamController<RemoteAction>.broadcast();
  final StreamController<void> _devicesChanged = StreamController<void>.broadcast();

  @override
  Stream<RemoteAction> get remoteActions => _remoteActions.stream;

  @override
  Stream<void> get audioDevicesChanged => _devicesChanged.stream;

  @override
  bool get supportsInputSelection => _isAndroid;

  @override
  Future<List<InputDevice>> listAudioInputs() async {
    if (!_isAndroid) {
      return const [];
    }
    try {
      final raw = await channel.invokeListMethod<Object?>('listAudioInputs') ?? const [];
      return parseAudioInputs(raw);
    } on Object catch (error) {
      debugPrint('listAudioInputs gagal: $error');
      return const [];
    }
  }

  static List<InputDevice> parseAudioInputs(List<Object?> raw) {
    final devices = <InputDevice>[];
    for (final entry in raw) {
      if (entry is! Map) {
        continue;
      }
      final id = entry['id'];
      final name = entry['name'];
      if (id is! int || id <= 0 || name is! String || name.isEmpty) {
        continue;
      }
      final kind = InputKind.fromName(entry['kind'] as String?);
      devices.add(
        InputDevice(
          index: devices.length,
          name: name,
          isDefault: kind == InputKind.builtIn && !devices.any((d) => d.kind == InputKind.builtIn),
          platformId: id,
          kind: kind,
        ),
      );
    }
    return devices;
  }

  @override
  Future<bool?> hasHeadphoneOutput() async {
    if (!_isAndroid) {
      return null;
    }
    try {
      return await channel.invokeMethod<bool>('hasHeadphoneOutput');
    } on Object catch (error) {
      debugPrint('hasHeadphoneOutput gagal: $error');
      return null;
    }
  }

  @override
  Future<bool> prepareAudioInput(InputDevice device) async {
    final id = device.platformId;
    if (!_isAndroid || id == null) {
      return true;
    }
    try {
      return await channel.invokeMethod<bool>('prepareAudioInput', {'id': id}) ?? false;
    } on Object catch (error) {
      debugPrint('prepareAudioInput gagal: $error');
      return false;
    }
  }

  @override
  Future<void> releaseAudioInput() async {
    if (!_isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<bool>('releaseAudioInput');
    } on Object catch (error) {
      debugPrint('releaseAudioInput gagal: $error');
    }
  }

  Future<Object?> _onMethodCall(MethodCall call) async {
    if (call.method == 'audioDevicesChanged') {
      _devicesChanged.add(null);
      return null;
    }
    if (call.method == 'remoteAction') {
      final action = RemoteAction.parse(call.arguments);
      if (action != null) {
        _remoteActions.add(action);
      }
    }
    return null;
  }

  @override
  Future<RemoteAction?> takePendingRemoteAction() async {
    if (!_isAndroid) {
      return null;
    }
    try {
      return RemoteAction.parse(await channel.invokeMethod<String>('takePendingAction'));
    } on Object catch (error) {
      debugPrint('takePendingAction gagal: $error');
      return null;
    }
  }

  @override
  Future<bool> requestNotificationPermission() async {
    if (!_isAndroid) {
      return true;
    }
    try {
      return await channel.invokeMethod<bool>('requestNotificationPermission') ?? false;
    } on Object catch (error) {
      debugPrint('requestNotificationPermission gagal: $error');
      return false;
    }
  }

  @override
  Future<void> updateRecordingService({required bool paused, required Duration elapsed}) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<bool>(
        'updateRecordingService',
        {'paused': paused, 'elapsedMs': elapsed.inMilliseconds},
      );
    } on Object catch (error) {
      debugPrint('updateRecordingService gagal: $error');
    }
  }

  static MicPermissionStatus _parse(Object? value) => switch (value) {
        'granted' => MicPermissionStatus.granted,
        'permanentlyDenied' => MicPermissionStatus.permanentlyDenied,
        _ => MicPermissionStatus.denied,
      };

  @override
  Future<MicPermissionStatus> micPermissionStatus() async {
    if (!_isAndroid) {
      return MicPermissionStatus.granted;
    }
    try {
      return _parse(await channel.invokeMethod<String>('micPermissionStatus'));
    } on PlatformException catch (error) {
      debugPrint('micPermissionStatus gagal: $error');
      return MicPermissionStatus.denied;
    } on MissingPluginException {
      return MicPermissionStatus.granted;
    }
  }

  @override
  Future<MicPermissionStatus> requestMicPermission() async {
    if (!_isAndroid) {
      return MicPermissionStatus.granted;
    }
    try {
      return _parse(await channel.invokeMethod<String>('requestMicPermission'));
    } on PlatformException catch (error) {
      debugPrint('requestMicPermission gagal: $error');
      return MicPermissionStatus.denied;
    } on MissingPluginException {
      return MicPermissionStatus.granted;
    }
  }

  @override
  Future<bool> openAppSettings() async {
    if (!_isAndroid) {
      return false;
    }
    try {
      return await channel.invokeMethod<bool>('openAppSettings') ?? false;
    } on Object {
      return false;
    }
  }

  @override
  Future<void> startRecordingService({required String title, required String text}) async {
    if (!_isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<bool>('startRecordingService', {'title': title, 'text': text});
    } on Object catch (error) {
      debugPrint('startRecordingService gagal: $error');
    }
  }

  @override
  Future<void> stopRecordingService() async {
    if (!_isAndroid) {
      return;
    }
    try {
      await channel.invokeMethod<bool>('stopRecordingService');
    } on Object catch (error) {
      debugPrint('stopRecordingService gagal: $error');
    }
  }
}
