import 'dart:convert';
import 'dart:typed_data';

import 'adb.dart';
import 'ui_tree.dart';

/// What is on screen right now.
class Focus {
  const Focus(this.package, this.window);

  /// Package that receives touches, or null when it is system UI such as the
  /// notification shade or lock screen.
  final String? package;

  /// Window title, for messages.
  final String window;

  bool get isPermissionDialog =>
      window.contains('permissioncontroller') &&
      window.contains('GrantPermissionsActivity');
}

/// Reads the focused window from `dumpsys window`.
Focus parseFocus(String dump) {
  String? find(String key) =>
      RegExp('$key=(.*)').allMatches(dump).map((m) => m[1]!.trim()).where((v) {
        return v.isNotEmpty && v != 'null';
      }).firstOrNull;

  final component = RegExp(r'\s([A-Za-z][\w.]*)/([\w.$]+)');
  final window = find('mCurrentFocus');
  final app = find('mFocusedApp');
  if (window != null) {
    final match = component.firstMatch(window);
    if (match != null) return Focus(match[1], '${match[1]}/${match[2]}');
    // Menus and drop-downs are nameless windows of the focused app.
    if (!window.contains('PopupWindow')) {
      final title = window.replaceFirst(RegExp(r'^Window\{\S+ \S+ '), '');
      return Focus(null, title.replaceAll('}', ''));
    }
  }
  final match = app == null ? null : component.firstMatch(app);
  if (match != null) return Focus(match[1], '${match[1]}/${match[2]}');
  return const Focus(null, 'unknown');
}

/// Keys an agent may press. Power is left out on purpose: it can lock the
/// phone, which nobody can undo from the computer.
const allowedKeys = {
  'BACK': 4,
  'HOME': 3,
  'APP_SWITCH': 187,
  'ENTER': 66,
  'TAB': 61,
  'DELETE': 67,
  'ESCAPE': 111,
  'SPACE': 62,
  'MENU': 82,
  'DPAD_UP': 19,
  'DPAD_DOWN': 20,
  'DPAD_LEFT': 21,
  'DPAD_RIGHT': 22,
  'DPAD_CENTER': 23,
  'MOVE_HOME': 122,
  'MOVE_END': 123,
  'VOLUME_UP': 24,
  'VOLUME_DOWN': 25,
  // Only turns the screen on. It does not unlock the phone.
  'WAKEUP': 224,
};

/// Home, power, volume, sleep, wake and recent apps: these act on the whole
/// phone, also when they are sent to a private screen.
const phoneKeys = {3, 24, 25, 26, 164, 187, 223, 224};

/// One connected phone.
class Phone {
  Phone(
    this.runner, {
    required this.serial,
    required this.id,
    required this.name,
    this.androidVersion = '',
    this.sdk = 0,
    this.connection = 'usb',
  });

  final AdbRunner runner;

  /// Serial adb uses. Changes with the connection.
  final String serial;

  /// Hardware serial. Stays the same over USB and Wi-Fi.
  final String id;
  final String name;
  final String androidVersion;
  final int sdk;
  final String connection;

  Future<AdbResult> adb(
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 30),
  }) => runner.run(['-s', serial, ...arguments], timeout: timeout);

  /// Runs [command] on the phone. The caller quotes every variable part with
  /// [shellQuote] or validates it.
  Future<String> shell(
    String command, {
    Duration timeout = const Duration(seconds: 30),
    bool allowFailure = false,
  }) async {
    final result = await adb(['shell', command], timeout: timeout);
    if (!result.ok && !allowFailure) {
      throw DeviceException('$name: ${_explain(result.output)}');
    }
    return result.text;
  }

  static String _explain(String output) {
    if (output.contains('INJECT_EVENTS')) {
      return 'Android refused the touch. Turn on "USB debugging (Security '
          'settings)" in Developer options, then reconnect.';
    }
    final lines = const LineSplitter().convert(output);
    return lines.isEmpty ? 'The command failed.' : lines.take(6).join('\n');
  }

  Future<String> prop(String name) async =>
      (await shell('getprop ${shellQuote(name)}', allowFailure: true)).trim();

  Future<Focus> focus() async => parseFocus(
    await shell(
      "dumpsys window | grep -E 'mCurrentFocus|mFocusedApp'",
      allowFailure: true,
    ),
  );

  /// Screen size in the current orientation.
  Future<({int width, int height})> screenSize() async {
    final raw = await shell(
      "wm size; dumpsys window displays | grep -oE 'cur=[0-9]+x[0-9]+'",
      allowFailure: true,
    );
    final match =
        RegExp(r'cur=(\d+)x(\d+)').firstMatch(raw) ??
        RegExp(r'Override size:\s*(\d+)x(\d+)').firstMatch(raw) ??
        RegExp(r'Physical size:\s*(\d+)x(\d+)').firstMatch(raw);
    if (match == null) throw DeviceException('$name: no screen size reported.');
    return (width: int.parse(match[1]!), height: int.parse(match[2]!));
  }

  Future<Uint8List> screenshot() async {
    final result = await adb(['exec-out', 'screencap', '-p']);
    final bytes = Uint8List.fromList(result.stdout);
    // Phones with two displays print a warning before the image.
    final start = _indexOfPng(bytes);
    if (start < 0) {
      throw DeviceException('$name: could not take a screenshot.');
    }
    return start == 0 ? bytes : Uint8List.sublistView(bytes, start);
  }

  static int _indexOfPng(Uint8List bytes) {
    const magic = [0x89, 0x50, 0x4E, 0x47];
    for (var i = 0; i + 4 <= bytes.length && i < 4096; i++) {
      if (bytes[i] == magic[0] &&
          bytes[i + 1] == magic[1] &&
          bytes[i + 2] == magic[2] &&
          bytes[i + 3] == magic[3]) {
        return i;
      }
    }
    return -1;
  }

  /// Accessibility tree of the current screen. Flutter fills it from its
  /// semantics tree.
  Future<List<UiElement>> elements() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      final result = await adb(['exec-out', 'uiautomator', 'dump', '/dev/tty']);
      final text = result.text;
      final start = text.indexOf('<?xml');
      final end = text.lastIndexOf('</hierarchy>');
      if (start >= 0 && end > start) {
        return parseUiTree(text.substring(start, end + '</hierarchy>'.length));
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    throw DeviceException(
      '$name: could not read the UI tree. A running animation blocks it; '
      'try again or use a screenshot.',
    );
  }

  /// Display that touches, keys and apps go to. Null is the phone's screen.
  int? get display => null;

  Future<void> _input(String arguments, {Duration? timeout}) =>
      shell(
        'input ${display == null ? '' : '-d $display '}$arguments',
        timeout: timeout ?? const Duration(seconds: 30),
      ).then((output) {
        // Some brands print the exception but still exit with 0.
        if (output.contains('Exception')) {
          throw DeviceException('$name: ${_explain(output)}');
        }
      });

  Future<void> tap(int x, int y) => _input('tap $x $y');

  Future<void> swipe(int x1, int y1, int x2, int y2, {int ms = 300}) =>
      _input('swipe $x1 $y1 $x2 $y2 $ms');

  Future<void> longPress(int x, int y, {int ms = 700}) =>
      _input('swipe $x $y $x $y $ms');

  Future<void> drag(int x1, int y1, int x2, int y2, {int ms = 1200}) =>
      _input('draganddrop $x1 $y1 $x2 $y2 $ms');

  Future<void> pressKey(String key) {
    final code = allowedKeys[key.toUpperCase().replaceFirst('KEYCODE_', '')];
    if (code == null) {
      throw DeviceException(
        'Key "$key" is not available. Use one of: ${allowedKeys.keys.join(', ')}.',
      );
    }
    return _input('keyevent $code');
  }

  Future<void> typeText(String text) async {
    if (text.isEmpty) return;
    if (!RegExp(r'^[\x20-\x7E]*$').hasMatch(text)) {
      throw DeviceException(
        'Android\'s input command only types plain ASCII on one line. '
        'Type other characters in the hub mirror window.',
      );
    }
    // `input text` turns "%s" into a space, so never send the pair together.
    final parts = text.split('%s');
    for (var i = 0; i < parts.length; i++) {
      final part =
          '${i == 0 ? '' : 's'}${parts[i]}${i == parts.length - 1 ? '' : '%'}';
      if (part.isNotEmpty) await _input('text ${shellQuote(part)}');
    }
  }

  Future<void> install(String apkPath) async {
    final result = await adb([
      'install',
      '-r',
      apkPath,
    ], timeout: const Duration(minutes: 5));
    if (result.ok && !result.output.contains('Failure [')) return;
    throw DeviceException('$name: ${explainInstallFailure(result.output)}');
  }

  Future<void> launch(String package) async {
    checkPackageName(package);
    const launcher =
        '-a android.intent.action.MAIN -c android.intent.category.LAUNCHER';
    final found = await shell(
      'cmd package query-activities --brief $launcher $package 2>&1',
      allowFailure: true,
    );
    final activity = RegExp(
      '^\\s*(${RegExp.escape(package)}/\\S+)\\s*\$',
      multiLine: true,
    ).firstMatch(found)?[1];
    // Android 7 cannot list activities. monkey can open the app there, but it
    // may also change the rotation setting.
    if (activity == null && display != null) {
      throw DeviceException(
        '$name: $package cannot be opened on the private screen.',
      );
    }
    final output = await shell(
      activity == null
          ? 'monkey -p $package -c android.intent.category.LAUNCHER 1 2>&1'
          : 'am start ${display == null ? '' : '--display $display '}$launcher -f 0x10200000 -n ${shellQuote(activity)} 2>&1',
      allowFailure: true,
    );
    if (RegExp(
      'No activities found|aborted|Error|SecurityException',
    ).hasMatch(output)) {
      throw DeviceException(
        '$name: $package is not installed or has nothing to open.',
      );
    }
  }

  Future<void> stop(String package) =>
      shell('am force-stop ${checkPackageName(package)}');

  Future<void> clearData(String package) async {
    final output = await shell('pm clear ${checkPackageName(package)}');
    if (!output.contains('Success')) {
      throw DeviceException('$name: could not clear the data of $package.');
    }
  }

  Future<void> uninstall(String package) async {
    final result = await adb(['uninstall', checkPackageName(package)]);
    if (!result.output.contains('Success')) {
      throw DeviceException('$name: could not uninstall $package.');
    }
  }
}

/// Turns adb's install error codes into advice.
String explainInstallFailure(String output) {
  final code = RegExp(r'INSTALL_[A-Z_]+').firstMatch(output)?[0];
  return switch (code) {
    'INSTALL_FAILED_UPDATE_INCOMPATIBLE' =>
      'The installed app is signed with a different key. Uninstall it first '
          '($code).',
    'INSTALL_FAILED_VERSION_DOWNGRADE' =>
      'A newer version is installed. Raise the version or uninstall it first '
          '($code).',
    'INSTALL_FAILED_INSUFFICIENT_STORAGE' =>
      'The phone is out of storage ($code).',
    'INSTALL_FAILED_NO_MATCHING_ABIS' =>
      'The build has no native code for this phone\'s processor ($code).',
    'INSTALL_FAILED_OLDER_SDK' =>
      'The phone\'s Android version is older than the app\'s minSdk ($code).',
    'INSTALL_FAILED_USER_RESTRICTED' || 'INSTALL_FAILED_ABORTED' =>
      'The phone refused the install. Confirm it on the phone, and turn on '
          '"Install via USB" in Developer options if it exists ($code).',
    null =>
      output.trim().isEmpty
          ? 'Install failed.'
          : const LineSplitter().convert(output.trim()).last,
    _ => 'Install failed ($code).',
  };
}

/// Lists online phones once each, even when one is connected over both USB
/// and Wi-Fi. USB wins because it is faster.
Future<List<Phone>> findPhones(Adb adb) async {
  final online = (await adb.devices()).where((d) => d.online).toList();
  final phones = await Future.wait([
    for (final device in online)
      () async {
        final result = await adb.runner.run([
          '-s',
          device.serial,
          'shell',
          'getprop ro.serialno; getprop ro.product.manufacturer; '
              'getprop ro.product.model; getprop ro.build.version.release; '
              'getprop ro.build.version.sdk',
        ]);
        final lines = const LineSplitter().convert(result.text);
        String line(int i) => i < lines.length ? lines[i].trim() : '';
        final maker = line(1);
        final model = line(2).isEmpty ? device.model ?? '' : line(2);
        return Phone(
          adb.runner,
          serial: device.serial,
          id: line(0).isEmpty ? device.serial : line(0),
          name: model.isEmpty
              ? device.serial
              : maker.isEmpty ||
                    maker.toLowerCase() == 'unknown' ||
                    model.toLowerCase().startsWith(maker.toLowerCase())
              ? model
              : '${maker[0].toUpperCase()}${maker.substring(1)} $model',
          androidVersion: line(3),
          sdk: int.tryParse(line(4)) ?? 0,
          connection: device.connection,
        );
      }(),
  ]);
  phones.sort((a, b) {
    int rank(Phone p) => p.connection == 'wifi' ? 1 : 0;
    return rank(a).compareTo(rank(b));
  });
  final seen = <String>{};
  return phones.where((p) => seen.add(p.id)).toList();
}
