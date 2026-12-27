import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'access.dart';
import 'adb.dart';
import 'phone.dart';
import 'ui_tree.dart';

/// Reads the focused window of [display] from `dumpsys window displays`.
Focus parseDisplayFocus(String dump, int display) {
  final sections = dump.split(RegExp(r'Display: mDisplayId='));
  for (final section in sections.skip(1)) {
    if (RegExp(r'^\d+').firstMatch(section)?[0] == '$display') {
      return parseFocus(section);
    }
  }
  return const Focus(null, 'unknown');
}

/// A phone used through the private screen of a running mirror. Nothing done
/// here shows on the phone itself.
class PrivatePhone extends Phone {
  PrivatePhone._(
    Phone phone,
    this._mirror,
    this.display, {
    required this.width,
    required this.height,
  }) : super(
         phone.runner,
         serial: phone.serial,
         id: phone.id,
         name: phone.name,
         androidVersion: phone.androidVersion,
         sdk: phone.sdk,
         connection: phone.connection,
       );

  /// Address of the mirror page, with its token.
  final Uri _mirror;

  @override
  final int display;
  final int width;
  final int height;

  /// Returns null when no private screen is open for [phone].
  static Future<PrivatePhone?> find(AccessStore store, Phone phone) async {
    final address = store.privateScreens()[phone.id];
    final mirror = address == null ? null : Uri.tryParse(address);
    if (mirror == null) return null;
    try {
      final info = await _get(mirror, ['private', phone.id]);
      if (info case {
        'display': final int display,
        'width': final int width,
        'height': final int height,
      }) {
        return PrivatePhone._(
          phone,
          mirror,
          display,
          width: width,
          height: height,
        );
      }
    } on DeviceException {
      // The mirror has quit, or closed this screen.
    }
    return null;
  }

  static Future<Map<String, Object?>> _get(
    Uri mirror,
    List<String> path,
  ) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(mirror.replace(pathSegments: path));
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final body = await utf8.decodeStream(response);
      final json = jsonDecode(body) as Map<String, Object?>;
      if (response.statusCode == 200) return json;
      throw DeviceException('${json['error']}');
    } on IOException {
      throw DeviceException('The mirror is not running.');
    } on TimeoutException {
      throw DeviceException('The mirror did not answer.');
    } on FormatException {
      throw DeviceException('The mirror did not answer.');
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<Focus> focus() async => parseDisplayFocus(
    await shell(
      'dumpsys window displays | '
      "grep -E 'Display: mDisplayId=|mCurrentFocus|mFocusedApp'",
      allowFailure: true,
    ),
    display,
  );

  @override
  Future<({int width, int height})> screenSize() async =>
      (width: width, height: height);

  @override
  Future<Uint8List> screenshot() async => base64Decode(
    '${(await _get(_mirror, ['private', id, 'screenshot']))['png']}',
  );

  @override
  Future<List<UiElement>> elements() => throw DeviceException(
    'Android only lists the elements of the phone\'s own screen, and the user '
    'opened a private one. Take a screenshot and tap by x and y.',
  );

  @override
  Future<void> pressKey(String key) {
    final code = allowedKeys[key.toUpperCase().replaceFirst('KEYCODE_', '')];
    if (phoneKeys.contains(code)) {
      throw DeviceException(
        '$key would act on the phone itself, not on the private screen. Use '
        'launch_app to switch apps.',
      );
    }
    return super.pressKey(key);
  }
}
