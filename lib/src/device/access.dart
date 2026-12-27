import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'adb.dart';
import 'phone.dart';

/// What the user allowed, shared by every hub process on this computer.
///
/// Lives in `~/.hub`: `devices.json` lists approved phones, the file
/// `stopped` blocks agents, and `activity.json` holds the last agent action.
class AccessStore {
  AccessStore(this.directory);

  factory AccessStore.user() {
    final env = Platform.environment;
    final home = env['HUB_HOME'];
    if (home != null && home.isNotEmpty) return AccessStore(Directory(home));
    final user = env['HOME'] ?? env['USERPROFILE'];
    if (user == null) {
      throw DeviceException('No home folder found. Set HUB_HOME to a folder.');
    }
    return AccessStore(Directory(p.join(user, '.hub')));
  }

  final Directory directory;

  File get _devices => File(p.join(directory.path, 'devices.json'));
  File get _stopped => File(p.join(directory.path, 'stopped'));
  File get _activity => File(p.join(directory.path, 'activity.json'));

  /// Hardware serial to name.
  Map<String, String> approved() {
    try {
      final json = jsonDecode(_devices.readAsStringSync());
      return (json as Map).cast<String, String>();
    } on FileSystemException {
      return {};
    } on FormatException {
      return {}; // A damaged file approves nothing.
    } on TypeError {
      return {};
    }
  }

  bool isApproved(Phone phone) => approved().containsKey(phone.id);

  void approve(Phone phone) =>
      _saveDevices(approved()..[phone.id] = phone.name);

  void revoke(String id) => _saveDevices(approved()..remove(id));

  void _saveDevices(Map<String, String> devices) =>
      _write(_devices, jsonEncode(devices));

  /// True after the user pressed stop. Agents stay blocked until resume.
  bool get stopped => _stopped.existsSync();

  void stop() => _write(_stopped, '');

  void resume() {
    if (_stopped.existsSync()) _stopped.deleteSync();
  }

  void recordActivity(Phone phone, String action) => _write(
    _activity,
    jsonEncode({
      'device': phone.id,
      'action': action,
      'time': DateTime.now().millisecondsSinceEpoch,
    }),
  );

  /// The last agent action, or null when it is older than [within].
  ({String device, String action})? recentActivity({
    Duration within = const Duration(seconds: 15),
  }) {
    try {
      final json = jsonDecode(_activity.readAsStringSync());
      if (json case {
        'device': final String device,
        'action': final String action,
        'time': final int time,
      }) {
        final age = DateTime.now().millisecondsSinceEpoch - time;
        if (age <= within.inMilliseconds) {
          return (device: device, action: action);
        }
      }
    } on FileSystemException {
      // Nothing recorded yet.
    } on FormatException {
      // Being replaced right now.
    }
    return null;
  }

  File get _private => File(p.join(directory.path, 'private.json'));

  /// Mirror address for every phone with an open private screen, by hardware
  /// serial. The address holds the session token, like the page itself.
  Map<String, String> privateScreens() {
    try {
      final json = jsonDecode(_private.readAsStringSync());
      return (json as Map).cast<String, String>();
    } on FileSystemException {
      return {};
    } on FormatException {
      return {};
    } on TypeError {
      return {};
    }
  }

  void setPrivateScreen(String id, String? url) {
    final screens = privateScreens();
    if (url == null) {
      if (screens.remove(id) == null) return;
    } else {
      screens[id] = url;
    }
    _write(_private, jsonEncode(screens));
  }

  void _write(File file, String content) {
    directory.createSync(recursive: true);
    if (!Platform.isWindows) {
      Process.runSync('chmod', ['700', directory.path]);
    }
    // Rename, so other processes never read half a file.
    File('${file.path}.$pid.tmp')
      ..writeAsStringSync(content, flush: true)
      ..renameSync(file.path);
  }
}

/// Decides whether an agent may act. Every tool goes through here.
class AgentPolicy {
  AgentPolicy(this.store, {required this.packages, this.anyApp = false});

  final AccessStore store;

  /// Apps the agent may see and use.
  final Set<String> packages;

  /// Set only by the user with `hub mcp --any-app`.
  final bool anyApp;

  void checkPhone(Phone phone) {
    checkNotStopped();
    if (!store.isApproved(phone)) {
      throw DeviceException(
        '${phone.name} is not approved for agents. Ask the user to run '
        '`hub allow` in a terminal and confirm this phone.',
      );
    }
  }

  void checkNotStopped() {
    if (store.stopped) {
      throw DeviceException(
        'The user stopped agent control. Do not retry. It continues after the '
        'user runs `hub resume`.',
      );
    }
  }

  bool allows(String package) => anyApp || packages.contains(package);

  void checkPackage(String package) {
    checkPackageName(package);
    if (allows(package)) return;
    throw DeviceException(
      '$package is outside this session. '
      '${packages.isEmpty ? 'No app is set: start hub mcp in a Flutter project that was built once, or with --package.' : 'Allowed: ${packages.join(', ')}.'}',
    );
  }

  /// Refuses to read or touch the screen while another app is in front.
  Future<void> checkScreen(Phone phone) async {
    if (anyApp) return;
    final focus = await phone.focus();
    if (packages.contains(focus.package) || focus.isPermissionDialog) return;
    throw DeviceException(
      '${phone.name} is showing ${focus.package ?? focus.window}, which is '
      'outside this session. Open the app with launch_app first. If the phone '
      'is locked, ask the user to unlock it.',
    );
  }
}
