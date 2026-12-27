import 'dart:io';

import 'package:hub_flutter/src/device/captures.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('file names from the phone cannot leave the folder', () {
    final temp = Directory.systemTemp.createTempSync('hub_test_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final folder = CaptureFolder(temp);
    for (final name in ['../../a.txt', r'..\a.txt', '.zshrc', '..', 'a:b']) {
      final file = folder.reserve(name);
      expect(p.dirname(file.path), temp.path, reason: name);
      expect(p.basename(file.path), isNot(startsWith('.')), reason: name);
    }
  });

  test('reads names with spaces and bars', () {
    final files = parseFiles(
      '12 1700000000 regular file|/sdcard/My | file.txt\nfind: denied\n',
    );
    expect(files.single.path, '/sdcard/My | file.txt');
    expect(files.single.size, 12);
    expect(files.single.isFolder, isFalse);
  });
}
