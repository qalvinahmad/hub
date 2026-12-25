import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:hub_flutter/src/device/access.dart';
import 'package:hub_flutter/src/device/adb.dart';
import 'package:hub_flutter/src/device/phone.dart';
import 'package:hub_flutter/src/flutter_tool.dart';
import 'package:hub_flutter/src/mcp/mcp_server.dart';
import 'package:hub_flutter/src/project.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

import 'fake_adb.dart';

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
  }) async {
    final channel = StreamChannelController<String>();
    HubMcpServer(
      channel.local,
      adb: Adb(adb),
      policy: AgentPolicy(store, packages: packages ?? {package}),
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
