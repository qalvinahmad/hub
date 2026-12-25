import 'dart:io';

import 'package:hub_flutter/src/device/access.dart';
import 'package:hub_flutter/src/device/adb.dart';
import 'package:hub_flutter/src/device/pairing.dart';
import 'package:hub_flutter/src/device/phone.dart';
import 'package:hub_flutter/src/device/ui_tree.dart';
import 'package:test/test.dart';

import 'fake_adb.dart';

void main() {
  test('parses adb devices, including mDNS serials with a space', () {
    final devices = parseDevices('''
* daemon started successfully
List of devices attached
R5CT10ABCDE            device usb:1-1 product:a54x model:SM_A546E device:a54x transport_id:1
192.168.1.7:37121      device product:itel model:itel_A665L transport_id:2
adb-XYZ (2)._adb-tls-connect._tcp offline
0123456789             unauthorized usb:1-2
''');
    expect(devices.map((d) => d.connection), ['usb', 'wifi', 'wifi', 'usb']);
    expect(devices.map((d) => d.online), [true, true, false, false]);
    expect(devices.first.model, 'SM A546E');
    expect(devices[2].serial, 'adb-XYZ (2)._adb-tls-connect._tcp');
  });

  test('shellQuote keeps every value one word for a real shell', () async {
    for (final value in [
      'a b',
      "it's; echo injected",
      r'$(echo injected) `echo injected` && x | y > z',
      '"quoted" \\ *',
      '',
    ]) {
      final result = await Process.run('sh', [
        '-c',
        'printf %s ${shellQuote(value)}',
      ]);
      expect(result.stdout, value);
    }
  }, testOn: '!windows');

  test('refuses package names that could carry shell syntax', () {
    expect(checkPackageName('com.example.app_2'), 'com.example.app_2');
    for (final bad in ['com.a;id', 'com.a b', 'app', r'com.$(id)', '-r.a']) {
      expect(() => checkPackageName(bad), throwsA(isA<DeviceException>()));
    }
  });

  group('Phone', () {
    late FakeAdb adb;
    late Phone phone;

    setUp(() {
      adb = FakeAdb();
      phone = Phone(adb, serial: 'S1', id: 'S1', name: 'Phone');
    });

    test('types text quoted, and never sends the %s space escape', () async {
      await phone.typeText("it's 100%s; ok");
      expect(adb.lines, [
        r"-s S1 shell input text 'it'\''s 100%'",
        "-s S1 shell input text 's; ok'",
      ]);
      expect(() => phone.typeText('é'), throwsA(isA<DeviceException>()));
    });

    test('only presses known keys', () async {
      await phone.pressKey('back');
      expect(adb.lines.single, '-s S1 shell input keyevent 4');
      expect(() => phone.pressKey('POWER'), throwsA(isA<DeviceException>()));
      expect(() => phone.pressKey('4; id'), throwsA(isA<DeviceException>()));
    });

    test('explains a blocked touch', () {
      adb.on(
        'input tap',
        'java.lang.SecurityException: Injecting input events requires '
            'INJECT_EVENTS permission',
      );
      expect(
        phone.tap(1, 2),
        throwsA(
          isA<DeviceException>().having(
            (e) => e.message,
            'message',
            contains('Security settings'),
          ),
        ),
      );
    });
  });

  test('explains common install failures', () {
    expect(
      explainInstallFailure(
        'adb: failed to install a.apk: Failure '
        '[INSTALL_FAILED_UPDATE_INCOMPATIBLE: signatures do not match]',
      ),
      contains('signed with a different key'),
    );
  });

  test('lists a phone once when it is on USB and Wi-Fi', () async {
    final adb = FakeAdb()
      ..addPhone('10.0.0.5:40', id: 'R5C', maker: 'samsung', model: 'SM-A546E')
      ..addPhone('R5C', id: 'R5C', maker: 'samsung', model: 'SM-A546E')
      ..addPhone('9X', id: '9X', maker: 'ITEL', model: 'itel A665L');
    final phones = await findPhones(Adb(adb));
    expect(
      phones.map((p) => p.name),
      unorderedEquals(['Samsung SM-A546E', 'itel A665L']),
    );
    expect(phones.map((p) => p.connection), everyElement('usb'));
  });

  group('parseFocus', () {
    test('reads the focused app', () {
      final focus = parseFocus(
        'mCurrentFocus=Window{1 u0 com.a.b/com.a.b.Main}\n'
        'mFocusedApp=ActivityRecord{2 u0 com.a.b/.Main t1}',
      );
      expect(focus.package, 'com.a.b');
    });

    test('does not take the app behind the notification shade', () {
      final focus = parseFocus(
        'mCurrentFocus=Window{1 u0 NotificationShade}\n'
        'mFocusedApp=ActivityRecord{2 u0 com.a.b/.Main t1}',
      );
      expect(focus.package, isNull);
      expect(focus.window, 'NotificationShade');
    });

    test('counts a drop-down menu as its app', () {
      final focus = parseFocus(
        'mCurrentFocus=Window{1 u0 PopupWindow:1ab}\n'
        'mFocusedApp=ActivityRecord{2 u0 com.a.b/.Main t1}',
      );
      expect(focus.package, 'com.a.b');
    });
  });

  group('UI tree', () {
    final elements = parseUiTree('''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node text="" class="android.widget.FrameLayout" package="com.a" content-desc="" bounds="[0,0][1080,2400]">
    <node text="" class="android.view.View" package="com.a" content-desc="Login to continue" clickable="false" bounds="[0,100][1080,200]" />
    <node text="" class="android.widget.Button" package="com.a" content-desc="Login" clickable="true" enabled="true" bounds="[40,300][1040,420]" />
    <node text="hunter2" class="android.widget.EditText" package="com.a" password="true" clickable="true" bounds="[40,500][1040,620]" />
    <node text="gone" class="android.view.View" package="com.a" bounds="[0,0][0,0]" />
  </node>
</hierarchy>''');

    test('keeps useful visible elements and hides passwords', () {
      expect(elements, hasLength(3));
      expect(elements.last.toJson()['text'], '[hidden]');
    });

    test('prefers an exact match', () {
      final match = findElements(elements, text: 'login').first;
      expect((match.x, match.y), (540, 360));
    });
  });

  test('pairs each phone that scans the QR code once', () async {
    final adb = FakeAdb()..on('pair ', 'Successfully paired to 10.0.0.7:4100');
    final pairing = QrPairing(Adb(adb));
    expect(pairing.payload, matches(r'^WIFI:T:ADB;S:hub-\w{8};P:\w{10};;$'));
    adb.on(
      'mdns services',
      'List of discovered mdns services\n'
          '${pairing.name}\t_adb-tls-pairing._tcp\t10.0.0.7:4100\n'
          'studio-other\t_adb-tls-pairing._tcp\t10.0.0.9:4100\n'
          'adb-R5C-x\t_adb-tls-connect._tcp\t10.0.0.7:4200\n',
    );
    expect(await pairing.poll(), isNull);
    expect(await pairing.poll(), isNull);
    expect(adb.lines.where((l) => l.startsWith('pair ')), [
      'pair 10.0.0.7:4100 ${pairing.password}',
    ]);

    await QrPairing.connectPaired(Adb(adb));
    expect(adb.lines, contains('connect 10.0.0.7:4200'));
  });

  group('AccessStore', () {
    late Directory temp;
    late AccessStore store;
    final phone = Phone(FakeAdb(), serial: '1:2', id: 'R5C', name: 'Samsung');

    setUp(() {
      temp = Directory.systemTemp.createTempSync('hub_test_');
      store = AccessStore(Directory('${temp.path}/hub'));
    });
    tearDown(() => temp.deleteSync(recursive: true));

    test('approves nothing by default, and can take it back', () {
      expect(store.isApproved(phone), isFalse);
      store.approve(phone);
      expect(AccessStore(store.directory).isApproved(phone), isTrue);
      store.revoke(phone.id);
      expect(store.isApproved(phone), isFalse);
    });

    test('a damaged file approves nothing', () {
      store.approve(phone);
      File('${store.directory.path}/devices.json').writeAsStringSync('[1]');
      expect(store.isApproved(phone), isFalse);
    });

    test('stop reaches other processes, and activity fades', () {
      final other = AccessStore(store.directory);
      store.stop();
      expect(other.stopped, isTrue);
      other.resume();
      expect(store.stopped, isFalse);

      store.recordActivity(phone, 'tap');
      expect(other.recentActivity()?.action, 'tap');
      expect(
        other.recentActivity(within: const Duration(milliseconds: -1)),
        isNull,
      );
    });
  });
}
