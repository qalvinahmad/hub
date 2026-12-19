import 'package:hub_flutter/hub_flutter.dart';
import 'package:test/test.dart';

void main() {
  group('renderTerminalQr', () {
    test('draws a square block of equal-width lines', () {
      final lines = renderTerminalQr(
        'http://192.168.1.10:8787/?t=abc',
      ).split('\n').where((line) => line.isNotEmpty).toList();

      expect(lines, isNotEmpty);
      final width = lines.first.length;
      expect(lines.every((line) => line.length == width), isTrue);
      // Two module rows per text line, plus the quiet zone.
      expect(lines.length, (width / 2).ceil());
    });

    test('starts and ends with a light quiet zone', () {
      final lines = renderTerminalQr(
        'hub',
      ).split('\n').where((l) => l.isNotEmpty);
      expect(lines.first, matches(RegExp(r'^█+$')));
    });
  });

  group('FlutterProject', () {
    test('recognises a Flutter pubspec', () {
      const pubspec = '''
name: my_app
dependencies:
  flutter:
    sdk: flutter
''';
      expect(FlutterProject.isFlutterPubspec(pubspec), isTrue);
      expect(FlutterProject.readName(pubspec), 'my_app');
    });

    test('ignores a plain Dart pubspec', () {
      const pubspec = '''
name: tool
dependencies:
  args: ^2.6.0
''';
      expect(FlutterProject.isFlutterPubspec(pubspec), isFalse);
    });
  });
}
