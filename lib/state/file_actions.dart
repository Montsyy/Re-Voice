import 'dart:io';
import 'dart:ui' show Rect;

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

abstract interface class FileActions {
  bool get canShare;
  bool get canExport;
  bool get canOpenFolder;
  Future<void> share(String path, {Rect? origin});
  Future<String?> export(String path);
  Future<bool> openFolder(String directory);
}

class PlatformFileActions implements FileActions {
  const PlatformFileActions();

  static const XTypeGroup _wavGroup = XTypeGroup(
    label: 'Audio WAV',
    extensions: ['wav'],
    mimeTypes: ['audio/wav', 'audio/x-wav'],
    uniformTypeIdentifiers: ['com.microsoft.waveform-audio'],
  );

  @override
  bool get canShare => Platform.isAndroid || Platform.isWindows;

  @override
  bool get canExport => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  bool get canOpenFolder => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  Future<void> share(String path, {Rect? origin}) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path, mimeType: 'audio/wav')],
        title: p.basename(path),
        sharePositionOrigin: origin,
      ),
    );
  }

  @override
  Future<String?> export(String path) async {
    final location = await getSaveLocation(
      acceptedTypeGroups: const [_wavGroup],
      suggestedName: p.basename(path),
      confirmButtonText: 'Ekspor',
      canCreateDirectories: true,
    );
    if (location == null) {
      return null;
    }
    var target = location.path;
    if (p.extension(target).toLowerCase() != '.wav') {
      target = '$target.wav';
    }
    if (p.equals(p.normalize(target), p.normalize(path))) {
      return target;
    }
    await File(path).copy(target);
    return target;
  }

  @override
  Future<bool> openFolder(String directory) async {
    try {
      return await launchUrl(Uri.directory(directory));
    } on Object {
      return false;
    }
  }
}
