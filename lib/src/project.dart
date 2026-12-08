import 'dart:io';

import 'package:path/path.dart' as p;

/// A Flutter project found on disk.
class FlutterProject {
  FlutterProject(this.root, this.name);

  final Directory root;
  final String name;

  /// Walks up from [start] to the nearest pubspec.yaml and returns it as a
  /// project if it depends on the Flutter SDK.
  static FlutterProject? find(Directory start) {
    var dir = start.absolute;
    while (true) {
      final pubspec = File(p.join(dir.path, 'pubspec.yaml'));
      if (pubspec.existsSync()) {
        final content = pubspec.readAsStringSync();
        if (!isFlutterPubspec(content)) return null;
        return FlutterProject(dir, readName(content) ?? p.basename(dir.path));
      }
      final parent = dir.parent;
      if (parent.path == dir.path) return null;
      dir = parent;
    }
  }

  /// True when the pubspec declares `sdk: flutter`.
  static bool isFlutterPubspec(String content) =>
      RegExp(r'^\s+sdk:\s*flutter\s*$', multiLine: true).hasMatch(content);

  /// Reads the `name:` field of a pubspec.
  static String? readName(String content) =>
      RegExp(r'^name:\s*([A-Za-z0-9_]+)', multiLine: true)
          .firstMatch(content)
          ?.group(1);

  String path(String relative) => p.join(root.path, relative);

  bool get hasAndroid => Directory(path('android')).existsSync();

  bool get hasWeb => Directory(path('web')).existsSync();
}
