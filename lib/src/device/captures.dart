import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'adb.dart';
import 'phone.dart';

/// Reduces [name] to a file name without folders or special characters.
String plainFileName(String name) {
  final safe = name
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(RegExp(r'[\x00-\x1f:*?"<>|]'), '_')
      .replaceFirst(RegExp(r'^\.+'), '');
  return safe.isEmpty ? 'file' : safe;
}

/// Folder on this computer for screenshots, recordings and copied files.
class CaptureFolder {
  CaptureFolder(this.directory);

  /// `~/Downloads/hub`, or `~/hub` without a Downloads folder.
  factory CaptureFolder.user() {
    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'];
    if (home == null) {
      throw DeviceException('No home folder found. Pass --save-to.');
    }
    final downloads = Directory(p.join(home, 'Downloads'));
    return CaptureFolder(
      Directory(
        downloads.existsSync()
            ? p.join(downloads.path, 'hub')
            : p.join(home, 'hub'),
      ),
    );
  }

  final Directory directory;

  /// A path that is still free, so nothing on this computer is overwritten.
  /// [name] may come from the phone, so it is reduced to a plain file name.
  File reserve(String name) {
    final safe = plainFileName(name);
    directory.createSync(recursive: true);
    final stem = p.basenameWithoutExtension(safe);
    final extension = p.extension(safe);
    for (var i = 1; ; i++) {
      final file = File(
        p.join(directory.path, i == 1 ? safe : '$stem ($i)$extension'),
      );
      if (FileSystemEntity.typeSync(file.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return file;
      }
    }
  }

  /// Name such as `SM-A546E 2026-12-27 14.03.09.png`.
  File reserveFor(Phone phone, String extension) {
    final now = DateTime.now().toIso8601String().substring(0, 19);
    return reserve(
      '${phone.name} ${now.replaceFirst('T', ' ').replaceAll(':', '.')}'
      '.$extension',
    );
  }
}

/// A running `screenrecord` on one phone.
class ScreenRecording {
  ScreenRecording._(this.phone, this._remote, this._process, this._pid) {
    _process.exitCode.then((_) => _ended = true);
  }

  /// Android stops a recording after three minutes.
  static const limit = Duration(minutes: 3);

  final Phone phone;
  final String _remote;
  final Process _process;
  final int _pid;
  var _ended = false;

  static Future<ScreenRecording> start(Phone phone, {Duration? maximum}) async {
    final id = Random.secure().nextInt(1 << 32).toRadixString(16);
    final remote = '/data/local/tmp/hub-recording-$id.mp4';
    final seconds = min((maximum ?? limit).inSeconds, limit.inSeconds);
    // `exec` keeps the pid, so the printed one belongs to screenrecord.
    final process = await phone.runner.start([
      '-s', phone.serial, 'shell', //
      'echo \$\$; exec screenrecord --time-limit $seconds $remote',
    ]);
    unawaited(process.stdin.close().then((_) {}, onError: (Object _) {}));
    final output = StringBuffer();
    final pid = Completer<int?>();
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (pid.isCompleted) {
              output.writeln(line);
            } else {
              pid.complete(int.tryParse(line.trim()));
            }
          },
          onDone: () {
            if (!pid.isCompleted) pid.complete(null);
          },
        );
    process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(output.write);

    final started = await pid.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () => null,
    );
    // An unsupported phone gives up right away.
    final failed = await process.exitCode
        .then((_) => true)
        .timeout(const Duration(milliseconds: 700), onTimeout: () => false);
    if (started == null || failed) {
      process.kill();
      await phone.shell('rm -f $remote', allowFailure: true);
      final reason = '$output'.trim();
      throw DeviceException(
        '${phone.name} could not record the screen.'
        '${reason.isEmpty ? '' : ' $reason'}',
      );
    }
    return ScreenRecording._(phone, remote, process, started);
  }

  /// Ends the recording and copies it to [target].
  Future<void> save(File target) async {
    try {
      await _end();
      await phone.pull(_remote, target);
    } finally {
      await _clean();
    }
  }

  /// Ends the recording and throws it away.
  Future<void> discard() async {
    try {
      await _end();
    } on DeviceException {
      // The phone is gone. Its time limit ends the recording.
    } finally {
      await _clean();
    }
  }

  Future<void> _end() async {
    if (_ended) return; // By its time limit.
    // SIGINT makes screenrecord write the index that players need.
    await phone.shell('kill -2 $_pid', allowFailure: true);
    await _process.exitCode.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        _process.kill();
        throw DeviceException('${phone.name}: the recording did not finish.');
      },
    );
  }

  Future<void> _clean() async {
    try {
      await phone.shell('rm -f $_remote', allowFailure: true);
    } on DeviceException {
      // The phone is gone.
    }
  }
}

/// A file or folder in the shared storage of a phone.
class PhoneFile {
  PhoneFile(this.path, this.size, this.modified, {required this.isFolder});

  final String path;
  final int size;
  final DateTime modified;
  final bool isFolder;

  Map<String, Object?> toJson() => {
    'path': path,
    if (isFolder) 'folder': true else 'bytes': size,
    'modified': modified.toIso8601String(),
  };
}

/// Returns [path] in one spelling, or refuses anything outside the shared
/// storage, where photos, videos and downloads are.
String checkSharedPath(String path) {
  final normal = p.posix.normalize(path.trim());
  for (final root in ['/sdcard', '/storage/emulated/0']) {
    if (normal == root) return '/sdcard';
    if (normal.startsWith('$root/') && !normal.contains('\x00')) {
      return '/sdcard${normal.substring(root.length)}';
    }
  }
  throw DeviceException(
    '"$path" is outside the shared storage. Use a path in /sdcard, such as '
    '/sdcard/DCIM/Camera.',
  );
}

/// Reads the output of `stat -c '%s %Y %F|%n'`.
List<PhoneFile> parseFiles(String output) => [
  for (final line in const LineSplitter().convert(output))
    if (RegExp(r'^(\d+) (\d+) ([^|]+)\|(/.+)$').firstMatch(line) case final m?)
      PhoneFile(
        m[4]!.replaceAll(RegExp('/{2,}'), '/'),
        int.parse(m[1]!),
        DateTime.fromMillisecondsSinceEpoch(int.parse(m[2]!) * 1000),
        isFolder: m[3] == 'directory',
      ),
];

extension PhoneStorage on Phone {
  /// Files in [folder], newest first.
  Future<List<PhoneFile>> files(String folder, {bool recursive = false}) async {
    final path = checkSharedPath(folder);
    // /sdcard is a link, so the slash is needed to look inside it.
    final output = await shell(
      'find ${shellQuote('$path/')} -mindepth 1 -maxdepth ${recursive ? 6 : 1} '
      "-exec stat -c '%s %Y %F|%n' {} + 2>&1",
      timeout: const Duration(minutes: 1),
      allowFailure: true,
    );
    final files = parseFiles(output);
    if (files.isEmpty && output.trim().isNotEmpty) {
      throw DeviceException('$name: ${output.trim().split('\n').first}');
    }
    return files..sort((a, b) => b.modified.compareTo(a.modified));
  }

  /// Copies [path] from the phone to [target].
  Future<void> pull(String path, File target) async {
    final result = await adb([
      'pull', path, target.path, //
    ], timeout: const Duration(minutes: 10));
    if (!result.ok || !target.existsSync()) {
      throw DeviceException(
        '$name: could not copy $path. '
        '${result.output.split('\n').last}',
      );
    }
  }

  /// Copies [source] to the Download folder and returns its path there.
  /// Files that are already on the phone are never overwritten.
  Future<String> push(File source, String fileName) async {
    final safe = plainFileName(fileName);
    final stem = p.basenameWithoutExtension(safe);
    final extension = p.extension(safe);
    const folder = '/sdcard/Download';
    for (var i = 1; ; i++) {
      final path = '$folder/${i == 1 ? safe : '$stem ($i)$extension'}';
      final found = await shell(
        '[ -e ${shellQuote(path)} ] && echo taken || echo free',
      );
      if (found.trim() == 'taken' && i < 1000) continue;
      final result = await adb([
        'push', source.path, path, //
      ], timeout: const Duration(minutes: 30));
      if (result.ok) return path;
      throw DeviceException(
        '$name: could not copy $safe. ${result.output.split('\n').last}',
      );
    }
  }

  /// Packages that have an icon in the launcher.
  Future<List<String>> launchableApps() async {
    final output = await shell(
      'cmd package query-activities --brief '
      '-a android.intent.action.MAIN -c android.intent.category.LAUNCHER',
      allowFailure: true,
    );
    final packages = {
      for (final m in RegExp(
        r'^\s*([A-Za-z][\w.]*)/\S+\s*$',
        multiLine: true,
      ).allMatches(output))
        m[1]!,
    };
    if (packages.isEmpty) {
      throw DeviceException('$name did not list its apps (needs Android 8).');
    }
    return packages.toList()..sort();
  }
}
