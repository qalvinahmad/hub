import 'dart:convert';
import 'dart:io';

import 'project.dart';

/// Returns the first line of `flutter --version`, or null when Flutter is
/// not on the PATH.
Future<String?> flutterVersion() async {
  try {
    final result = await Process.run('flutter', [
      '--version',
    ], runInShell: Platform.isWindows);
    if (result.exitCode != 0) return null;
    final output = '${result.stdout}'.trim();
    return output.isEmpty ? null : output.split('\n').first.trim();
  } on ProcessException {
    return null;
  }
}

/// Outcome of an APK build.
class BuildResult {
  BuildResult.success(File this.apk) : error = null;
  BuildResult.failure(String this.error) : apk = null;

  final File? apk;
  final String? error;

  bool get ok => apk != null;
}

/// Runs `flutter build apk` for a project.
class ApkBuilder {
  ApkBuilder(this.project, {this.release = false});

  final FlutterProject project;
  final bool release;

  File get apkFile => File(
    project.path(
      'build/app/outputs/flutter-apk/${release ? 'app-release.apk' : 'app-debug.apk'}',
    ),
  );

  Future<BuildResult> build() async {
    final Process process;
    try {
      process = await Process.start(
        'flutter',
        [
          'build',
          'apk',
          release ? '--release' : '--debug',
          // Debug builds report errors only to an attached debugger by default.
          // hub reads them from the device log instead.
          if (!release)
            '--dart-define=flutter.inspector.structuredErrors=false',
        ],
        workingDirectory: project.root.path,
        runInShell: Platform.isWindows,
      );
    } on ProcessException catch (e) {
      return BuildResult.failure('Could not start flutter: ${e.message}');
    }

    final output = StringBuffer();
    const decoder = Utf8Decoder(allowMalformed: true);
    await Future.wait([
      process.stdout.transform(decoder).forEach(output.write),
      process.stderr.transform(decoder).forEach(output.write),
    ]);
    final exitCode = await process.exitCode;

    final apk = apkFile;
    if (exitCode == 0 && apk.existsSync()) return BuildResult.success(apk);
    return BuildResult.failure(_lastLines(output.toString(), 25));
  }

  static String _lastLines(String text, int count) {
    final lines = const LineSplitter()
        .convert(text)
        .where((line) => line.trim().isNotEmpty)
        .toList();
    final start = lines.length > count ? lines.length - count : 0;
    return lines.sublist(start).join('\n');
  }
}
