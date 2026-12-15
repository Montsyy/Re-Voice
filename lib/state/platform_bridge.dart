import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum MicPermissionStatus { granted, denied, permanentlyDenied }

abstract interface class PlatformBridge {
  Future<MicPermissionStatus> micPermissionStatus();
  Future<MicPermissionStatus> requestMicPermission();
  Future<bool> openAppSettings();
  Future<void> startRecordingService({required String title, required String text});
  Future<void> stopRecordingService();
}

class DefaultPlatformBridge implements PlatformBridge {
  DefaultPlatformBridge({bool? isAndroid}) : _isAndroid = isAndroid ?? Platform.isAndroid;

  static const MethodChannel channel = MethodChannel('re_voice/platform');

  final bool _isAndroid;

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
