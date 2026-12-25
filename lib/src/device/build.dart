import 'dart:convert';
import 'dart:io';

import '../project.dart';

/// Finds the project's newest APK and its application id.
///
/// Gradle writes the id to `output-metadata.json`, which already includes
/// flavors and suffixes that build.gradle alone does not show.
({File apk, String package})? latestBuild(FlutterProject project) {
  ({File apk, String package})? newest;
  for (final mode in ['debug', 'profile', 'release']) {
    final apk = File(
      project.path('build/app/outputs/flutter-apk/app-$mode.apk'),
    );
    final metadata = File(
      project.path('build/app/outputs/apk/$mode/output-metadata.json'),
    );
    if (!apk.existsSync() || !metadata.existsSync()) continue;
    final String package;
    try {
      final json = jsonDecode(metadata.readAsStringSync());
      if (json case {'applicationId': final String id}) {
        package = id;
      } else {
        continue;
      }
    } on FormatException {
      continue;
    }
    if (newest == null ||
        apk.lastModifiedSync().isAfter(newest.apk.lastModifiedSync())) {
      newest = (apk: apk, package: package);
    }
  }
  return newest;
}
