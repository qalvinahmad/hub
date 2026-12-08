import 'dart:convert';
import 'dart:io';
import 'dart:math';

const _ignoredInterfaces = [
  'docker',
  'veth',
  'br-',
  'vmnet',
  'vboxnet',
  'utun',
  'tun',
  'tap',
  'lo',
];

/// Finds the IPv4 address of this computer on the local network, preferring
/// typical home and office ranges.
Future<String?> findLanAddress() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
  );

  final candidates = <InternetAddress>[];
  for (final interface in interfaces) {
    final name = interface.name.toLowerCase();
    if (_ignoredInterfaces.any((prefix) => name.startsWith(prefix))) continue;
    candidates.addAll(interface.addresses.where((a) => !a.isLinkLocal));
  }
  if (candidates.isEmpty) return null;

  int rank(InternetAddress address) {
    final value = address.address;
    if (value.startsWith('192.168.')) return 0;
    if (value.startsWith('10.')) return 1;
    if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(value)) return 2;
    return 3;
  }

  candidates.sort((a, b) => rank(a).compareTo(rank(b)));
  return candidates.first.address;
}

/// Random URL-safe token that guards a session.
String generateSessionToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return base64Url.encode(bytes).replaceAll('=', '');
}
