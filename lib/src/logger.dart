import 'dart:io';

/// Small terminal printer with optional ANSI colors.
class Logger {
  final bool _ansi = stdout.supportsAnsiEscapes;

  String _style(String code, String text) =>
      _ansi ? '\x1B[${code}m$text\x1B[0m' : text;

  String bold(String text) => _style('1', text);
  String dim(String text) => _style('2', text);
  String green(String text) => _style('32', text);
  String red(String text) => _style('31', text);
  String yellow(String text) => _style('33', text);
  String cyan(String text) => _style('36', text);

  void info(String message) => stdout.writeln(message);

  void success(String message) => stdout.writeln('${green('✓')} $message');

  void warn(String message) => stdout.writeln('${yellow('!')} $message');

  void error(String message) => stderr.writeln('${red('✗')} $message');
}

final logger = Logger();
