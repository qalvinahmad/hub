import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'fake_adb.dart';

/// Stands in for the scrcpy server on the phone: sends one key frame and
/// records what arrives on the control socket.
class FakeScrcpy {
  FakeScrcpy._(this._server);

  static Future<FakeScrcpy> start(FakeAdb adb) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final result = FakeScrcpy._(server);
    adb
      ..on('forward tcp:0', '${server.port}\n')
      ..on(
        'wm size; wm density',
        'Physical size: 720x1612\nPhysical density: 320\n',
      )
      ..startOutput = '[server] INFO: New display: 560x1280/254 (id=7)\n';
    server.listen(result._accept);
    return result;
  }

  final ServerSocket _server;
  final _open = <Socket>[];
  var _video = true;

  /// Bytes received on the control socket.
  final control = BytesBuilder();

  void _accept(Socket socket) {
    _open.add(socket);
    unawaited(socket.done.then((_) {}, onError: (Object _) {}));
    if (_video) {
      socket
        ..add([0, ...ascii.encode('h264')])
        ..add([0x80, 0, 0, 0, 0, 0, 2, 0x30, 0, 0, 5, 0]) // 560x1280
        ..add([0x40, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 7, 8])
        ..add([0x20, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 1, 9]);
    }
    socket.listen(_video ? (_) {} : control.add, onError: (Object _) {});
    _video = !_video;
  }

  Future<void> close() async {
    for (final socket in _open) {
      socket.destroy();
    }
    await _server.close();
  }
}

/// Waits until [check] holds.
Future<void> eventually(FutureOr<bool> Function() check) async {
  for (var i = 0; i < 100; i++) {
    if (await check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('It did not happen.');
}

bool containsBytes(Uint8List bytes, List<int> part) =>
    latin1.decode(bytes).contains(latin1.decode(part));
