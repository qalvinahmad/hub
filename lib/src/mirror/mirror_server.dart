import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../device/access.dart';
import '../device/adb.dart';
import '../device/captures.dart';
import '../device/pairing.dart';
import '../device/phone.dart';
import '../device/scrcpy.dart';
import '../network.dart';
import 'mirror_page.dart';

/// The phone's own screen, or a private one that only the computer shows.
typedef _Screen = ({String id, bool private});

/// Shows the screens of approved phones in a browser on this computer.
///
/// Listens on the loopback address only. Every request needs the session
/// token, and the Host and Origin checks keep other websites out.
class MirrorServer {
  MirrorServer({
    required this.adb,
    required this.store,
    this.maxFps = 120,
    this.screenServer,
    String? token,
  }) : token = token ?? generateSessionToken();

  final Adb adb;
  final AccessStore store;
  final String token;

  /// Highest frame rate the page may choose.
  final int maxFps;

  /// Replaces the downloaded scrcpy server in tests.
  final File? screenServer;

  Future<File> _scrcpy() async =>
      screenServer ?? await scrcpyServer(store.directory);

  HttpServer? _server;
  Timer? _timer;
  var _polling = false;
  var _phones = <Phone>[];
  final _watchers = <WebSocketChannel>{};
  final _sessions = <_Screen, Future<ScreenSession>>{};
  final _viewers = <_Screen, Set<WebSocketChannel>>{};
  final _snapshots = <_Screen, Completer<Uint8List>>{};
  final _apps = <String, Future<List<AppEntry>>>{};
  String? _lastState;

  int get port => _server!.port;
  String get url => 'http://127.0.0.1:$port/?t=$token';

  Future<void> start({int port = 8790}) async {
    for (var i = 0; ; i++) {
      try {
        _server = await shelf_io.serve(
          _handle,
          InternetAddress.loopbackIPv4,
          port == 0 ? 0 : port + i,
        );
        break;
      } on SocketException {
        if (i == 9) rethrow;
      }
    }
    await _poll();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
  }

  Future<void> stop() async {
    _timer?.cancel();
    for (final MapEntry(key: screen, value: session)
        in _sessions.entries.toList()) {
      if (screen.private) store.setPrivateScreen(screen.id, null);
      try {
        await (await session).close();
      } on DeviceException {
        // It never opened.
      }
    }
    for (final watcher in _watchers.toList()) {
      await watcher.sink.close();
    }
    await _server?.close(force: true);
  }

  var _ticks = 0;

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      // Phones change rarely; the stop switch and agent activity do not wait.
      if (_ticks++ % 3 == 0) {
        await QrPairing.connectPaired(adb);
        _phones = await findPhones(adb);
      }
    } on DeviceException {
      _phones = [];
    } finally {
      _polling = false;
    }
    _publish();
  }

  void _publish() {
    final activity = store.recentActivity();
    final approved = store.approved();
    final state = jsonEncode({
      'stopped': store.stopped,
      'maxFps': maxFps,
      'agent': activity == null
          ? null
          : {'device': activity.device, 'action': activity.action},
      'phones': [
        for (final phone in _phones)
          {
            'id': phone.id,
            'name': phone.name,
            'android': phone.androidVersion,
            'connection': switch (phone.connection) {
              'usb' => 'USB',
              'wifi' => 'Wi-Fi',
              _ => 'emulator',
            },
            'approved': approved.containsKey(phone.id),
            'private': phone.sdk >= 29,
          },
      ],
    });
    // A revoked phone goes dark right away.
    for (final screen in _sessions.keys.toList()) {
      if (!approved.containsKey(screen.id)) _closeSession(screen);
    }
    if (state == _lastState) return;
    _lastState = state;
    for (final watcher in _watchers) {
      watcher.sink.add(state);
    }
  }

  void _closeSession(_Screen screen) {
    final session = _sessions.remove(screen);
    if (screen.private) {
      store.setPrivateScreen(screen.id, null);
      _apps.remove(screen.id)?.ignore();
    }
    session?.then((s) => s.close(), onError: (Object _) {});
  }

  FutureOr<Response> _handle(Request request) {
    final hosts = {'127.0.0.1:$port', 'localhost:$port'};
    final origin = request.headers['origin'];
    if (!hosts.contains(request.headers['host']) ||
        (origin != null && !hosts.contains(Uri.tryParse(origin)?.authority)) ||
        request.url.queryParameters['t'] != token) {
      return Response.forbidden('Open the address shown by `hub mirror`.');
    }
    final segments = request.url.pathSegments;
    if (request.method == 'POST') {
      return switch (segments) {
        ['files', final id] => _receive(request, id),
        _ => Response.notFound('Not found'),
      };
    }
    return switch (segments) {
      [] => Response.ok(
        mirrorPage,
        headers: {
          'content-type': 'text/html; charset=utf-8',
          'cache-control': 'no-store',
          'referrer-policy': 'no-referrer',
          'x-frame-options': 'DENY',
        },
      ),
      ['state'] => webSocketHandler(_watch)(request),
      ['screen', final id] => webSocketHandler(
        (WebSocketChannel socket, String? _) => _view(socket, (
          id: id,
          private: request.url.queryParameters['private'] == '1',
        ), int.tryParse(request.url.queryParameters['fps'] ?? '') ?? 30),
      )(request),
      ['apps', final id] => _answer(id, (phone) async {
        final apps = _apps[id] ??= () async {
          return listApps(phone, await _scrcpy());
        }();
        try {
          return [
            for (final app in await apps)
              {'name': app.name, 'package': app.package},
          ];
        } on Object {
          _apps.remove(id)?.ignore();
          rethrow;
        }
      }),
      ['private', final id] => _answer(id, (_) => _describePrivate(id)),
      ['private', final id, 'screenshot'] => _answer(
        id,
        (_) async => {'png': base64Encode(await _snapshot(id))},
      ),
      _ => Response.notFound('Not found'),
    };
  }

  void _watch(WebSocketChannel socket, String? _) {
    _watchers.add(socket);
    if (_lastState case final state?) socket.sink.add(state);
    socket.stream.listen(
      (message) {
        switch (_decode(message)?['type']) {
          case 'stop':
            store.stop();
          case 'resume':
            store.resume();
        }
        _publish();
      },
      onDone: () => _watchers.remove(socket),
      onError: (Object _) => _watchers.remove(socket),
    );
  }

  /// Runs [answer] for an approved phone and returns its result as JSON.
  Future<Response> _answer(
    String id,
    Future<Object?> Function(Phone phone) answer,
  ) async {
    const headers = {'content-type': 'application/json; charset=utf-8'};
    try {
      final phone = _phones.where((p) => p.id == id).firstOrNull;
      if (phone == null) throw DeviceException('The phone is not connected.');
      if (!store.isApproved(phone)) {
        throw DeviceException('This phone is not approved.');
      }
      return Response.ok(jsonEncode(await answer(phone)), headers: headers);
    } on DeviceException catch (e) {
      return Response(
        409,
        body: jsonEncode({'error': e.message}),
        headers: headers,
      );
    }
  }

  /// Installs an APK, or copies any other file to the phone's Download folder.
  Future<Response> _receive(Request request, String id) =>
      _answer(id, (phone) async {
        final name = plainFileName(request.url.queryParameters['name'] ?? '');
        final temp = Directory.systemTemp.createTempSync('hub_drop_');
        try {
          final isApk = name.toLowerCase().endsWith('.apk');
          final file = File('${temp.path}/${isApk ? 'app.apk' : 'file'}');
          try {
            final output = file.openWrite();
            try {
              await output.addStream(request.read());
            } finally {
              await output.close();
            }
          } on IOException catch (e) {
            throw DeviceException('Could not read $name: $e');
          }
          if (isApk) {
            await phone.install(file.path);
            _apps.remove(id)?.ignore();
            return {'message': '$name installed'};
          }
          final path = await phone.push(file, name);
          for (final MapEntry(key: screen, value: session)
              in _sessions.entries.toList()) {
            if (screen.id != id) continue;
            try {
              (await session).send(ControlMessage.scanFile(path));
              break;
            } on DeviceException {
              // The gallery finds the file later by itself.
            }
          }
          return {'message': '${path.split('/').last} saved in Download'};
        } finally {
          temp.deleteSync(recursive: true);
        }
      });

  Future<ScreenSession> _privateSession(String id) async {
    final session = _sessions[(id: id, private: true)];
    if (session == null) throw DeviceException('No private screen is open.');
    return session;
  }

  Future<Map<String, Object?>> _describePrivate(String id) async {
    final session = await _privateSession(id);
    return {
      'display': session.display,
      'width': session.session?.width ?? 0,
      'height': session.session?.height ?? 0,
    };
  }

  /// Asks the page for its current picture: only the page decodes the video.
  Future<Uint8List> _snapshot(String id) async {
    await _privateSession(id);
    final screen = (id: id, private: true);
    final viewer = _viewers[screen]?.lastOrNull;
    if (viewer == null) throw DeviceException('No private screen is open.');
    final pending = _snapshots[screen] ??= Completer<Uint8List>();
    viewer.sink.add('{"type":"snapshot"}');
    try {
      final image = await pending.future.timeout(const Duration(seconds: 5));
      if (image.isEmpty) {
        throw DeviceException(
          'The private screen is empty. Open an app with launch_app first.',
        );
      }
      return image;
    } on TimeoutException {
      throw DeviceException(
        'The private screen did not answer. Its window must stay open and not '
        'be minimized.',
      );
    } finally {
      _snapshots.remove(screen);
    }
  }

  Future<void> _view(WebSocketChannel socket, _Screen screen, int fps) async {
    void fail(String message) {
      socket.sink.add(jsonEncode({'error': message}));
      socket.sink.close();
    }

    final phone = _phones.where((p) => p.id == screen.id).firstOrNull;
    if (phone == null) return fail('The phone is not connected.');
    if (!store.isApproved(phone)) return fail('This phone is not approved.');

    (_viewers[screen] ??= {}).add(socket);
    final ScreenSession session;
    try {
      session = await (_sessions[screen] ??= _open(phone, screen, fps));
    } on Object catch (e) {
      _leave(screen, socket);
      return fail('$e');
    }

    socket.sink.add('{"type":"ready"}');
    if (session.session case final packet?) socket.sink.add(packet.bytes);
    if (session.config case final packet?) {
      socket.sink.add(packet.bytes);
      session.send(ControlMessage.resetVideo());
    }
    final packets = session.packets.listen(
      (packet) => socket.sink.add(packet.bytes),
      onDone: () => socket.sink.close(),
    );
    socket.stream.listen(
      (message) {
        final data = _decode(message);
        if (data == null) return;
        switch (data['type']) {
          case 'restart':
            // The pages connect again, with the frame rate they want now.
            _closeSession(screen);
          case 'snapshot':
            final pending = _snapshots[screen];
            if (pending == null || pending.isCompleted) return;
            try {
              pending.complete(base64Decode('${data['png']}'));
            } on FormatException {
              pending.complete(Uint8List(0));
            }
          default:
            final control = inputMessage(data, private: screen.private);
            if (control != null) session.send(control);
        }
      },
      onDone: () {
        packets.cancel();
        _leave(screen, socket);
      },
      onError: (Object _) {},
    );
  }

  Future<ScreenSession> _open(Phone phone, _Screen screen, int fps) async {
    Future<ScreenSession>? own;
    try {
      final session = await ScreenSession.open(
        phone,
        await _scrcpy(),
        maxFps: fps.clamp(1, maxFps),
        private: screen.private,
      );
      own = _sessions[screen];
      if (screen.private && own != null) store.setPrivateScreen(phone.id, url);
      session.packets.listen(
        null,
        onDone: () {
          // A restarted session may already have taken its place.
          if (identical(_sessions[screen], own)) _closeSession(screen);
        },
      );
      return session;
    } on Object {
      _sessions.remove(screen)?.ignore();
      rethrow;
    }
  }

  void _leave(_Screen screen, WebSocketChannel socket) {
    final viewers = _viewers[screen]?..remove(socket);
    if (viewers != null && viewers.isEmpty) _closeSession(screen);
  }

  static Map<String, Object?>? _decode(Object? message) {
    if (message is! String) return null;
    try {
      final json = jsonDecode(message);
      return json is Map<String, Object?> ? json : null;
    } on FormatException {
      return null;
    }
  }
}

/// Translates input from the page to the phone's control socket. Returns
/// null for anything unknown.
///
/// On a [private] screen, keys that act on the whole phone are ignored and
/// apps can be opened by package name.
Uint8List? inputMessage(
  Map<String, Object?> data, {
  bool private = false,
}) => switch (data) {
  {
    'type': 'touch',
    'action': final int action && (0 || 1 || 2),
    'x': final int x,
    'y': final int y,
    'width': final int width,
    'height': final int height,
  } =>
    ControlMessage.touch(action, x, y, width, height),
  {
    'type': 'scroll',
    'x': final int x,
    'y': final int y,
    'width': final int width,
    'height': final int height,
    'dx': final num dx,
    'dy': final num dy,
  } =>
    ControlMessage.scroll(x, y, width, height, dx.toDouble(), dy.toDouble()),
  {'type': 'open', 'package': final String package}
      when private && isPackageName(package) =>
    ControlMessage.startApp(package),
  {'type': 'key', 'code': final int code}
      when code > 0 && code < 1000 && !(private && phoneKeys.contains(code)) =>
    ControlMessage.key(code, metaState: data['shift'] == true ? 0x41 : 0),
  {'type': 'text', 'text': final String text}
      when text.isNotEmpty && text.length <= 5000 =>
    ControlMessage.text(text),
  _ => null,
};
