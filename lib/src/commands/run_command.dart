import 'dart:async';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:watcher/watcher.dart';

import '../beacon.dart';
import '../dev_server.dart';
import '../device/access.dart';
import '../device/adb.dart';
import '../device/build.dart';
import '../device/pairing.dart';
import '../device/phone.dart';
import '../flutter_tool.dart';
import '../logger.dart';
import '../mirror/mirror_server.dart';
import '../network.dart';
import '../project.dart';
import '../terminal_qr.dart';
import 'device_commands.dart';

/// `hub run`: builds the app, serves it on the local network and prints a
/// QR code for the phone.
class RunCommand extends Command<int> {
  RunCommand() {
    argParser
      ..addFlag(
        'web',
        negatable: false,
        help: 'Run as a web app in the phone browser instead of an APK.',
      )
      ..addFlag(
        'release',
        negatable: false,
        help: 'Build a release APK instead of a debug APK.',
      )
      ..addFlag(
        'watch',
        defaultsTo: true,
        help: 'Rebuild when files in lib/, assets/ or pubspec.yaml change.',
      )
      ..addFlag(
        'mirror',
        negatable: false,
        help:
            'Also install and open every build on approved phones and show '
            'their screens. Needs Wireless debugging or USB debugging.',
      )
      ..addOption(
        'port',
        abbr: 'p',
        defaultsTo: '8787',
        help: 'Port to serve on. The next free port is used if it is taken.',
      )
      ..addOption(
        'host',
        help: 'Address the phone should use. Detected automatically.',
      );
  }

  @override
  String get name => 'run';

  @override
  String get description =>
      'Build the Flutter project in this folder and show a QR code to open it on your phone.';

  @override
  Future<int> run() async {
    final args = argResults!;

    final project = FlutterProject.find(Directory.current);
    if (project == null) {
      logger.error(
        'No Flutter project found here. Run hub inside a folder whose '
        'pubspec.yaml depends on the Flutter SDK.',
      );
      return 66;
    }

    final flutter = await flutterVersion();
    if (flutter == null) {
      logger.error(
        'Flutter was not found on your PATH. Install it from https://flutter.dev.',
      );
      return 69;
    }

    final host = args['host'] as String? ?? await findLanAddress();
    if (host == null) {
      logger.error(
        'Could not find a local network address. Connect this computer to '
        'Wi-Fi, or pass one with --host.',
      );
      return 69;
    }

    final port = int.tryParse(args['port'] as String);
    if (port == null || port <= 0 || port > 65535) {
      usageException('--port must be a number between 1 and 65535.');
    }

    if (args['web'] == true) {
      if (args['mirror'] == true) {
        usageException('--mirror works with an APK, not with --web.');
      }
      return _runWeb(project, host, port);
    }
    return _runApk(
      project,
      host,
      port,
      release: args['release'] == true,
      watch: args['watch'] == true,
      mirror: args['mirror'] == true,
    );
  }

  Future<int> _runApk(
    FlutterProject project,
    String host,
    int port, {
    required bool release,
    required bool watch,
    required bool mirror,
  }) async {
    if (!project.hasAndroid) {
      logger.error(
        'This project has no android/ folder. Add one with '
        '`flutter create --platforms=android .`',
      );
      return 66;
    }

    MirrorServer? mirrorServer;
    if (mirror) {
      try {
        mirrorServer = await _startMirror();
      } on DeviceException catch (e) {
        logger.error(e.message);
        return 69;
      }
    }

    final token = generateSessionToken();
    final server = DevServer(
      host: host,
      preferredPort: port,
      projectName: project.name,
      token: token,
    );
    try {
      await server.start();
    } on SocketException catch (e) {
      logger.error('Could not start the server: ${e.message}');
      await mirrorServer?.stop();
      return 69;
    }

    // Lets the hub Android app open its scanner by itself.
    final beacon = Beacon(
      session: server.sessionId,
      project: project.name,
      host: host,
    );
    await beacon.start();

    _printBanner(
      project,
      server.pageUrl,
      mode: release ? 'release APK' : 'debug APK',
    );
    if (mirrorServer != null) {
      logger.info('  Mirror  ${logger.cyan(mirrorServer.url)}\n');
      await openBrowser(mirrorServer.url);
    }

    final builder = ApkBuilder(project, release: release);
    // Each finished build is copied here, so a phone that is still
    // downloading build N keeps a complete file while build N+1 overwrites
    // Flutter's output APK.
    final snapshots = Directory.systemTemp.createTempSync('hub_');
    File? served;
    var building = false;
    var pending = false;
    var buildNumber = 0;

    Future<void> build() async {
      if (building) {
        pending = true;
        return;
      }
      building = true;
      do {
        pending = false;
        server.broadcast({'status': 'building'});
        logger.info(
          logger.dim('Building ${release ? 'release' : 'debug'} APK…'),
        );
        final timer = Stopwatch()..start();
        final result = await builder.build();
        if (result.ok) {
          buildNumber++;
          final previous = served;
          served = result.apk!.copySync(
            p.join(snapshots.path, 'build-$buildNumber.apk'),
          );
          server.apk = served;
          // Keep the previous build for a while: a phone may still be
          // downloading it.
          if (previous != null) {
            Timer(const Duration(minutes: 2), () {
              if (previous.existsSync()) previous.deleteSync();
            });
          }
          server.broadcast({
            'status': 'ready',
            'build': buildNumber,
            'url': '/app.apk?t=$token&b=$buildNumber',
          });
          final size = (result.apk!.lengthSync() / (1024 * 1024))
              .toStringAsFixed(1);
          logger.success(
            'Build #$buildNumber ready in ${timer.elapsed.inSeconds}s ($size MB). '
            '${mirrorServer == null ? 'Tap "Install app" on your phone.' : 'Installing…'}',
          );
          if (mirrorServer != null) {
            await _installOnPhones(mirrorServer, project, served!);
          }
        } else {
          server.broadcast({'status': 'failed', 'message': result.error});
          logger.error('Build failed:\n${result.error}');
        }
      } while (pending);
      building = false;
    }

    final subscriptions = <StreamSubscription<Object?>>[];
    if (watch) {
      Timer? debounce;
      void onChange(WatchEvent event) {
        final name = p.basename(event.path);
        if (name.startsWith('.') || name.endsWith('~')) return;
        debounce?.cancel();
        debounce = Timer(const Duration(milliseconds: 800), () {
          logger.info(
            logger.dim(
              'Change detected in ${p.relative(event.path, from: project.root.path)}',
            ),
          );
          build();
        });
      }

      for (final folder in ['lib', 'assets']) {
        final dir = Directory(project.path(folder));
        if (dir.existsSync()) {
          subscriptions.add(DirectoryWatcher(dir.path).events.listen(onChange));
        }
      }
      subscriptions.add(
        FileWatcher(project.path('pubspec.yaml')).events.listen(onChange),
      );
    }

    final done = Completer<int>();
    Future<void> quit() async {
      if (done.isCompleted) return;
      logger.info('\nStopping hub…');
      beacon.stop();
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
      await server.stop();
      await mirrorServer?.stop();
      if (snapshots.existsSync()) snapshots.deleteSync(recursive: true);
      _restoreTerminal();
      done.complete(0);
    }

    _listenForKeys(onRebuild: build, onQuit: quit);
    subscriptions.add(ProcessSignal.sigint.watch().listen((_) => quit()));

    unawaited(build());
    return done.future;
  }

  /// Pairs and approves phones where needed, then starts the mirror.
  Future<MirrorServer> _startMirror() async {
    final adb = Adb.locate();
    final store = AccessStore.user();
    await QrPairing.connectPaired(adb);
    if ((await findPhones(adb)).isEmpty && stdin.hasTerminal) {
      await pairPhones(adb, store);
    }
    if (stdin.hasTerminal) {
      for (final phone in await findPhones(adb)) {
        await askApproval(store, phone);
      }
    }
    final server = MirrorServer(adb: adb, store: store);
    try {
      await server.start();
    } on SocketException catch (e) {
      throw DeviceException('Could not start the mirror: ${e.message}');
    }
    return server;
  }

  Future<void> _installOnPhones(
    MirrorServer mirror,
    FlutterProject project,
    File apk,
  ) async {
    final package = latestBuild(project)?.package;
    if (package == null) {
      logger.error('The application id of this build was not found.');
      return;
    }
    try {
      final phones = (await findPhones(
        mirror.adb,
      )).where(mirror.store.isApproved).toList();
      if (phones.isEmpty) logger.warn('No approved phone is connected.');
      await Future.wait([
        for (final phone in phones)
          () async {
            try {
              await phone.install(apk.path);
              await phone.launch(package);
              logger.success('Running on ${phone.name}');
            } on DeviceException catch (e) {
              logger.error(e.message);
            }
          }(),
      ]);
    } on DeviceException catch (e) {
      logger.error(e.message);
    }
  }

  Future<int> _runWeb(FlutterProject project, String host, int port) async {
    if (!project.hasWeb) {
      logger.error(
        'This project has no web/ folder. Add one with '
        '`flutter create --platforms=web .`',
      );
      return 66;
    }

    final url = 'http://$host:$port';
    _printBanner(project, url, mode: 'web (open in the phone browser)');
    logger.info(
      logger.dim(
        'Starting flutter run -d web-server. Flutter keys (R, q) work below.\n',
      ),
    );

    final process = await Process.start(
      'flutter',
      [
        'run',
        '-d',
        'web-server',
        '--web-hostname',
        '0.0.0.0',
        '--web-port',
        '$port',
      ],
      workingDirectory: project.root.path,
      mode: ProcessStartMode.inheritStdio,
      runInShell: Platform.isWindows,
    );
    return process.exitCode;
  }

  void _printBanner(
    FlutterProject project,
    String url, {
    required String mode,
  }) {
    logger
      ..info('')
      ..info(
        '  ${logger.bold('hub')} ${logger.dim('·')} ${project.name} ${logger.dim('($mode)')}',
      )
      ..info('');
    for (final line in renderTerminalQr(url).split('\n')) {
      if (line.isNotEmpty) logger.info('  $line');
    }
    logger
      ..info('')
      ..info(
        '  Scan with your phone camera. Phone and computer must be on the same Wi-Fi.',
      )
      ..info('  ${logger.cyan(url)}')
      ..info('')
      ..info(logger.dim('  r  rebuild   q  quit'))
      ..info('');
  }

  bool? _savedEchoMode;
  bool? _savedLineMode;

  void _listenForKeys({
    required Future<void> Function() onRebuild,
    required Future<void> Function() onQuit,
  }) {
    if (!stdin.hasTerminal) return;
    _savedEchoMode = stdin.echoMode;
    _savedLineMode = stdin.lineMode;
    stdin
      ..echoMode = false
      ..lineMode = false;
    terminalInput.listen((bytes) {
      for (final byte in bytes) {
        final key = String.fromCharCode(byte).toLowerCase();
        if (key == 'r') onRebuild();
        if (key == 'q') onQuit();
      }
    });
  }

  void _restoreTerminal() {
    if (!stdin.hasTerminal) return;
    if (_savedLineMode != null) stdin.lineMode = _savedLineMode!;
    if (_savedEchoMode != null) stdin.echoMode = _savedEchoMode!;
  }
}
