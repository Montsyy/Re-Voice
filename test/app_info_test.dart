import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:revoice/app_info.dart';

void main() {
  test('kAppVersion sama dengan versi di pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsLinesSync();
    final line = pubspec.firstWhere((l) => l.startsWith('version:'));
    final version = line.substring('version:'.length).trim().split('+').first;
    expect(kAppVersion, version);
  });

  test('aset logo tersedia dan terdaftar', () {
    expect(File(kAppLogoAsset).existsSync(), isTrue);
    expect(File('pubspec.yaml').readAsStringSync(), contains(kAppLogoAsset));
  });
}
