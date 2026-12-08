import 'package:qr/qr.dart';

/// Renders [data] as a QR code made of Unicode half blocks, so that two
/// rows of modules fit in one line of text.
///
/// Light modules are drawn as filled blocks. On a dark terminal this gives
/// the dark-on-light QR code that phone cameras expect.
String renderTerminalQr(String data, {int quietZone = 2}) {
  final code = QrCode(
    payload: QrPayload.fromString(data),
    errorCorrectLevel: QrErrorCorrectLevel.low,
  );
  final image = QrImage(code);
  final size = image.moduleCount;

  bool isLight(int row, int col) {
    if (row < 0 || col < 0 || row >= size || col >= size) return true;
    return !image.isDark(row, col);
  }

  final buffer = StringBuffer();
  for (var row = -quietZone; row < size + quietZone; row += 2) {
    for (var col = -quietZone; col < size + quietZone; col++) {
      final top = isLight(row, col);
      final bottom = isLight(row + 1, col);
      if (top && bottom) {
        buffer.write('█');
      } else if (top) {
        buffer.write('▀');
      } else if (bottom) {
        buffer.write('▄');
      } else {
        buffer.write(' ');
      }
    }
    buffer.writeln();
  }
  return buffer.toString();
}
