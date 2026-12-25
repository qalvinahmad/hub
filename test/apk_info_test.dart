import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:hub_flutter/src/device/adb.dart';
import 'package:hub_flutter/src/device/apk_info.dart';
import 'package:hub_flutter/src/device/phone.dart';
import 'package:test/test.dart';

import 'fake_adb.dart';

List<int> _u32(int v) =>
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();
List<int> _u64(int v) =>
    (ByteData(8)..setUint64(0, v, Endian.little)).buffer.asUint8List();
List<int> _prefixed(List<int> bytes) => [..._u32(bytes.length), ...bytes];

/// A minimal signed APK: a signing block, a zip directory and its end.
List<int> _buildApk(Map<String, int> entries, List<int> certificate) {
  final signedData = [
    ..._prefixed([]), // digests
    ..._prefixed(_prefixed(certificate)),
    ..._prefixed([]), // attributes
  ];
  final signer = _prefixed(_prefixed(signedData));
  final pair = [..._u32(0x7109871a), ..._prefixed(signer)];
  final pairs = [..._u64(pair.length), ...pair];
  final size = pairs.length + 24;
  final block = [
    ..._u64(size),
    ...pairs,
    ..._u64(size),
    ...ascii.encode('APK Sig Block 42'),
  ];
  final directory = <int>[];
  for (final MapEntry(:key, :value) in entries.entries) {
    final header = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint32(20, value, Endian.little)
      ..setUint32(24, value * 2, Endian.little)
      ..setUint16(28, key.length, Endian.little);
    directory
      ..addAll(header.buffer.asUint8List())
      ..addAll(ascii.encode(key));
  }
  final end = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint32(12, directory.length, Endian.little)
    ..setUint32(16, block.length, Endian.little);
  return [...block, ...directory, ...end.buffer.asUint8List()];
}

const _dump = '''
Packages:
  Package [com.example.app] (abc123):
    userId=10099
    codePath=/data/app/x/com.example.app-1
    primaryCpuAbi=arm64-v8a
    secondaryCpuAbi=null
    versionCode=7 minSdk=24 targetSdk=36
    versionName=1.2.0
    flags=[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ]
    firstInstallTime=2026-12-20 10:00:00
    lastUpdateTime=2026-12-25 10:00:00
    requested permissions:
      android.permission.INTERNET
      android.permission.CAMERA
    install permissions:
      android.permission.INTERNET: granted=true
    User 0: ceDataInode=1 installed=true
      runtime permissions:
        android.permission.CAMERA: granted=false, flags=[ USER_SENSITIVE]
''';

void main() {
  late Directory temp;
  final certificate = utf8.encode('certificate');
  final apk = _buildApk({
    'classes.dex': 100,
    'lib/arm64-v8a/libflutter.so': 5000,
    'lib/arm64-v8a/libapp.so': 3000,
    'assets/flutter_assets/logo.png': 200,
  }, certificate);

  setUp(() => temp = Directory.systemTemp.createTempSync('hub_test_'));
  tearDown(() => temp.deleteSync(recursive: true));

  test('reads parts, ABIs and the signing certificate', () async {
    final file = File('${temp.path}/a.apk')..writeAsBytesSync(apk);
    final info = await ApkFile.read(file);
    expect(info.abis, ['arm64-v8a']);
    expect(info.parts, {
      'native arm64-v8a': 8000,
      'flutter assets': 200,
      'dex': 100,
    });
    expect(info.signers, ['${sha256.convert(certificate)}']);
    expect(info.sha256, '${sha256.convert(apk)}');
  });

  test('rejects files that are not an APK', () async {
    final file = File('${temp.path}/a.apk')
      ..writeAsBytesSync(List.filled(100, 1));
    await expectLater(ApkFile.read(file), throwsA(isA<DeviceException>()));
  });

  test('describes the installed app and spots the matching build', () async {
    final file = File('${temp.path}/a.apk')..writeAsBytesSync(apk);
    const path = '/data/app/x/com.example.app-1/base.apk';
    final adb = FakeAdb()
      ..on('dumpsys package', _dump)
      ..on('pm path', 'package:$path\n')
      ..on('sha256sum', '${sha256.convert(apk)}  $path\n')
      ..on(' pull ', AdbResult(1, const [], 'gone'));
    final phone = Phone(adb, serial: 'S', id: 'S', name: 'Phone');

    final info = await inspectApp(phone, 'com.example.app', localBuild: file);
    expect(info['versionName'], '1.2.0');
    expect(info['versionCode'], '7');
    expect(info['targetSdk'], '36');
    expect(info['abi'], 'arm64-v8a');
    expect(info['debuggable'], isTrue);
    expect(info['permissions'], {
      'android.permission.INTERNET': 'granted',
      'android.permission.CAMERA': 'not granted',
    });
    expect((info['localBuild'] as Map)['matchesInstalled'], isTrue);
    expect(adb.lines.where((l) => l.contains(' pull ')), isEmpty);

    adb.on('sha256sum', '${'0' * 64}  $path\n');
    final other = await inspectApp(phone, 'com.example.app', localBuild: file);
    expect((other['localBuild'] as Map)['matchesInstalled'], isFalse);
    expect(adb.lines.where((l) => l.contains(' pull ')), hasLength(1));
  });

  test('says when the app is not installed', () async {
    final phone = Phone(FakeAdb(), serial: 'S', id: 'S', name: 'Phone');
    await expectLater(
      inspectApp(phone, 'com.example.app'),
      throwsA(isA<DeviceException>()),
    );
  });
}
