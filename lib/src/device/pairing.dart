import 'dart:math';

import 'adb.dart';

/// Pairs phones through the QR code of Android's Wireless debugging.
///
/// The same code works for several phones, one after another, as long as
/// this object lives.
class QrPairing {
  QrPairing(this.adb) : name = 'hub-${_random(8)}', password = _random(10);

  final Adb adb;
  final String name;
  final String password;
  final _tried = <String>{};

  /// Text of the QR code that Android's own scanner expects.
  String get payload => 'WIFI:T:ADB;S:$name;P:$password;;';

  static String _random(int length) {
    const chars = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final random = Random.secure();
    return [
      for (var i = 0; i < length; i++) chars[random.nextInt(chars.length)],
    ].join();
  }

  /// Checks once for a phone that scanned the code and pairs it. Returns
  /// adb's error when pairing failed, and null otherwise.
  Future<String?> poll() async {
    String? error;
    final services = await adb.mdnsServices();
    for (final service in services) {
      if (!service.pairing || service.name != name) continue;
      if (!_tried.add(service.address)) continue;
      final output = await adb.pair(service.address, password);
      if (!output.contains('Successfully paired')) error = output;
    }
    return error;
  }

  /// Connects paired phones that adb has not picked up on its own.
  static Future<void> connectPaired(Adb adb) async {
    final serials = {for (final d in await adb.devices()) d.serial};
    for (final service in await adb.mdnsServices()) {
      if (service.pairing || serials.contains(service.address)) continue;
      if (serials.any((s) => s.startsWith('${service.name}.'))) continue;
      try {
        await adb.connect(service.address);
      } on DeviceException {
        // Out of reach or not paired with this computer.
      }
    }
  }
}
