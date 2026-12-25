import 'dart:convert';

import 'adb.dart';
import 'phone.dart';
import 'redact.dart';

/// One parsed line of `adb logcat -v threadtime`.
class LogLine {
  LogLine(this.time, this.pid, this.level, this.tag, this.message);

  final String time;
  final int pid;

  /// V, D, I, W, E or F.
  final String level;
  final String tag;
  final String message;

  static final _pattern = RegExp(
    r'^(\d\d-\d\d\s+\d\d:\d\d:\d\d\.\d+)\s+(\d+)\s+(\d+)\s+([VDIWEFA])\s+(.*?)\s*:\s?(.*)$',
  );

  static LogLine? tryParse(String line) {
    final m = _pattern.firstMatch(line.trimRight());
    if (m == null) return null;
    return LogLine(m[1]!, int.parse(m[2]!), m[4]!, m[5]!, m[6]!);
  }

  @override
  String toString() => '$time $level/$tag: $message';
}

enum FindingKind {
  overflow('Layout overflow'),
  flutterError('Flutter exception'),
  dartError('Uncaught Dart exception'),
  javaCrash('Java/Kotlin crash'),
  nativeCrash('Native crash'),
  anr('App not responding');

  const FindingKind(this.label);

  final String label;
}

/// A problem found in the log.
class Finding {
  Finding(this.kind, this.time, this.pid, this.title);

  final FindingKind kind;
  final String time;
  final int pid;
  String title;

  /// Widget that caused the error, for example `Row`.
  String? widget;

  /// `lib/main.dart:42:12`.
  String? location;

  /// Overflow size. Flutter rounds it in some messages.
  double? pixels;

  /// `right`, `bottom`, ...
  String? edge;

  /// Package that crashed, when the log names it.
  String? package;

  /// How often the same problem was logged.
  int count = 1;

  final lines = <String>[];

  String get _signature => '$kind|$title|$widget|$location';

  Map<String, Object?> toJson({int maxLines = 30}) => {
    'kind': kind.label,
    'time': time,
    'title': redact(title),
    'widget': ?widget,
    'location': ?location,
    'pixels': ?pixels,
    'edge': ?edge,
    if (count > 1) 'count': count,
    if (lines.isNotEmpty)
      'detail': redact(lines.take(maxLines).join('\n').trim()),
  };
}

enum _BlockKind { flutter, stack, java, native }

class _Block {
  _Block(this.kind, this.finding, this.level);

  final _BlockKind kind;
  final Finding finding;
  final String level;
  var titled = false;
  var expectWidget = false;
}

final _overflow = RegExp(
  r'overflowed by ([\d.]+|Infinity) pixels? on the (\w+)',
);
final _widgetLine = RegExp(r'^\s*(\S+?)\s+\1?:?file://(/\S+?):(\d+):(\d+)');

/// Groups multi-line errors. Follows the rules of hub for macOS (LogStore).
///
/// [projectRoot] shortens source paths to the project.
List<Finding> findProblems(Iterable<LogLine> log, {String? projectRoot}) {
  final findings = <Finding>[];
  final open = <String, _Block>{};

  Finding add(FindingKind kind, LogLine line, String title) {
    final finding = Finding(kind, line.time, line.pid, title);
    findings.add(finding);
    return finding;
  }

  void readOverflow(Finding finding, String text) {
    final m = _overflow.firstMatch(text);
    if (m == null) return;
    finding
      ..pixels = double.tryParse(m[1]!)
      ..edge = m[2];
  }

  for (final line in log) {
    final key = '${line.pid}|${line.tag}';
    final message = line.message;

    final block = open[key];
    if (block != null) {
      final finding = block.finding;
      final belongs = switch (block.kind) {
        _BlockKind.flutter => true,
        _BlockKind.stack => _looksLikeStack(message),
        _BlockKind.java =>
          line.level == block.level && !message.startsWith('FATAL EXCEPTION'),
        _BlockKind.native => !message.startsWith('*** ***'),
      };
      if (belongs) {
        if (finding.kind == FindingKind.anr && message.startsWith('Load: ')) {
          // Only system load and a CPU table follow.
          open.remove(key);
          continue;
        }
        finding.lines.add(message);
        switch (block.kind) {
          case _BlockKind.flutter:
            _readFlutterLine(block, message, projectRoot);
            if (_overflow.hasMatch(message) &&
                finding.kind == FindingKind.flutterError) {
              // The kind is final, so replace the entry.
              final replacement =
                  Finding(
                      FindingKind.overflow,
                      finding.time,
                      finding.pid,
                      message.trim(),
                    )
                    ..widget = finding.widget
                    ..location = finding.location
                    ..lines.addAll(finding.lines);
              readOverflow(replacement, message);
              findings[findings.lastIndexOf(finding)] = replacement;
              open[key] = _Block(block.kind, replacement, block.level)
                ..titled = true;
            }
            if (message.startsWith('════')) open.remove(key);
          case _BlockKind.java:
            if (RegExp(r'^Process: ([\w.]+)').firstMatch(message)
                case final m?) {
              finding.package = m[1];
            } else if (!block.titled && !message.startsWith('PID:')) {
              finding.title = message;
              block.titled = true;
            }
          case _BlockKind.native:
            if (RegExp(r'>>> ([\w.]+)').firstMatch(message) case final m?) {
              finding.package = m[1];
            }
            if (!block.titled && message.startsWith('signal ')) {
              finding.title = message;
              block.titled = true;
            }
          case _BlockKind.stack:
            break;
        }
        continue;
      }
      open.remove(key);
    }

    if (line.tag == 'flutter' && message.contains('EXCEPTION CAUGHT BY')) {
      final finding = add(
        FindingKind.flutterError,
        line,
        message.replaceAll(RegExp('[═╡╞]'), '').trim(),
      );
      open[key] = _Block(_BlockKind.flutter, finding, line.level);
    } else if (message.contains('Another exception was thrown:')) {
      final title = message.split('Another exception was thrown:').last.trim();
      final overflow = _overflow.hasMatch(title);
      readOverflow(
        add(
          overflow ? FindingKind.overflow : FindingKind.flutterError,
          line,
          title,
        ),
        title,
      );
    } else if (message.contains('Unhandled Exception:')) {
      final title = message.split('Unhandled Exception:').last.trim();
      final finding = add(
        FindingKind.dartError,
        line,
        title.isEmpty ? 'Unhandled exception' : title,
      );
      open[key] = _Block(_BlockKind.stack, finding, line.level);
    } else if (line.tag == 'AndroidRuntime' &&
        message.startsWith('FATAL EXCEPTION')) {
      final finding = add(FindingKind.javaCrash, line, message);
      open[key] = _Block(_BlockKind.java, finding, line.level);
    } else if (line.tag == 'DEBUG' && message.startsWith('*** ***')) {
      final finding = add(FindingKind.nativeCrash, line, 'Native crash');
      open[key] = _Block(_BlockKind.native, finding, line.level);
    } else if (message.startsWith('Fatal signal')) {
      // Kept only when no tombstone follows, see below.
      add(FindingKind.nativeCrash, line, message);
    } else if (line.tag == 'ActivityManager') {
      final m = RegExp(r'^ANR in ([\w.]+)').firstMatch(message);
      if (m != null) {
        final finding = add(FindingKind.anr, line, message)..package = m[1];
        open[key] = _Block(_BlockKind.java, finding, line.level)..titled = true;
      }
    }
  }

  return _merge(findings);
}

void _readFlutterLine(_Block block, String message, String? projectRoot) {
  final finding = block.finding;
  final text = message.trim();
  if (text.startsWith('The relevant error-causing widget was')) {
    block.expectWidget = true;
    return;
  }
  if (block.expectWidget && text.isNotEmpty) {
    block.expectWidget = false;
    finding.widget = RegExp(r'^[\w<>.$]+').firstMatch(text)?[0];
    if (_widgetLine.firstMatch(text) case final m?) {
      finding.location =
          '${_shorten(Uri.decodeFull(m[2]!), projectRoot)}:${m[3]}:${m[4]}';
    }
    return;
  }
  if (block.titled ||
      text.isEmpty ||
      text.startsWith('═') ||
      text.startsWith('The following')) {
    return;
  }
  finding.title = text;
  block.titled = true;
}

String _shorten(String path, String? root) {
  // A Windows path arrives as /C:/dir.
  final clean = path.replaceFirstMapped(RegExp(r'^/([A-Za-z]:)'), (m) => m[1]!);
  final prefix = root?.replaceAll(r'\', '/');
  if (prefix != null && clean.startsWith('$prefix/')) {
    return clean.substring(prefix.length + 1);
  }
  return clean;
}

bool _looksLikeStack(String message) {
  if (message.startsWith('\t') || message.startsWith(' ')) return true;
  return RegExp(
    r'^(at |#|Caused by|\.\.\.|<asynchronous suspension>)',
  ).hasMatch(message);
}

List<Finding> _merge(List<Finding> findings) {
  final tombstones = findings
      .where((f) => f.kind == FindingKind.nativeCrash && f.lines.isNotEmpty)
      .length;
  final result = <String, Finding>{};
  for (final finding in findings) {
    if (tombstones > 0 &&
        finding.kind == FindingKind.nativeCrash &&
        finding.lines.isEmpty) {
      continue;
    }
    final existing = result[finding._signature];
    if (existing == null) {
      result[finding._signature] = finding;
    } else {
      existing.count++;
    }
  }
  return result.values.toList();
}

/// Why Android ended the app's earlier processes (Android 11+).
class ProcessExit {
  ProcessExit(this.time, this.reason, this.description);

  final String time;
  final String reason;
  final String description;

  Map<String, Object?> toJson() => {
    'time': time,
    'reason': reason,
    if (description.isNotEmpty) 'description': redact(description),
  };
}

/// Parses `dumpsys activity exit-info <package>`.
List<ProcessExit> parseExitInfo(String dump) => [
  for (final m in RegExp(
    r'timestamp=(\S+ \S+)[\s\S]*?reason=\d+ \((.*?)\)(?= \w+=|\s*$)[\s\S]*?description=(.*)',
    multiLine: true,
  ).allMatches(dump))
    ProcessExit(m[1]!, m[2]!, _exitText(m[3]!)),
];

String _exitText(String raw) {
  // Newer Android versions append more fields to the same line.
  final text = raw.split(RegExp(r' (?:state|trace)=')).first.trim();
  return text == 'null' ? '' : text;
}

/// The app's part of the log.
class AppLog {
  AppLog(this.lines, this.findings, this.running);

  final List<LogLine> lines;
  final List<Finding> findings;
  final bool running;
}

/// Reads the log of [package] and the problems in it.
Future<AppLog> readAppLog(
  Phone phone,
  String package, {
  int lines = 5000,
  String? projectRoot,
}) async {
  checkPackageName(package);
  final results = await Future.wait([
    phone.adb([
      'logcat', '-d', '-v', 'threadtime', //
      '-b', 'main,system,crash', '-t', '$lines',
    ]),
    phone.adb(['shell', 'pidof $package']),
  ]);
  if (!results[0].ok) {
    throw DeviceException(
      '${phone.name}: could not read the log. ${results[0].output}'.trim(),
    );
  }
  final all = [
    for (final raw in const LineSplitter().convert(results[0].text))
      ?LogLine.tryParse(raw),
  ];
  final alive = {
    for (final word in results[1].text.trim().split(RegExp(r'\s+')))
      ?int.tryParse(word),
  };
  final pids = {...alive, ...appPids(all, package)};
  final findings = [
    for (final f in findProblems(all, projectRoot: projectRoot))
      if (f.package == package || (f.package == null && pids.contains(f.pid)))
        f,
  ];
  return AppLog(
    [
      for (final line in all)
        if (pids.contains(line.pid)) line,
    ],
    findings,
    alive.isNotEmpty,
  );
}

/// Process ids [package] had while the log was written, dead ones included.
Set<int> appPids(Iterable<LogLine> log, String package) {
  final name = RegExp.escape(package);
  final started = RegExp('Start proc (\\d+):$name(?:[/:]|\$)');
  final died = RegExp('Process $name(?::\\S+)? \\(pid (\\d+)\\) has died');
  final pids = <int>{};
  for (final line in log) {
    if (!line.tag.startsWith('ActivityManager')) continue;
    final match =
        started.firstMatch(line.message) ?? died.firstMatch(line.message);
    if (match != null) pids.add(int.parse(match[1]!));
  }
  return pids;
}
