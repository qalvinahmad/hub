import 'dart:io';

import 'package:path/path.dart' as p;

/// A Flutter project found on disk.
class FlutterProject {
  /// Creates a project rooted at [root] with the pubspec [name].
  FlutterProject(this.root, this.name);

  /// Folder that holds the project's pubspec.yaml.
  final Directory root;

  /// The `name:` field of the pubspec.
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

  /// Absolute path of [relative] inside the project.
  String path(String relative) => p.join(root.path, relative);

  /// True when the project has an `android/` folder.
  bool get hasAndroid => Directory(path('android')).existsSync();

  /// True when the project has a `web/` folder.
  bool get hasWeb => Directory(path('web')).existsSync();
}
