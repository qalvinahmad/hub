import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:hub_flutter/src/device/adb.dart';

/// Answers adb commands from a list of rules and records every call.
class FakeAdb implements AdbRunner {
  final calls = <List<String>>[];
  final _rules = <(Pattern, Object)>[];
  final _devices = <String>[];

  /// Content of every file on the phone. Null makes `adb pull` fail.
  List<int>? pulled;

  /// The newest matching rule wins. The pattern is searched in the arguments
  /// joined with spaces. [output] is text, bytes or an [AdbResult].
  void on(Pattern pattern, Object output) =>
      _rules.insert(0, (pattern, output));

  Iterable<String> get lines => calls.map((c) => c.join(' '));

  /// A phone that shows [package] and has an uncomplicated screen.
  void addPhone(
    String serial, {
    required String id,
    required String maker,
    required String model,
    String package = 'com.example.app',
    int sdk = 34,
  }) {
    _devices.add('$serial device product:x model:x transport_id:1');
    on('devices -l', 'List of devices attached\n${_devices.join('\n')}\n');
    on(
      '-s $serial shell getprop ro.serialno',
      '$id\n$maker\n$model\n14\n$sdk\n',
    );
    on(
      '-s $serial shell dumpsys window |',
      '  mCurrentFocus=Window{1a2b u0 $package/$package.MainActivity}\n'
          '  mFocusedApp=ActivityRecord{3c4d u0 $package/.MainActivity t12}\n',
    );
    on('-s $serial shell wm size', 'Physical size: 1080x2400\ncur=1080x2400\n');
  }

  @override
  Future<AdbResult> run(
    List<String> arguments, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add(arguments);
    final line = arguments.join(' ');
    if (line.contains('kill -2 4242')) process?.end();
    // adb pull writes the file itself.
    if (arguments case ['-s', _, 'pull', _, final target]) {
      if (pulled case final bytes?) File(target).writeAsBytesSync(bytes);
    }
    for (final (pattern, output) in _rules) {
      if (!line.contains(pattern)) continue;
      return switch (output) {
        final AdbResult result => result,
        final List<int> bytes => AdbResult(0, bytes, ''),
        _ => AdbResult(0, utf8.encode('$output'), ''),
      };
    }
    return AdbResult(0, const [], '');
  }

  @override
  Future<Process> start(List<String> arguments) async {
    calls.add(arguments);
    return process = FakeProcess(startOutput);
  }

  /// What started processes print after their pid.
  var startOutput = '';

  /// The last process that was started. It ends on `kill -2`.
  FakeProcess? process;
}

/// Prints its pid like the recording command and runs until [end].
class FakeProcess implements Process {
  FakeProcess([this._output = '']);

  final String _output;
  final _exit = Completer<int>();

  void end([int code = 0]) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  int get pid => 4242;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<List<int>> get stdout => Stream.value(utf8.encode('4242\n$_output'));

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  IOSink get stdin => IOSink(StreamController<List<int>>()..stream.drain());

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    end(-15);
    return true;
  }
}
