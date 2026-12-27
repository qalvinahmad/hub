import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:hub_flutter/src/device/access.dart';
import 'package:hub_flutter/src/device/adb.dart';
import 'package:hub_flutter/src/device/captures.dart';
import 'package:hub_flutter/src/device/phone.dart';
import 'package:hub_flutter/src/flutter_tool.dart';
import 'package:hub_flutter/src/mcp/mcp_server.dart';
import 'package:hub_flutter/src/mirror/mirror_server.dart';
import 'package:hub_flutter/src/project.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

import 'fake_adb.dart';
import 'fake_scrcpy.dart';

base class _ConfirmingClient extends MCPClient with ElicitationFormSupport {
  _ConfirmingClient(this.answer)
    : super(Implementation(name: 'test', version: '1'));

  final bool answer;
  final questions = <String>[];

  @override
  FutureOr<ElicitResult> handleElicitation(
    ElicitRequest request,
    ServerConnection connection,
  ) {
    questions.add(request.message);
    return ElicitResult(
      action: ElicitationAction.accept,
      content: {'confirm': answer},
    );
  }
}

const _screen = '''
<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<hierarchy rotation="0">
  <node text="" class="android.widget.Button" package="com.example.app" content-desc="Login" clickable="true" enabled="true" bounds="[40,300][1040,420]" />
</hierarchy>''';

void main() {
  const package = 'com.example.app';
  late Directory temp;
  late FakeAdb adb;
  late AccessStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_test_');
    store = AccessStore(Directory('${temp.path}/hub'));
    adb = FakeAdb()
      ..addPhone('S1', id: 'S1', maker: 'samsung', model: 'SM-A546E')
      ..on('uiautomator dump', _screen)
      ..on('screencap', [0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void approveAll() {
    for (final id in ['S1', 'S2']) {
      store.approve(Phone(adb, serial: id, id: id, name: id));
    }
  }

  Future<ServerConnection> connect({
    MCPClient? client,
    FlutterProject? project,
    Future<BuildResult> Function({required bool release})? builder,
    Set<String>? packages,
    bool anyApp = false,
    bool files = false,
  }) async {
    final channel = StreamChannelController<String>();
    HubMcpServer(
      channel.local,
      adb: Adb(adb),
      policy: AgentPolicy(
        store,
        packages: packages ?? {package},
        anyApp: anyApp,
      ),
      captures: CaptureFolder(Directory('${temp.path}/captures')),
      allowFiles: files,
      project: project,
      builder: builder,
    );
    final mcp = client ?? MCPClient(Implementation(name: 'test', version: '1'));
    final server = mcp.connectServer(channel.foreign);
    addTearDown(mcp.shutdown);
    await server.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: mcp.capabilities,
        clientInfo: mcp.implementation,
      ),
    );
    server.notifyInitialized();
    return server;
  }

  Future<(bool, String)> call(
    ServerConnection server,
    String tool, [
    Map<String, Object?> arguments = const {},
  ]) async {
    final result = await server.callTool(
      CallToolRequest(name: tool, arguments: arguments),
    );
    final text = [
      for (final content in result.content)
        if (content.isText) (content as TextContent).text else '<image>',
    ].join('\n');
    return (result.isError != true, text);
  }

  Iterable<String> inputs() =>
      adb.lines.where((line) => line.contains('shell input'));

  test('does not reveal another app that appears during a read', () async {
    approveAll();
    adb.on('uiautomator dump', _screen.replaceAll(package, 'com.bank'));
    final server = await connect();
    final (_, tree) = await call(server, 'ui_tree');
    expect(tree, isNot(contains('Login')));
    final (ok, tap) = await call(server, 'tap', {'text': 'Login'});
    expect(ok, isFalse);
    expect(tap, isNot(contains('Visible: "')));
    expect(inputs(), isEmpty);
  });

  test('offers no shell, and marks the tools that delete', () async {
    final server = await connect();
    final tools = (await server.listTools()).tools;
    final names = tools.map((t) => t.name);
    expect(names, containsAll(['devices', 'tap', 'rebuild', 'diagnostics']));
    expect(names.where((n) => n.contains('shell')), isEmpty);
    expect(
      [
        for (final t in tools)
          if (t.toolAnnotations?.destructiveHint == true) t.name,
      ],
      ['clear_app_data', 'uninstall_app'],
    );
  });

  test('does nothing before the user approves the phone', () async {
    final server = await connect();
    for (final tool in ['screenshot', 'ui_tree', 'diagnostics', 'app_info']) {
      final (ok, text) = await call(server, tool);
      expect(ok, isFalse, reason: tool);
      expect(text, contains('hub allow'), reason: tool);
    }
    expect(
      (await call(server, 'tap', {'device': 'S1', 'x': 1, 'y': 1})).$1,
      isFalse,
    );
    expect(inputs(), isEmpty);
    expect(adb.lines.where((l) => l.contains('screencap')), isEmpty);
    // Listing works, so the agent can tell the user what to approve.
    final (ok, text) = await call(server, 'devices');
    expect(ok, isTrue);
    expect(text, contains('"approved":false'));
  });

  test('taps by text and records the action for the mirror', () async {
    approveAll();
    final server = await connect();
    final (ok, text) = await call(server, 'tap', {'text': 'login'});
    expect(ok, isTrue, reason: text);
    expect(inputs(), ['-s S1 shell input tap 540 360']);
    expect(store.recentActivity()?.action, 'tap "Login"');
    expect((await call(server, 'screenshot')).$2, '<image>');
  });

  List<String> captures() {
    final folder = Directory('${temp.path}/captures');
    if (!folder.existsSync()) return [];
    return [for (final f in folder.listSync()) f.uri.pathSegments.last]..sort();
  }

  test('records while the agent uses the app, then saves the video', () async {
    approveAll();
    adb.pulled = utf8.encode('video');
    final server = await connect();
    expect((await call(server, 'stop_recording')).$1, isFalse);
    final (started, message) = await call(server, 'start_recording', {
      'seconds': 20,
    });
    expect(started, isTrue, reason: message);
    expect(adb.lines.join('\n'), contains('screenrecord --time-limit 20 '));
    expect((await call(server, 'start_recording')).$1, isFalse);
    expect((await call(server, 'tap', {'text': 'login'})).$1, isTrue);

    final (ok, text) = await call(server, 'stop_recording');
    expect(ok, isTrue, reason: text);
    expect(text, contains('.mp4'));
    expect(captures().single, startsWith('Samsung SM-A546E '));
    expect(adb.lines.last, contains('shell rm -f /data/local/tmp/hub-'));
  });

  test('throws the video away when another app comes to the front', () async {
    approveAll();
    adb.pulled = utf8.encode('video');
    final server = await connect();
    expect((await call(server, 'start_recording')).$1, isTrue);
    adb.on(
      'dumpsys window |',
      'mCurrentFocus=Window{1 u0 com.bank/com.bank.Main}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final (ok, text) = await call(server, 'stop_recording');
    expect(ok, isFalse);
    expect(text, contains('thrown away'));
    expect(captures(), isEmpty);
    expect(adb.lines.where((l) => l.contains(' pull ')), isEmpty);
  });

  test('stop ends a running recording', () async {
    approveAll();
    final server = await connect(anyApp: true);
    expect((await call(server, 'start_recording')).$1, isTrue);
    store.stop();
    await adb.process!.exitCode.timeout(const Duration(seconds: 5));
    store.resume();
    expect((await call(server, 'stop_recording')).$1, isFalse);
  });

  test('saves a screenshot only when asked', () async {
    approveAll();
    final server = await connect();
    await call(server, 'screenshot');
    expect(captures(), isEmpty);
    final (_, text) = await call(server, 'screenshot', {'save': true});
    expect(text, contains('.png'));
    expect(captures(), hasLength(1));
  });

  test('offers files and other apps only when the user allowed it', () async {
    approveAll();
    final limited = await connect();
    final names = (await limited.listTools()).tools.map((t) => t.name);
    for (final name in ['list_files', 'pull_file', 'apps']) {
      expect(names, isNot(contains(name)));
    }

    adb
      ..pulled = [0xFF, 0xD8]
      ..on(
        'find ',
        '100 1700000000 regular file|/sdcard//DCIM/old.jpg\n'
            '200 1800000000 regular file|/sdcard//DCIM/new.jpg\n'
            '4096 1600000000 directory|/sdcard//DCIM/Camera\n',
      )
      ..on(
        'query-activities',
        '3 activities found:\n  com.b/.Main\n  com.a/com.a.X\n',
      );
    final server = await connect(anyApp: true, files: true);
    expect((await call(server, 'apps')).$2, '[\n"com.a",\n"com.b"\n]');

    final (_, list) = await call(server, 'list_files', {
      'folder': '/storage/emulated/0/DCIM',
      'limit': 2,
    });
    expect(list.indexOf('new.jpg'), lessThan(list.indexOf('old.jpg')));
    expect(list, contains('1 more not shown'));

    for (var i = 0; i < 2; i++) {
      final (ok, text) = await call(server, 'pull_file', {
        'path': '/sdcard/DCIM/new.jpg',
      });
      expect(ok, isTrue, reason: text);
      expect(text, contains('<image>'));
    }
    expect(captures(), ['new (2).jpg', 'new.jpg']);

    adb.calls.clear();
    for (final path in ['/data/data/x', '/sdcard/../data/x', 'DCIM/a.jpg']) {
      final (ok, text) = await call(server, 'pull_file', {'path': path});
      expect(ok, isFalse, reason: path);
      expect(text, contains('outside the shared storage'));
    }
    expect(adb.calls, isEmpty);
  });

  test('names what is visible when nothing matches', () async {
    approveAll();
    final server = await connect();
    final (ok, text) = await call(server, 'wait_for', {
      'text': 'Sign up',
      'seconds': 1,
    });
    expect(ok, isFalse);
    expect(text, contains('Visible: "Login"'));
  });

  test('stays inside the app under development', () async {
    approveAll();
    adb.on(
      'dumpsys window |',
      'mCurrentFocus=Window{1 u0 com.bank/com.bank.Main}',
    );
    final server = await connect();
    for (final (tool, arguments) in <(String, Map<String, Object?>)>[
      ('screenshot', {}),
      ('ui_tree', {}),
      ('tap', {'x': 5, 'y': 5}),
      ('type_text', {'text': 'hi'}),
      ('launch_app', {'package': 'com.bank'}),
      ('logs', {'package': 'com.bank'}),
    ]) {
      final (ok, text) = await call(server, tool, arguments);
      expect(ok, isFalse, reason: tool);
      expect(text, contains('outside this session'), reason: tool);
    }
    expect(inputs(), isEmpty);
    // Leaving the other app is fine.
    expect((await call(server, 'press_key', {'key': 'HOME'})).$1, isTrue);
  });

  test('works on the private screen while the user has one open', () async {
    approveAll();
    final scrcpy = await FakeScrcpy.start(adb);
    final mirror = MirrorServer(
      adb: Adb(adb),
      store: store,
      screenServer: File('${temp.path}/server')..writeAsStringSync('x'),
    );
    await mirror.start(port: 0);
    addTearDown(() async {
      await mirror.stop();
      await scrcpy.close();
    });
    final page = await WebSocket.connect(
      'ws://127.0.0.1:${mirror.port}/screen/S1?t=${mirror.token}&private=1',
    );
    page.listen((message) {
      if (message == '{"type":"snapshot"}') {
        page.add('{"type":"snapshot","png":"AQI="}');
      }
    });
    await eventually(() => store.privateScreens().isNotEmpty);
    // The user has a banking app open on the phone itself.
    adb
      ..on(
        'dumpsys window |',
        '  mCurrentFocus=Window{1 u0 com.bank/com.bank.M}\n',
      )
      ..on(
        'dumpsys window displays',
        '  Display: mDisplayId=0\n  mCurrentFocus=Window{1 u0 com.bank/com.bank.M}\n'
            '  Display: mDisplayId=7\n  mCurrentFocus=Window{2 u0 $package/$package.M}\n',
      );

    final server = await connect();
    expect((await call(server, 'devices')).$2, contains('"screen":"private"'));
    final shot = await call(server, 'screenshot');
    expect(shot, (true, '<image>'));
    await call(server, 'tap', {'x': 5, 'y': 6});
    expect(adb.lines, contains('-s S1 shell input -d 7 tap 5 6'));
    for (final (tool, args) in [
      ('ui_tree', <String, Object?>{}),
      ('start_recording', <String, Object?>{}),
      ('press_key', {'key': 'HOME'}),
    ]) {
      expect((await call(server, tool, args)).$1, isFalse, reason: tool);
    }

    adb.calls.clear();
    await page.close();
    await eventually(() => store.privateScreens().isEmpty);
    final closed = await call(server, 'tap', {'x': 5, 'y': 6});
    expect(closed.$2, contains('was closed'));
    expect(adb.lines.where((l) => l.contains(' input ')), isEmpty);
  });

  test('stop blocks every tool until the user resumes', () async {
    approveAll();
    final server = await connect();
    store.stop();
    final (ok, text) = await call(server, 'tap', {'x': 5, 'y': 5});
    expect(ok, isFalse);
    expect(text, contains('stopped agent control'));
    expect(inputs(), isEmpty);
    store.resume();
    expect((await call(server, 'tap', {'x': 5, 'y': 5})).$1, isTrue);
  });

  test('refuses arguments that do not fit the schema', () async {
    approveAll();
    final server = await connect();
    for (final (tool, arguments) in <(String, Map<String, Object?>)>[
      ('tap', {'x': '1; id', 'y': 1}),
      ('tap', {'x': 5000, 'y': 1}),
      ('launch_app', {'package': 'com.a; id'}),
      ('press_key', {'key': '4; id'}),
      ('scroll', {'direction': 'sideways'}),
    ]) {
      expect((await call(server, tool, arguments)).$1, isFalse, reason: tool);
    }
    expect(inputs(), isEmpty);
  });

  group('deleting data', () {
    test('is refused when the client cannot ask the user', () async {
      approveAll();
      final server = await connect();
      expect((await call(server, 'uninstall_app')).$1, isFalse);
      expect(adb.lines.where((l) => l.contains('uninstall')), isEmpty);
    });

    test('follows the answer of the user', () async {
      approveAll();
      adb.on('pm clear', 'Success');
      final no = _ConfirmingClient(false);
      expect(
        (await call(await connect(client: no), 'clear_app_data')).$1,
        isFalse,
      );
      expect(no.questions.single, contains(package));
      expect(adb.lines.where((l) => l.contains('pm clear')), isEmpty);

      final yes = _ConfirmingClient(true);
      expect(
        (await call(await connect(client: yes), 'clear_app_data')).$1,
        isTrue,
      );
      expect(adb.lines, contains('-s S1 shell pm clear $package'));
    });
  });

  group('with two phones', () {
    setUp(() {
      adb.addPhone('S2', id: 'S2', maker: 'ITEL', model: 'itel A665L');
      approveAll();
    });

    test('asks which phone to use', () async {
      final server = await connect();
      final (ok, text) = await call(server, 'ui_tree');
      expect(ok, isFalse);
      expect(text, allOf(contains('Samsung SM-A546E'), contains('itel A665L')));
      expect((await call(server, 'ui_tree', {'device': 'itel'})).$1, isTrue);
    });

    test('compares what they show', () async {
      adb.on(
        '-s S2 exec-out uiautomator',
        _screen.replaceAll('Login', 'Masuk'),
      );
      final server = await connect();
      final (ok, text) = await call(server, 'compare_devices');
      expect(ok, isTrue, reason: text);
      final json =
          jsonDecode(text.substring(0, text.lastIndexOf(']') + 1)) as List;
      expect((json[0] as Map)['textsOnlyHere'], ['Login']);
      expect((json[1] as Map)['textsOnlyHere'], ['Masuk']);
      expect('<image>'.allMatches(text), hasLength(2));
    });

    test('rebuild installs and opens the app on both', () async {
      final apk = File(
        '${temp.path}/build/app/outputs/flutter-apk/app-debug.apk',
      )..createSync(recursive: true);
      File('${temp.path}/build/app/outputs/apk/debug/output-metadata.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"applicationId": "$package"}');
      final server = await connect(
        project: FlutterProject(temp, 'app'),
        builder: ({required release}) async => BuildResult.success(apk),
        packages: {},
      );
      adb.on(
        'query-activities',
        '1 activities found:\n  priority=0 match=0x108000\n  $package/.Main\$A\n',
      );
      final (ok, text) = await call(server, 'rebuild');
      expect(ok, isTrue, reason: text);
      for (final serial in ['S1', 'S2']) {
        expect(adb.lines, contains('-s $serial install -r ${apk.path}'));
        expect(
          adb.lines.where((l) => l.startsWith('-s $serial shell am start')),
          [endsWith("-n '$package/.Main\$A' 2>&1")],
        );
      }
    });
  });
}
