import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// A problem the user or agent can act on. The message is shown as is.
class DeviceException implements Exception {
  DeviceException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raw output of one adb call.
class AdbResult {
  AdbResult(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final List<int> stdout;
  final String stderr;

  String get text => const Utf8Decoder(allowMalformed: true).convert(stdout);

  /// stdout and stderr together: adb reports errors on either.
  String get output => '$text\n$stderr'.trim();

  bool get ok => exitCode == 0;
}

/// Runs adb. Tests replace this with a fake.
abstract interface class AdbRunner {
  Future<AdbResult> run(List<String> arguments, {Duration timeout});

  /// Starts a command that keeps running, such as the screen server.
  Future<Process> start(List<String> arguments);
}

/// Runs the real adb binary. Arguments never pass through a local shell.
class ProcessAdbRunner implements AdbRunner {
  ProcessAdbRunner(this.executable);

  final String executable;

  @override
  Future<Process> start(List<String> arguments) =>
      Process.start(executable, arguments);

  @override
  Future<AdbResult> run(
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final Process process;
    try {
      process = await Process.start(executable, arguments);
    } on ProcessException catch (e) {
      throw DeviceException('Could not start adb: ${e.message}');
    }
    await process.stdin.close();
    final out = BytesBuilder(copy: false);
    final stdoutDone = process.stdout.forEach(out.add);
    final stderrText = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    var timedOut = false;
    final timer = Timer(timeout, () {
      timedOut = true;
      process.kill();
    });
    final exitCode = await process.exitCode;
    timer.cancel();
    if (timedOut) {
      throw DeviceException(
        'adb ${arguments.take(4).join(' ')} did not finish in '
        '${timeout.inSeconds}s. Is the phone still connected and unlocked?',
      );
    }
    await stdoutDone;
    return AdbResult(exitCode, out.takeBytes(), await stderrText);
  }
}

/// Finds adb in HUB_ADB, ANDROID_HOME, the usual SDK folders, or on the PATH.
String? locateAdb({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final exe = Platform.isWindows ? 'adb.exe' : 'adb';
  final home = env['HOME'] ?? env['USERPROFILE'];
  final candidates = [
    // Hub for macOS passes its own adb: two versions keep restarting each
    // other's server.
    if (env['HUB_ADB'] case final path? when path.isNotEmpty) path,
    for (final key in ['ANDROID_HOME', 'ANDROID_SDK_ROOT'])
      if (env[key] case final root? when root.isNotEmpty)
        p.join(root, 'platform-tools', exe),
    if (home != null) ...[
      p.join(home, 'Library', 'Android', 'sdk', 'platform-tools', exe),
      p.join(home, 'Android', 'Sdk', 'platform-tools', exe),
    ],
    if (env['LOCALAPPDATA'] case final local?)
      p.join(local, 'Android', 'Sdk', 'platform-tools', exe),
    '/opt/homebrew/bin/adb',
    for (final dir in (env['PATH'] ?? '').split(Platform.isWindows ? ';' : ':'))
      if (dir.isNotEmpty) p.join(dir, exe),
  ];
  for (final path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

/// Quotes [value] as one word for the shell on the phone.
///
/// `adb shell a b` joins its arguments with spaces and hands the line to
/// `sh`, so every value that is not a constant must go through here.
String shellQuote(String value) {
  if (value.contains('\x00')) {
    throw DeviceException('Text must not contain NUL characters.');
  }
  return "'${value.replaceAll("'", r"'\''")}'";
}

final _packagePattern = RegExp(
  r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$',
);

bool isPackageName(String name) =>
    name.length <= 255 && _packagePattern.hasMatch(name);

/// Returns [name] when it is a valid Android application id.
String checkPackageName(String name) {
  if (!isPackageName(name)) {
    throw DeviceException('"$name" is not a valid Android package name.');
  }
  return name;
}

/// One line of `adb devices -l`.
class AdbDevice {
  AdbDevice({required this.serial, required this.state, this.model});

  final String serial;
  final String state;
  final String? model;

  bool get online => state == 'device';

  String get connection {
    if (serial.startsWith('emulator-')) return 'emulator';
    if (serial.contains(':') || serial.contains('_adb-tls-connect')) {
      return 'wifi';
    }
    return 'usb';
  }
}

List<AdbDevice> parseDevices(String output) {
  final devices = <AdbDevice>[];
  for (final raw in const LineSplitter().convert(output)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('*') || line.startsWith('List of')) {
      continue;
    }
    // mDNS serials may contain a space: "adb-XYZ (2)._adb-tls-connect._tcp".
    final match = RegExp(
      r'^(.+?)\s+(device|offline|unauthorized|authorizing|connecting|'
      r'recovery|sideload|bootloader|host|no permissions)\b(.*)$',
    ).firstMatch(line);
    if (match == null) continue;
    final model = RegExp(r'\bmodel:(\S+)').firstMatch(match[3]!)?[1];
    devices.add(
      AdbDevice(
        serial: match[1]!,
        state: match[2]!,
        model: model?.replaceAll('_', ' '),
      ),
    );
  }
  return devices;
}

/// One line of `adb mdns services`.
class MdnsService {
  MdnsService(this.name, this.address, {required this.pairing});

  final String name;

  /// `host:port`.
  final String address;

  /// True while the phone shows its pairing dialog, false for a phone that
  /// accepts connections from paired computers.
  final bool pairing;

  String get host => address.substring(0, address.lastIndexOf(':'));
}

List<MdnsService> parseMdnsServices(String output) => [
  for (final line in const LineSplitter().convert(output))
    if (RegExp(
          r'^(.+?)\s+_adb-tls-(pairing|connect)\._tcp\.?\s+(\S+:\d+)\s*$',
        ).firstMatch(line)
        case final m?)
      MdnsService(m[1]!, m[3]!, pairing: m[2] == 'pairing'),
];

/// adb commands that are not tied to a phone.
class Adb {
  Adb(this.runner);

  final AdbRunner runner;

  /// Throws a [DeviceException] with install advice when adb is missing.
  factory Adb.locate() {
    final path = locateAdb();
    if (path == null) {
      throw DeviceException(
        'adb was not found. Install Android platform-tools or set ANDROID_HOME.',
      );
    }
    return Adb(ProcessAdbRunner(path));
  }

  Future<List<AdbDevice>> devices() async =>
      parseDevices((await runner.run(['devices', '-l'])).text);

  Future<List<MdnsService>> mdnsServices() async =>
      parseMdnsServices((await runner.run(['mdns', 'services'])).text);

  Future<String> pair(String address, String code) async =>
      (await runner.run(['pair', address, code])).output;

  Future<String> connect(String address) async => (await runner.run([
    'connect',
    address,
  ], timeout: const Duration(seconds: 15))).output;
}
