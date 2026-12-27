import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import 'adb.dart';
import 'phone.dart';

/// Version of the scrcpy server hub talks to. The protocol is internal to
/// scrcpy and changes between versions, so version and hash move together.
const scrcpyVersion = '5.2';

/// From doc/build.md of scrcpy v5.2.
const scrcpyServerSha256 =
    '24c077cb675b72adfa759e9d46a561585201a999fba172e196de85c71aae7e56';

final _downloadUrl = Uri.parse(
  'https://github.com/Genymobile/scrcpy/releases/download/'
  'v$scrcpyVersion/scrcpy-server-v$scrcpyVersion',
);

/// Returns the scrcpy server, downloading it once into [directory].
///
/// HUB_SCRCPY_SERVER points to a copy the user provides, for computers
/// without access to GitHub.
Future<File> scrcpyServer(
  Directory directory, {
  Map<String, String>? environment,
  Uri? url,
  String expectedSha256 = scrcpyServerSha256,
}) async {
  final custom = (environment ?? Platform.environment)['HUB_SCRCPY_SERVER'];
  if (custom != null && custom.isNotEmpty) {
    final file = File(custom);
    if (file.existsSync()) return file;
    throw DeviceException('HUB_SCRCPY_SERVER points to a missing file.');
  }

  bool valid(List<int> bytes) =>
      '${crypto.sha256.convert(bytes)}' == expectedSha256;

  final file = File(p.join(directory.path, 'scrcpy-server-v$scrcpyVersion'));
  if (file.existsSync() && valid(file.readAsBytesSync())) return file;

  final client = HttpClient();
  try {
    final request = await client.getUrl(url ?? _downloadUrl);
    final response = await request.close();
    if (response.statusCode != 200) {
      throw DeviceException(
        'Could not download the scrcpy server (HTTP ${response.statusCode}).',
      );
    }
    final bytes = BytesBuilder(copy: false);
    await response.forEach(bytes.add);
    final content = bytes.takeBytes();
    if (!valid(content)) {
      throw DeviceException(
        'The downloaded scrcpy server does not match its published SHA-256. '
        'It was not used.',
      );
    }
    directory.createSync(recursive: true);
    file.writeAsBytesSync(content, flush: true);
    return file;
  } on IOException catch (e) {
    throw DeviceException(
      'Could not download the scrcpy server from GitHub: $e',
    );
  } finally {
    client.close(force: true);
  }
}

/// A packet of the video socket, still with its 12-byte header.
class VideoPacket {
  VideoPacket(this.bytes);

  final Uint8List bytes;

  /// Announces a new video size, for example after a rotation.
  bool get isSession => bytes[0] & 0x80 != 0;
  bool get isConfig => !isSession && bytes[0] & 0x40 != 0;
  bool get isKeyFrame => !isSession && bytes[0] & 0x20 != 0;

  int get width => ByteData.sublistView(bytes).getUint32(4);
  int get height => ByteData.sublistView(bytes).getUint32(8);
}

/// Splits the video socket into packets. [source] starts at the codec id.
Stream<VideoPacket> readVideoPackets(Stream<List<int>> source) async* {
  final reader = _ByteReader(source);
  try {
    final codec = await reader.read(4);
    if (codec == null) return;
    if (ascii.decode(codec, allowInvalid: true) != 'h264') {
      throw DeviceException('The phone did not send H.264 video.');
    }
    while (true) {
      final header = await reader.read(12);
      if (header == null) return;
      if (header[0] & 0x80 != 0) {
        yield VideoPacket(header);
        continue;
      }
      final size = ByteData.sublistView(header).getUint32(8);
      if (size > 32 << 20) {
        throw DeviceException('The phone sent an invalid video packet.');
      }
      final payload = await reader.read(size);
      if (payload == null) return;
      yield VideoPacket(
        Uint8List(12 + size)
          ..setAll(0, header)
          ..setAll(12, payload),
      );
    }
  } finally {
    await reader.cancel();
  }
}

class _ByteReader {
  _ByteReader(Stream<List<int>> source) : _chunks = StreamIterator(source);

  final StreamIterator<List<int>> _chunks;
  List<int> _chunk = const [];
  var _position = 0;

  /// Null at the end of the stream.
  Future<Uint8List?> read(int length) async {
    final result = Uint8List(length);
    var filled = 0;
    while (filled < length) {
      if (_position == _chunk.length) {
        if (!await _chunks.moveNext()) return null;
        _chunk = _chunks.current;
        _position = 0;
        continue;
      }
      final count = min(length - filled, _chunk.length - _position);
      result.setRange(filled, filled + count, _chunk, _position);
      filled += count;
      _position += count;
    }
    return result;
  }

  Future<void> cancel() async => _chunks.cancel();
}

/// Messages for the control socket of scrcpy 5.2.
abstract final class ControlMessage {
  static const _finger = -2;

  /// [action] is 0 for down, 1 for up and 2 for move.
  static Uint8List touch(int action, int x, int y, int width, int height) {
    final data = ByteData(32)
      ..setUint8(0, 2)
      ..setUint8(1, action)
      ..setInt64(2, _finger)
      ..setInt32(10, x)
      ..setInt32(14, y)
      ..setUint16(18, width)
      ..setUint16(20, height)
      ..setUint16(22, action == 1 ? 0 : 0xffff);
    return data.buffer.asUint8List();
  }

  /// [dx] and [dy] are in wheel notches, from -16 to 16.
  static Uint8List scroll(
    int x,
    int y,
    int width,
    int height,
    double dx,
    double dy,
  ) {
    int fixed(double value) =>
        (value.clamp(-16, 16) / 16 * 0x8000).round().clamp(-0x8000, 0x7fff);
    final data = ByteData(21)
      ..setUint8(0, 3)
      ..setInt32(1, x)
      ..setInt32(5, y)
      ..setUint16(9, width)
      ..setUint16(11, height)
      ..setInt16(13, fixed(dx))
      ..setInt16(15, fixed(dy));
    return data.buffer.asUint8List();
  }

  /// Key press and release.
  static Uint8List key(int keycode, {int metaState = 0}) {
    final data = ByteData(28);
    for (final (action, offset) in [(0, 0), (1, 14)]) {
      data
        ..setUint8(offset, 0)
        ..setUint8(offset + 1, action)
        ..setInt32(offset + 2, keycode)
        ..setInt32(offset + 10, metaState);
    }
    return data.buffer.asUint8List();
  }

  /// Types ASCII directly. Other text is pasted, because key events cannot
  /// express it.
  static Uint8List text(String text) {
    final bytes = utf8.encode(text);
    if (bytes.length <= 300 && bytes.every((b) => b >= 0x20 && b < 0x7f)) {
      return (BytesBuilder()
            ..addByte(1)
            ..add(_uint32(bytes.length))
            ..add(bytes))
          .takeBytes();
    }
    return (BytesBuilder()
          ..addByte(9)
          ..add(Uint8List(8)) // Sequence 0 asks for no reply.
          ..addByte(1) // Paste.
          ..add(_uint32(bytes.length))
          ..add(bytes))
        .takeBytes();
  }

  /// Restarts the video, which sends a new key frame.
  static Uint8List resetVideo() => Uint8List.fromList([17]);

  static Uint8List _uint32(int value) =>
      (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
}

/// Live screen and input of one phone.
class ScreenSession {
  ScreenSession._(this._phone, this._port, this._process, this._control);

  final Phone _phone;
  final int _port;
  final Process _process;
  final Socket _control;
  final _packets = StreamController<VideoPacket>.broadcast();

  /// Latest size and codec configuration, for viewers that join later.
  VideoPacket? session;
  VideoPacket? config;
  var _closed = false;

  Stream<VideoPacket> get packets => _packets.stream;

  static Future<ScreenSession> open(
    Phone phone,
    File server, {
    int maxFps = 30,
  }) async {
    const remote = '/data/local/tmp/hub-scrcpy-server.jar';
    final push = await phone.adb(['push', server.path, remote]);
    if (!push.ok) {
      throw DeviceException(
        '${phone.name}: could not copy the screen server. ${push.output}',
      );
    }
    final scid = Random.secure()
        .nextInt(0x7fffffff)
        .toRadixString(16)
        .padLeft(8, '0');
    final forward = await phone.adb([
      'forward', 'tcp:0', 'localabstract:scrcpy_$scid', //
    ]);
    final port = int.tryParse(forward.text.trim());
    if (port == null) {
      throw DeviceException('${phone.name}: adb forward failed.');
    }

    Process? process;
    Socket? video;
    Socket? control;
    try {
      process = await phone.runner.start([
        '-s', phone.serial, 'shell', //
        'CLASSPATH=$remote app_process / com.genymobile.scrcpy.Server '
            '$scrcpyVersion scid=$scid log_level=warn audio=false '
            'max_size=1280 max_fps=$maxFps video_bit_rate=6000000 '
            'tunnel_forward=true send_device_meta=false '
            'clipboard_autosync=false',
      ]);
      final errors = StringBuffer();
      const decoder = Utf8Decoder(allowMalformed: true);
      for (final stream in [process.stdout, process.stderr]) {
        stream.transform(decoder).listen((text) {
          if (errors.length < 4000) errors.write(text);
        });
      }
      var exited = false;
      unawaited(process.exitCode.then((_) => exited = true));

      // adb accepts connections before the server listens and then closes
      // them. The server sends one byte once it is really there.
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      StreamIterator<Uint8List>? input;
      while (input == null) {
        if (exited || DateTime.now().isAfter(deadline)) {
          throw DeviceException(
            '${phone.name}: the screen server did not start. $errors',
          );
        }
        try {
          final socket = await Socket.connect('127.0.0.1', port);
          final iterator = StreamIterator(socket);
          if (await iterator.moveNext()) {
            video = socket;
            input = iterator;
            break;
          }
          socket.destroy();
        } on SocketException {
          // Not ready yet.
        }
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      control = await Socket.connect('127.0.0.1', port);
      control
        ..setOption(SocketOption.tcpNoDelay, true)
        // Unread replies would block the server.
        ..listen((_) {}, onError: (Object _) {});
      unawaited(control.done.then((_) {}, onError: (Object _) {}));

      final result = ScreenSession._(phone, port, process, control);
      result._listen(video!, input);
      return result;
    } catch (_) {
      video?.destroy();
      control?.destroy();
      process?.kill();
      await phone.adb(['forward', '--remove', 'tcp:$port']);
      rethrow;
    }
  }

  void _listen(Socket video, StreamIterator<Uint8List> input) {
    Stream<List<int>> body() async* {
      yield Uint8List.sublistView(input.current, 1); // Skip the dummy byte.
      while (await input.moveNext()) {
        yield input.current;
      }
    }

    readVideoPackets(body()).listen(
      (packet) {
        if (packet.isSession) session = packet;
        if (packet.isConfig) config = packet;
        _packets.add(packet);
      },
      onError: (Object _) => close(),
      onDone: () {
        video.destroy();
        close();
      },
    );
  }

  void send(Uint8List message) {
    if (!_closed) _control.add(message);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _control.destroy();
    _process.kill();
    await _packets.close();
    try {
      await _phone.adb(['forward', '--remove', 'tcp:$_port']);
    } on DeviceException {
      // The phone is gone, and the forward with it.
    }
  }
}
