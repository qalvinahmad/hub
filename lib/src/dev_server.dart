import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'landing_page.dart';
import 'network.dart';
import 'version.dart';

/// HTTP + WebSocket server that hands the latest build to phones on the
/// same network.
///
/// Every route except `/health` needs the session token as `?t=`, so only
/// someone who scanned the QR code can download the app.
class DevServer {
  DevServer({
    required this.host,
    required this.preferredPort,
    required this.projectName,
    required this.token,
    String? sessionId,
  }) : sessionId = sessionId ?? generateSessionToken();

  final String host;
  final int preferredPort;
  final String projectName;
  final String token;

  /// Names this run in the announcement and in `/session`. Not a secret.
  final String sessionId;

  HttpServer? _server;
  final _clients = <WebSocketChannel>{};
  Map<String, Object?> _state = {'status': 'idle'};
  File? _apk;

  int get port => _server?.port ?? preferredPort;

  /// The page a phone opens after scanning the QR code.
  String get pageUrl => 'http://$host:$port/?t=$token';

  set apk(File? file) => _apk = file;

  Future<void> start() async {
    const attempts = 10;
    for (var i = 0; i < attempts; i++) {
      try {
        _server = await shelf_io.serve(
          _handle,
          InternetAddress.anyIPv4,
          preferredPort + i,
        );
        return;
      } on SocketException {
        if (i == attempts - 1) rethrow;
      }
    }
  }

  /// Sends a new state to every connected phone and remembers it for phones
  /// that connect later.
  void broadcast(Map<String, Object?> state) {
    _state = state;
    final message = jsonEncode(state);
    for (final client in _clients) {
      client.sink.add(message);
    }
  }

  Future<void> stop() async {
    for (final client in _clients.toList()) {
      await client.sink.close();
    }
    _clients.clear();
    await _server?.close(force: true);
  }

  late final Handler _socketHandler = webSocketHandler((
    WebSocketChannel socket,
    String? _,
  ) {
    _clients.add(socket);
    socket.sink.add(jsonEncode(_state));
    socket.stream.listen(
      (_) {},
      onDone: () => _clients.remove(socket),
      onError: (Object _) => _clients.remove(socket),
    );
  });

  FutureOr<Response> _handle(Request request) {
    final path = request.url.path;
    if (path == 'health') return Response.ok('ok');

    if (request.url.queryParameters['t'] != token) {
      return Response.forbidden(
        'This session needs a valid token. Scan the QR code shown by `hub run`.',
      );
    }

    switch (path) {
      case '':
        return Response.ok(
          renderLandingPage(projectName: projectName, token: token),
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      case 'session':
        return Response.ok(
          jsonEncode({
            'hub': hubVersion,
            'session': sessionId,
            'project': projectName,
            'state': _state,
            'ws': 'ws://$host:$port/ws?t=$token',
          }),
          headers: {'content-type': 'application/json'},
        );
      case 'ws':
        return _socketHandler(request);
      case 'app.apk':
        final apk = _apk;
        if (apk == null || !apk.existsSync()) {
          return Response.notFound('No build is ready yet.');
        }
        return Response.ok(
          apk.openRead(),
          headers: {
            'content-type': 'application/vnd.android.package-archive',
            'content-length': '${apk.lengthSync()}',
            'content-disposition': 'attachment; filename="$projectName.apk"',
            'cache-control': 'no-store',
          },
        );
      default:
        return Response.notFound('Not found');
    }
  }
}
