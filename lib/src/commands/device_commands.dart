import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:dart_mcp/stdio.dart';
import 'package:path/path.dart' as p;

import '../device/access.dart';
import '../device/adb.dart';
import '../device/build.dart';
import '../device/captures.dart';
import '../device/pairing.dart';
import '../device/phone.dart';
import '../logger.dart';
import '../mcp/mcp_server.dart';
import '../mirror/mirror_server.dart';
import '../project.dart';
import '../terminal_qr.dart';

/// A command that talks to phones through adb.
abstract class DeviceCommand extends Command<int> {
  Future<int> execute();

  @override
  Future<int> run() async {
    try {
      return await execute();
    } on DeviceException catch (e) {
      logger.error(e.message);
      return 69;
    }
  }
}

/// Keyboard input for every part of a command. Dart allows a single listener
/// on stdin for the whole life of the process.
final Stream<List<int>> terminalInput = stdin.asBroadcastStream();

/// Asks on the terminal whether agents and the mirror may use [phone].
/// Approval needs a person at a terminal, so there is no flag to skip it.
Future<bool> askApproval(AccessStore store, Phone phone) async {
  if (store.isApproved(phone)) return true;
  if (!stdin.hasTerminal) {
    throw DeviceException('Approve ${phone.name} by running `hub allow`.');
  }
  stdout.write(
    'Let hub show and control ${phone.name}, including MCP agents? [y/N] ',
  );
  final answer = utf8
      .decode(await terminalInput.first, allowMalformed: true)
      .trim()
      .toLowerCase();
  if (answer != 'y' && answer != 'yes') return false;
  store.approve(phone);
  logger.success('${phone.name} approved. Undo with `hub revoke`.');
  return true;
}

/// Shows the pairing QR code until [phones] have connected or the user
/// presses Enter.
Future<void> pairPhones(Adb adb, AccessStore store) async {
  final known = {for (final phone in await findPhones(adb)) phone.id};
  final pairing = QrPairing(adb);
  logger
    ..info('')
    ..info('  ${logger.bold('hub')} ${logger.dim('· pair phones')}')
    ..info('');
  for (final line in renderTerminalQr(pairing.payload).split('\n')) {
    if (line.isNotEmpty) logger.info('  $line');
  }
  logger
    ..info('')
    ..info('  On each phone (Android 11 or later): Settings > Developer')
    ..info('  options > Wireless debugging > Pair device with QR code.')
    ..info('')
    ..info(logger.dim('  Press Enter when every phone is connected.'))
    ..info('');

  final finished = Completer<void>();
  final input = stdin.hasTerminal
      ? terminalInput.listen((_) {
          if (!finished.isCompleted) finished.complete();
        })
      : null;
  final fresh = <Phone>[];
  while (!finished.isCompleted) {
    final error = await pairing.poll();
    if (error != null) logger.error('Pairing failed: $error');
    await QrPairing.connectPaired(adb);
    for (final phone in await findPhones(adb)) {
      if (!known.add(phone.id)) continue;
      fresh.add(phone);
      logger.success('${phone.name} connected');
    }
    await Future.any([
      finished.future,
      Future<void>.delayed(const Duration(seconds: 1)),
    ]);
  }
  await input?.cancel();
  for (final phone in fresh) {
    if (!store.isApproved(phone)) {
      logger.info('  ${phone.name}: approve it with `hub allow`.');
    }
  }
}

/// `hub pair`
class PairCommand extends DeviceCommand {
  @override
  String get name => 'pair';

  @override
  String get description =>
      'Pair phones for mirroring and agents by scanning a QR code (Android 11+).';

  @override
  Future<int> execute() async {
    await pairPhones(Adb.locate(), AccessStore.user());
    return 0;
  }
}

/// `hub allow`
class AllowCommand extends DeviceCommand {
  @override
  String get name => 'allow';

  @override
  String get description =>
      'Approve connected phones for mirroring and MCP agents.';

  @override
  Future<int> execute() async {
    final adb = Adb.locate();
    final store = AccessStore.user();
    await QrPairing.connectPaired(adb);
    final phones = await findPhones(adb);
    if (phones.isEmpty) {
      throw DeviceException('No phone is connected. Run `hub pair` first.');
    }
    for (final phone in phones) {
      if (store.isApproved(phone)) {
        logger.success('${phone.name} is already approved');
      } else {
        await askApproval(store, phone);
      }
    }
    return 0;
  }
}

/// `hub revoke`
class RevokeCommand extends DeviceCommand {
  @override
  String get name => 'revoke';

  @override
  String get description =>
      'Withdraw the approval of one phone, or of all phones.';

  @override
  String get invocation => 'hub revoke [phone name]';

  @override
  Future<int> execute() async {
    final store = AccessStore.user();
    final wanted = argResults!.rest.join(' ').toLowerCase();
    final matches = store.approved().entries.where(
      (e) =>
          wanted.isEmpty ||
          e.key.toLowerCase() == wanted ||
          e.value.toLowerCase().contains(wanted),
    );
    if (matches.isEmpty) {
      logger.warn('No approved phone matches.');
      return 0;
    }
    for (final MapEntry(:key, :value) in matches.toList()) {
      store.revoke(key);
      logger.success('$value is no longer approved');
    }
    return 0;
  }
}

/// `hub stop`
class StopCommand extends DeviceCommand {
  @override
  String get name => 'stop';

  @override
  String get description => 'Block agents on every phone right away.';

  @override
  Future<int> execute() async {
    AccessStore.user().stop();
    logger.success('Agents are stopped. Continue with `hub resume`.');
    return 0;
  }
}

/// `hub resume`
class ResumeCommand extends DeviceCommand {
  @override
  String get name => 'resume';

  @override
  String get description => 'Let agents continue after `hub stop`.';

  @override
  Future<int> execute() async {
    if (!stdin.hasTerminal) {
      throw DeviceException('Run `hub resume` yourself in a terminal.');
    }
    AccessStore.user().resume();
    logger.success('Agents may use approved phones again.');
    return 0;
  }
}

/// `hub mirror`
class MirrorCommand extends DeviceCommand {
  MirrorCommand() {
    argParser
      ..addFlag(
        'open',
        defaultsTo: true,
        help: 'Open the page in the default browser.',
      )
      ..addOption('port', abbr: 'p', defaultsTo: '8790')
      ..addOption(
        'max-fps',
        defaultsTo: '120',
        help:
            'Highest frame rate the page may use, from 1 to 120. The page '
            'adjusts the rate by itself unless you choose one there.',
      )
      ..addFlag(
        'exit-with-stdin',
        negatable: false,
        hide: true,
        help: 'Quit when stdin closes. For apps that start hub themselves.',
      );
  }

  @override
  String get name => 'mirror';

  @override
  String get description =>
      'Show and control the screens of approved phones on this computer.';

  @override
  Future<int> execute() async {
    final port = int.tryParse(argResults!['port'] as String);
    if (port == null || port < 0 || port > 65535) {
      usageException('--port must be a number between 0 and 65535.');
    }
    final maxFps = int.tryParse(argResults!['max-fps'] as String);
    if (maxFps == null || maxFps < 1 || maxFps > 120) {
      usageException('--max-fps must be a number between 1 and 120.');
    }
    final adb = Adb.locate();
    final store = AccessStore.user();
    await QrPairing.connectPaired(adb);
    if (stdin.hasTerminal) {
      for (final phone in await findPhones(adb)) {
        await askApproval(store, phone);
      }
    }
    final server = MirrorServer(adb: adb, store: store, maxFps: maxFps);
    await server.start(port: port);
    logger
      ..success('Mirror running at ${logger.cyan(server.url)}')
      ..info(logger.dim('  Only this computer can open it. Ctrl+C quits.'));
    if (argResults!['open'] == true) await openBrowser(server.url);
    await Future.any([
      ProcessSignal.sigint.watch().first,
      if (argResults!['exit-with-stdin'] == true) terminalInput.drain<void>(),
    ]);
    await server.stop();
    return 0;
  }
}

/// Opens [url] in the default browser. Failing is fine: the URL is printed.
Future<void> openBrowser(String url) async {
  final (command, arguments) = Platform.isMacOS
      ? ('open', [url])
      : Platform.isWindows
      ? ('rundll32', ['url.dll,FileProtocolHandler', url])
      : ('xdg-open', [url]);
  try {
    await Process.start(command, arguments, mode: ProcessStartMode.detached);
  } on ProcessException {
    // No browser to open.
  }
}

/// `hub mcp`
class McpCommand extends DeviceCommand {
  McpCommand() {
    argParser
      ..addOption(
        'project',
        help: 'Flutter project folder. Default: the current folder.',
      )
      ..addMultiOption(
        'package',
        help: 'Also let the agent use this app, by package name.',
      )
      ..addFlag(
        'any-app',
        negatable: false,
        help: 'Let the agent see and use every app on the phone.',
      )
      ..addFlag(
        'files',
        negatable: false,
        help:
            'Let the agent list and copy photos, videos and downloads from '
            'the phone.',
      )
      ..addOption(
        'save-to',
        help:
            'Folder for screenshots, recordings and copied files. '
            'Default: Downloads/hub.',
      );
  }

  @override
  String get name => 'mcp';

  @override
  String get description =>
      'Start an MCP server on stdio, so agents can use approved phones.';

  @override
  Future<int> execute() async {
    final args = argResults!;
    final folder = args['project'] as String? ?? Directory.current.path;
    final project = FlutterProject.find(Directory(p.absolute(folder)));
    final build = project == null ? null : latestBuild(project);
    final server = HubMcpServer(
      stdioChannel(input: stdin, output: stdout),
      adb: Adb.locate(),
      project: project,
      captures: switch (args['save-to']) {
        final String folder => CaptureFolder(Directory(p.absolute(folder))),
        _ => null,
      },
      allowFiles: args['files'] == true,
      policy: AgentPolicy(
        AccessStore.user(),
        packages: {
          ?build?.package,
          for (final name in args['package'] as List<String>)
            checkPackageName(name),
        },
        anyApp: args['any-app'] == true,
      ),
    );
    await server.done;
    await server.discardRecordings();
    return 0;
  }
}
