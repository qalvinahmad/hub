import 'dart:convert';
import 'dart:io';

import 'package:hub_flutter/src/device/access.dart';
import 'package:hub_flutter/src/device/adb.dart';
import 'package:hub_flutter/src/device/phone.dart';
import 'package:hub_flutter/src/device/private_screen.dart';
import 'package:hub_flutter/src/device/scrcpy.dart';
import 'package:hub_flutter/src/mirror/mirror_server.dart';
import 'package:test/test.dart';

import 'fake_adb.dart';
import 'fake_scrcpy.dart';

void main() {
  test('shapes the private screen like the phone', () {
    expect(
      parseDisplayShape('Physical size: 720x1612\nPhysical density: 320\n'),
      (width: 560, height: 1280, dpi: 254),
    );
    expect(
      parseDisplayShape(
        'Physical size: 1080x2400\nOverride size: 540x1200\n'
        'Physical density: 420\nOverride density: 210\n',
      ),
      (width: 528, height: 1200, dpi: 210),
    );
  });

  test('reads app names from scrcpy', () {
    expect(
      parseAppList(
        '[server] INFO: Processing Android apps...\n'
        '[server] List of apps:\n'
        ' * Settings                       com.android.settings\n'
        ' - A very long name that fills the column\n'
        '                                   org.example.long_name\n',
      ),
      [
        (
          name: 'A very long name that fills the column',
          package: 'org.example.long_name',
        ),
        (name: 'Settings', package: 'com.android.settings'),
      ],
    );
  });

  test('reads the focus of one display only', () {
    const dump =
        '  Display: mDisplayId=0 (organized)\n'
        '  mCurrentFocus=Window{1 u0 com.bank/com.bank.Main}\n'
        '  Display: mDisplayId=7\n'
        '  mCurrentFocus=Window{2 u0 com.example.app/com.example.app.Main}\n';
    expect(parseDisplayFocus(dump, 7).package, 'com.example.app');
    expect(parseDisplayFocus(dump, 0).package, 'com.bank');
    expect(parseDisplayFocus(dump, 70).package, isNull);
  });

  test('a private screen ignores keys that act on the whole phone', () {
    final home = {'type': 'key', 'code': 3};
    expect(inputMessage(home), isNotNull);
    expect(inputMessage(home, private: true), isNull);
    expect(inputMessage({'type': 'key', 'code': 4}, private: true), isNotNull);
    final open = {'type': 'open', 'package': 'a.b'};
    expect(inputMessage(open), isNull);
    expect(inputMessage(open, private: true), [16, 3, 0x61, 0x2e, 0x62]);
    expect(
      inputMessage({'type': 'open', 'package': '+a.b;x'}, private: true),
      isNull,
    );
  });

  group('with a mirror', () {
    late Directory temp;
    late FakeAdb adb;
    late FakeScrcpy scrcpy;
    late AccessStore store;
    late MirrorServer server;
    late Phone phone;

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('hub_test_');
      store = AccessStore(Directory('${temp.path}/hub'));
      adb = FakeAdb()..addPhone('S1', id: 'S1', maker: 'itel', model: 'A665L');
      scrcpy = await FakeScrcpy.start(adb);
      phone = (await findPhones(Adb(adb))).single;
      store.approve(phone);
      server = MirrorServer(
        adb: Adb(adb),
        store: store,
        screenServer: File('${temp.path}/server')..writeAsStringSync('x'),
      );
      await server.start(port: 0);
    });
    tearDown(() async {
      await server.stop();
      await scrcpy.close();
      temp.deleteSync(recursive: true);
    });

    /// Plays the page: answers snapshots with [png].
    Future<WebSocket> open({List<int> png = const [1, 2]}) async {
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${server.port}/screen/S1'
        '?t=${server.token}&private=1&fps=45',
      );
      addTearDown(socket.close);
      socket.listen((message) {
        if (message == '{"type":"snapshot"}') {
          socket.add(
            jsonEncode({'type': 'snapshot', 'png': base64Encode(png)}),
          );
        }
      });
      await eventually(
        () async => (await PrivatePhone.find(store, phone))?.width == 560,
      );
      return socket;
    }

    test('sends agents to the private screen and never to the phone', () async {
      expect(await PrivatePhone.find(store, phone), isNull);
      final socket = await open();
      final start = adb.lines.singleWhere((l) => l.contains('app_process'));
      expect(start, contains('new_display=560x1280/254 '));
      expect(start, contains('max_fps=45 '));

      final private = (await PrivatePhone.find(store, phone))!;
      expect(private.display, 7);
      expect(await private.screenSize(), (width: 560, height: 1280));
      expect(await private.screenshot(), [1, 2]);

      adb.calls.clear();
      adb.on('query-activities', '  com.example.app/.Main\n');
      await private.tap(5, 6);
      await private.typeText('hi');
      await private.launch('com.example.app');
      expect(
        adb.lines.where((l) => l.contains('input') || l.contains('am start')),
        [
          contains('input -d 7 tap 5 6'),
          contains("input -d 7 text 'hi'"),
          contains('am start --display 7 '),
        ],
      );
      expect(() => private.pressKey('HOME'), throwsA(isA<DeviceException>()));
      expect(() => private.elements(), throwsA(isA<DeviceException>()));

      await socket.close();
      await eventually(() => store.privateScreens().isEmpty);
      expect(await PrivatePhone.find(store, phone), isNull);
    });

    test('says so while the private screen is empty', () async {
      await open(png: []);
      final private = (await PrivatePhone.find(store, phone))!;
      await expectLater(
        private.screenshot(),
        throwsA(
          isA<DeviceException>().having((e) => '$e', 'text', contains('empty')),
        ),
      );
    });

    Future<(int, Map<String, Object?>)> drop(
      String name, {
      String? token,
      String? origin,
    }) async {
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.postUrl(
        Uri.http('127.0.0.1:${server.port}', '/files/S1', {
          't': token ?? server.token,
          'name': name,
        }),
      );
      if (origin != null) request.headers.set('origin', origin);
      request.add([1, 2, 3]);
      final response = await request.close();
      final body = await utf8.decodeStream(response);
      return (
        response.statusCode,
        response.statusCode == 403
            ? const <String, Object?>{}
            : jsonDecode(body) as Map<String, Object?>,
      );
    }

    test('installs dropped APKs and copies other files', () async {
      adb.on(' install ', 'Success\n');
      final (code, done) = await drop('My App.APK');
      expect((code, done['message']), (200, 'My App.APK installed'));
      expect(adb.lines.last, contains('install -r '));

      await open();
      adb
        ..on("[ -e '/sdcard/Download/it", 'free\n')
        ..on("[ -e '/sdcard/Download/it'\\''s.jpg' ]", 'taken\n');
      final (status, body) = await drop("../../it's.jpg");
      expect(
        (status, body['message']),
        (200, "it's (2).jpg saved in Download"),
      );
      expect(adb.lines.last, endsWith("/file /sdcard/Download/it's (2).jpg"));
      await eventually(
        () => containsBytes(
          scrcpy.control.toBytes(),
          ControlMessage.scanFile("/sdcard/Download/it's (2).jpg"),
        ),
      );
    });

    test('explains a refused install', () async {
      adb.on(
        ' install ',
        AdbResult(1, const [], 'Failure [INSTALL_FAILED_VERSION_DOWNGRADE]'),
      );
      final (status, body) = await drop('a.apk');
      expect(status, 409);
      expect(body['error'], contains('newer version'));
    });

    test('takes files only from its own page and approved phones', () async {
      expect((await drop('a.apk', token: 'x')).$1, 403);
      expect((await drop('a.apk', origin: 'http://evil.example')).$1, 403);
      store.revoke('S1');
      expect((await drop('a.apk')).$1, 409);
      expect(adb.lines.where((l) => l.contains('install')), isEmpty);
    });
  });
}
