import 'dart:convert';
import 'dart:io';

import 'package:hub_flutter/src/dev_server.dart';
import 'package:hub_flutter/src/landing_page.dart';
import 'package:hub_flutter/src/network.dart';
import 'package:test/test.dart';

void main() {
  group('DevServer', () {
    late DevServer server;
    late HttpClient client;
    late Directory temp;
    const token = 'secret-token';

    setUp(() async {
      temp = Directory.systemTemp.createTempSync('hub_test_');
      server = DevServer(
        host: '127.0.0.1',
        preferredPort: 0,
        projectName: 'my_app',
        token: token,
      );
      await server.start();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.stop();
      temp.deleteSync(recursive: true);
    });

    Future<(int, String)> get(String pathAndQuery) async {
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}$pathAndQuery'),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return (response.statusCode, body);
    }

    test('answers health checks without a token', () async {
      final (status, body) = await get('/health');
      expect(status, 200);
      expect(body, 'ok');
    });

    test('refuses requests without the session token', () async {
      expect((await get('/')).$1, 403);
      expect((await get('/?t=wrong')).$1, 403);
      expect((await get('/app.apk')).$1, 403);
    });

    test('serves the landing page and session info with the token', () async {
      final (status, page) = await get('/?t=$token');
      expect(status, 200);
      expect(page, contains('my_app'));

      final (_, session) = await get('/session?t=$token');
      final json = jsonDecode(session) as Map<String, Object?>;
      expect(json['project'], 'my_app');
      expect(json['ws'], 'ws://127.0.0.1:${server.port}/ws?t=$token');
      expect((jsonDecode(session) as Map)['session'], server.sessionId);
      expect(server.sessionId, isNot(token));
    });

    test('returns 404 until a build is ready, then serves the APK', () async {
      expect((await get('/app.apk?t=$token')).$1, 404);

      final apk = File('${temp.path}/app.apk')..writeAsStringSync('apk-bytes');
      server.apk = apk;
      final (status, body) = await get('/app.apk?t=$token');
      expect(status, 200);
      expect(body, 'apk-bytes');
    });

    test('pushes the current state to new WebSocket clients', () async {
      server.broadcast({'status': 'building'});
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:${server.port}/ws?t=$token',
      );
      final first = await socket.first;
      expect(jsonDecode(first as String), {'status': 'building'});
    });
  });

  test('session tokens are random and URL-safe', () {
    final tokens = List.generate(20, (_) => generateSessionToken());
    expect(tokens.toSet().length, tokens.length);
    for (final t in tokens) {
      expect(t, matches(RegExp(r'^[A-Za-z0-9_-]{22}$')));
    }
  });

  test('landing page escapes the project name', () {
    final html = renderLandingPage(projectName: '<b>x</b>', token: 'abc');
    expect(html, isNot(contains('<b>x</b>')));
    expect(html, contains('&lt;b&gt;x'));
  });
}
