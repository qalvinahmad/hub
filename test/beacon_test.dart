import 'dart:convert';
import 'dart:io';

import 'package:hub_flutter/src/beacon.dart';
import 'package:test/test.dart';

void main() {
  test('announces what the Android app reads, without a token', () async {
    final receiver = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(receiver.close);
    final beacon = Beacon(
      session: 'abc',
      project: 'my_app',
      computer: 'mac',
      host: '127.0.0.1',
      port: receiver.port,
    );
    addTearDown(beacon.stop);
    await beacon.start();
    final packet = await receiver
        .map((_) => receiver.receive())
        .firstWhere((d) => d != null)
        .timeout(const Duration(seconds: 5));
    // The keys Discovery.kt in hub-android reads.
    expect(jsonDecode(utf8.decode(packet!.data)), {
      'app': 'hub',
      'session': 'abc',
      'project': 'my_app',
      'computer': 'mac',
    });
  });

  test('also uses the broadcast address of the local network', () {
    expect(broadcastAddresses('192.168.1.10').map((a) => a.address), [
      '255.255.255.255',
      '192.168.1.255',
    ]);
  });
}
