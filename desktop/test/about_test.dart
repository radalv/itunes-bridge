import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/about.dart';

void main() {
  test('the version shown in the app matches pubspec.yaml', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(appVersion, line.split(':')[1].trim().split('+').first);
  });
}
