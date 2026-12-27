import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:hub_flutter/src/device/access.dart';
import 'package:hub_flutter/src/device/adb.dart';
import 'package:hub_flutter/src/device/scrcpy.dart';
import 'package:hub_flutter/src/mirror/mirror_server.dart';
import 'package:test/test.dart';

import 'fake_adb.dart';

void main() {
  // Expected bytes come from scrcpy's own test_control_msg_serialize.c.
  group('ControlMessage', () {
    test('touch', () {
      expect(ControlMessage.touch(0, 100, 200, 1080, 1920), [
        2, 0, // down
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe, // generic finger
        0, 0, 0, 0x64, 0, 0, 0, 0xc8, // 100 200
        0x04, 0x38, 0x07, 0x80, // 1080 1920
        0xff, 0xff, // pressure
        0, 0, 0, 0, 0, 0, 0, 0, // buttons
      ]);
    });

    test('scroll', () {
      expect(ControlMessage.scroll(260, 1026, 1080, 1920, 16, -16), [
        3, 0, 0, 1, 4, 0, 0, 4, 2, 0x04, 0x38, 0x07, 0x80, //
        0x7f, 0xff, 0x80, 0x00, 0, 0, 0, 0,
      ]);
    });

    test('key press and release', () {
      expect(ControlMessage.key(66, metaState: 0x41), [
        0, 0, 0, 0, 0, 0x42, 0, 0, 0, 0, 0, 0, 0, 0x41, //
        0, 1, 0, 0, 0, 0x42, 0, 0, 0, 0, 0, 0, 0, 0x41,
      ]);
    });

    test('types ASCII and pastes everything else', () {
      expect(ControlMessage.text('hi'), [1, 0, 0, 0, 2, 0x68, 0x69]);
      expect(ControlMessage.text('é'), [
        9, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0xc3, 0xa9, //
      ]);
    });
  });

  test('ignores malformed input from the page', () {
    expect(inputMessage({'type': 'touch', 'action': 9}), isNull);
    expect(inputMessage({'type': 'key', 'code': -1}), isNull);
    expect(inputMessage({'type': 'text', 'text': ''}), isNull);
    expect(inputMessage({'type': 'key', 'code': 4}), isNotNull);
  });

  test('splits the video stream at any chunk size', () async {
    final stream = [
      ...ascii.encode('h264'),
      0x80, 0, 0, 0, 0, 0, 2, 0, 0, 0, 4, 0, // 512x1024
      0x40, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 7, 8, // config
      0x20, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 1, 9, // key frame
    ];
    for (final size in [1, 5, 100]) {
      final packets = await readVideoPackets(
        Stream.fromIterable([
          for (var i = 0; i < stream.length; i += size)
            stream.sublist(i, (i + size).clamp(0, stream.length)),
        ]),
      ).toList();
      expect(packets, hasLength(3));
      expect((packets[0].width, packets[0].height), (512, 1024));
      expect(packets[1].isConfig, isTrue);
      expect(packets[2].isKeyFrame, isTrue);
      expect(packets[2].bytes.last, 9);
    }
  });

  group('with a temporary folder', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('hub_test_'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('uses the scrcpy server only when its hash matches', () async {
      final body = utf8.encode('server');
      final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var downloads = 0;
      host.listen((request) {
        downloads++;
        request.response
          ..add(body)
          ..close();
      });
      addTearDown(() => host.close(force: true));
      final url = Uri.parse('http://127.0.0.1:${host.port}/');

      await expectLater(
        scrcpyServer(temp, environment: {}, url: url),
        throwsA(isA<DeviceException>()),
      );
      expect(temp.listSync(), isEmpty);

      for (var i = 0; i < 2; i++) {
        final file = await scrcpyServer(
          temp,
          environment: {},
          url: url,
          expectedSha256: '${sha256.convert(body)}',
        );
        expect(file.readAsBytesSync(), body);
      }
      expect(downloads, 2, reason: 'the second good call uses the cache');
    });

    group('MirrorServer', () {
      late AccessStore store;
      late MirrorServer server;

      setUp(() async {
        store = AccessStore(Directory('${temp.path}/hub'));
        final adb = FakeAdb()
          ..addPhone('S1', id: 'S1', maker: 'samsung', model: 'SM-A546E');
        server = MirrorServer(adb: Adb(adb), store: store);
        await server.start(port: 0);
      });
      tearDown(() => server.stop());

      Future<int> status(String query, {String? host, String? origin}) async {
        final client = HttpClient();
        final request = await client.getUrl(
          Uri.parse('http://127.0.0.1:${server.port}/$query'),
        );
        if (host != null) request.headers.set('host', host);
        if (origin != null) request.headers.set('origin', origin);
        final response = await request.close();
        await response.drain<void>();
        client.close();
        return response.statusCode;
      }

      test('needs the token and refuses other sites', () async {
        final good = '?t=${server.token}';
        expect(await status(good), 200);
        expect(await status(''), 403);
        expect(await status('?t=wrong'), 403);
        expect(await status(good, host: 'evil.example'), 403);
        expect(await status(good, origin: 'http://evil.example'), 403);
        expect(await status('state?t=wrong'), 403);
      });

      test('shows phones and passes the stop button on', () async {
        final socket = await WebSocket.connect(
          'ws://127.0.0.1:${server.port}/state?t=${server.token}',
        );
        addTearDown(socket.close);
        final states = socket
            .map((m) => jsonDecode(m as String) as Map<String, Object?>)
            .asBroadcastStream();
        final first = await states.first;
        expect((first['phones'] as List).single, {
          'id': 'S1',
          'name': 'Samsung SM-A546E',
          'android': '14',
          'connection': 'USB',
          'approved': false,
          'private': true,
        });
        final next = states.firstWhere((s) => s['stopped'] == true);
        socket.add('{"type":"stop"}');
        await next;
        expect(store.stopped, isTrue);
      });

      test('shows no screen of a phone that is not approved', () async {
        final socket = await WebSocket.connect(
          'ws://127.0.0.1:${server.port}/screen/S1?t=${server.token}',
        );
        final message = await socket.first;
        expect(message, isNot(isA<Uint8List>()));
        expect(message, contains('not approved'));
      });
    });
  });
}
