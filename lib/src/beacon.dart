import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// UDP port the hub Android app listens on.
const beaconPort = 8788;

/// Tells the hub Android app that `hub run` is active, so it can open its
/// scanner by itself.
///
/// Everyone on the network can read this. It must never hold the session
/// token: getting a build still needs the QR code.
class Beacon {
  Beacon({
    required this.session,
    required this.project,
    required this.host,
    String? computer,
    this.port = beaconPort,
    this.interval = const Duration(seconds: 2),
  }) : computer =
           computer ??
           Platform.localHostname.replaceFirst(RegExp(r'\.local$'), '');

  final String session;
  final String project;
  final String computer;

  /// Address of this computer on the local network.
  final String host;
  final int port;
  final Duration interval;

  RawDatagramSocket? _socket;
  Timer? _timer;

  String get message => jsonEncode({
    'app': 'hub',
    'session': session,
    'project': project,
    'computer': computer,
  });

  /// Failing is fine: the QR code works without the announcement.
  Future<void> start() async {
    try {
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket
        ..broadcastEnabled = true
        ..listen((_) {}, onError: (Object _) {});
      _socket = socket;
    } on SocketException {
      return;
    }
    _send();
    _timer = Timer.periodic(interval, (_) => _send());
  }

  void _send() {
    final data = utf8.encode(message);
    for (final address in broadcastAddresses(host)) {
      try {
        _socket?.send(data, address, port);
      } on SocketException {
        // Offline for a moment, or the network refuses broadcasts.
      }
    }
  }

  void stop() {
    _timer?.cancel();
    _socket?.close();
    _socket = null;
  }
}

/// Where to announce. With a VPN, 255.255.255.255 can leave through the wrong
/// adapter, so the usual /24 broadcast address of [host] is tried as well.
List<InternetAddress> broadcastAddresses(String host) {
  final address = InternetAddress.tryParse(host);
  if (address == null || address.type != InternetAddressType.IPv4) {
    return [InternetAddress('255.255.255.255')];
  }
  if (address.isLoopback) return [address];
  final b = address.rawAddress;
  return [
    InternetAddress('255.255.255.255'),
    InternetAddress('${b[0]}.${b[1]}.${b[2]}.255'),
  ];
}
