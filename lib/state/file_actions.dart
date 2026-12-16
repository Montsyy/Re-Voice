import 'dart:io';
import 'dart:ui' show Rect;

import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'audio_export.dart';

enum TextExportKind {
  plain('txt', 'Teks', 'text/plain'),
  subtitle('srt', 'Subtitle SRT', 'application/x-subrip');

  const TextExportKind(this.extension, this.label, this.mimeType);

  final String extension;
  final String label;
  final String mimeType;
}

abstract interface class FileActions {
  bool get canShare;
  bool get canExport;
  bool get canOpenFolder;
  Future<void> share(String path, {required String mimeType, Rect? origin});
  Future<String?> pickExportTarget(String suggestedName, ExportFormat format);
  Future<String?> pickTextTarget(String suggestedName, TextExportKind kind);
  Future<bool> openFolder(String directory);
}

class PlatformFileActions implements FileActions {
  const PlatformFileActions();

  static XTypeGroup _typeGroup(ExportFormat format) => switch (format) {
        ExportFormat.flac => const XTypeGroup(
            label: 'Audio FLAC',
            extensions: ['flac'],
            mimeTypes: ['audio/flac'],
            uniformTypeIdentifiers: ['org.xiph.flac'],
          ),
        ExportFormat.opus => const XTypeGroup(
            label: 'Audio Opus',
            extensions: ['opus'],
            mimeTypes: ['audio/ogg', 'audio/opus'],
            uniformTypeIdentifiers: ['org.xiph.opus'],
          ),
        _ => const XTypeGroup(
            label: 'Audio WAV',
            extensions: ['wav'],
            mimeTypes: ['audio/wav', 'audio/x-wav'],
            uniformTypeIdentifiers: ['com.microsoft.waveform-audio'],
          ),
      };

  @override
  bool get canShare => Platform.isAndroid || Platform.isWindows;

  @override
  bool get canExport => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  bool get canOpenFolder => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  Future<void> share(String path, {required String mimeType, Rect? origin}) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path, mimeType: mimeType)],
        title: p.basename(path),
        sharePositionOrigin: origin,
      ),
    );
  }

  @override
  Future<String?> pickExportTarget(String suggestedName, ExportFormat format) async {
    final location = await getSaveLocation(
      acceptedTypeGroups: [_typeGroup(format)],
      suggestedName: suggestedName,
      confirmButtonText: 'Ekspor',
      canCreateDirectories: true,
    );
    if (location == null) {
      return null;
    }
    var target = location.path;
    if (p.extension(target).toLowerCase() != '.${format.extension}') {
      target = '$target.${format.extension}';
    }
    return target;
  }

  @override
  Future<String?> pickTextTarget(String suggestedName, TextExportKind kind) async {
    final location = await getSaveLocation(
      acceptedTypeGroups: [
        XTypeGroup(label: kind.label, extensions: [kind.extension], mimeTypes: [kind.mimeType]),
      ],
      suggestedName: suggestedName,
      confirmButtonText: 'Ekspor',
      canCreateDirectories: true,
    );
    if (location == null) {
      return null;
    }
    var target = location.path;
    if (p.extension(target).toLowerCase() != '.${kind.extension}') {
      target = '$target.${kind.extension}';
    }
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
