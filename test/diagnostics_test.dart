import 'package:hub_flutter/src/device/diagnostics.dart';
import 'package:hub_flutter/src/device/phone.dart';
import 'package:hub_flutter/src/device/redact.dart';
import 'package:test/test.dart';

import 'fake_adb.dart';

const _log = '''
--------- beginning of main
12-25 10:00:00.000  1000  1100 I ActivityManager: Start proc 4242:com.example.app/u0a99 for next-top-activity {com.example.app/com.example.app.MainActivity}
12-25 10:00:01.000  4242  4260 I flutter : ══╡ EXCEPTION CAUGHT BY RENDERING LIBRARY ╞═════════════════════════════════
12-25 10:00:01.000  4242  4260 I flutter : The following assertion was thrown during layout:
12-25 10:00:01.000  4242  4260 I flutter : A RenderFlex overflowed by 240 pixels on the right.
12-25 10:00:01.000  4242  4260 I flutter :
12-25 10:00:01.000  4242  4260 I flutter : The relevant error-causing widget was:
12-25 10:00:01.000  4242  4260 I flutter :   Row Row:file:///home/me/my%20app/lib/main.dart:88:19
12-25 10:00:01.000  4242  4260 I flutter :
12-25 10:00:01.000  4242  4260 I flutter : ════════════════════════════════════════════════════════════════════════════
12-25 10:00:02.000  4242  4260 I flutter : Another exception was thrown: A RenderFlex overflowed by 13 pixels on the bottom.
12-25 10:00:02.100  4242  4260 I flutter : Another exception was thrown: A RenderFlex overflowed by 13 pixels on the bottom.
12-25 10:00:03.000  4242  4260 E flutter : [ERROR:flutter/runtime/dart_vm_initializer.cc(41)] Unhandled Exception: Bad state: no session
12-25 10:00:03.000  4242  4260 E flutter : #0      login (package:my_app/login.dart:12:5)
12-25 10:00:03.000  4242  4260 E flutter : <asynchronous suspension>
12-25 10:00:04.000  4242  4242 E AndroidRuntime: FATAL EXCEPTION: main
12-25 10:00:04.000  4242  4242 E AndroidRuntime: Process: com.example.app, PID: 4242
12-25 10:00:04.000  4242  4242 E AndroidRuntime: java.lang.IllegalStateException: boom
12-25 10:00:04.000  4242  4242 E AndroidRuntime: 	at com.example.app.MainActivity.onCreate(MainActivity.kt:20)
12-25 10:00:05.000  1000  1100 I ActivityManager: Process com.example.app (pid 4242) has died: fg  TOP
12-25 10:00:06.000  5000  5000 F libc    : Fatal signal 6 (SIGABRT), code -1 (SI_QUEUE) in tid 5000 (example.app), pid 5000 (example.app)
12-25 10:00:06.100  5050  5050 F DEBUG   : *** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***
12-25 10:00:06.100  5050  5050 F DEBUG   : pid: 5000, tid: 5000, name: example.app  >>> com.example.app <<<
12-25 10:00:06.100  5050  5050 F DEBUG   : signal 6 (SIGABRT), code -1 (SI_QUEUE), fault addr --------
12-25 10:00:06.100  5050  5050 F DEBUG   :       #00 pc 0000000000089b0c  /apex/com.android.runtime/lib64/bionic/libc.so (abort+164)
12-25 10:00:07.000  1000  1100 E ActivityManager: ANR in com.example.app (com.example.app/.MainActivity)
12-25 10:00:07.000  1000  1100 E ActivityManager: Reason: Input dispatching timed out
12-25 10:00:08.000  6000  6000 E AndroidRuntime: FATAL EXCEPTION: main
12-25 10:00:08.000  6000  6000 E AndroidRuntime: Process: com.other.app, PID: 6000
12-25 10:00:08.000  6000  6000 E AndroidRuntime: java.lang.RuntimeException: not ours
''';

void main() {
  test('groups the problems of one app', () async {
    final adb = FakeAdb()
      ..on('logcat', _log)
      ..on('pidof', '7000\n');
    final phone = Phone(adb, serial: 'S', id: 'S', name: 'Phone');
    final log = await readAppLog(
      phone,
      'com.example.app',
      projectRoot: '/home/me/my app',
    );
    expect(log.running, isTrue);
    expect(log.findings.map((f) => f.kind), [
      FindingKind.overflow,
      FindingKind.overflow,
      FindingKind.dartError,
      FindingKind.javaCrash,
      FindingKind.nativeCrash,
      FindingKind.anr,
    ]);

    final overflow = log.findings.first;
    expect(overflow.widget, 'Row');
    expect(overflow.location, 'lib/main.dart:88:19');
    expect((overflow.pixels, overflow.edge), (240, 'right'));
    expect(
      overflow.title,
      'A RenderFlex overflowed by 240 pixels on the right.',
    );
    expect(log.findings[1].count, 2);
    expect(log.findings[2].title, 'Bad state: no session');
    expect(log.findings[2].lines, hasLength(2));
    expect(log.findings[3].title, contains('IllegalStateException: boom'));
    expect(log.findings[4].title, startsWith('signal 6 (SIGABRT)'));
  });

  test("reads Android's exit reasons", () {
    final exits = parseExitInfo('''
  package: com.example.app
    Historical Process Exit for uid=10099
        ApplicationExitInfo #0:
          timestamp=2026-12-25 10:00:07.123 pid=4242 realUid=10099 packageUid=10099 definingUid=10099 user=0
          process=com.example.app reason=6 (ANR) subreason=0 (UNKNOWN) status=0
          importance=100 pss=0.00 rss=0.00 description=user request after error state=empty trace=null
        ApplicationExitInfo #1:
          timestamp=2026-12-25 09:00:07.123 pid=4100 realUid=10099 packageUid=10099 definingUid=10099 user=0
          process=com.example.app reason=4 (APP CRASH(EXCEPTION)) subreason=0 (UNKNOWN) status=0
          importance=100 pss=0.00 rss=0.00 description=crash state=empty trace=null
''');
    expect(exits.map((e) => e.reason), ['ANR', 'APP CRASH(EXCEPTION)']);
    expect(exits.first.description, 'user request after error');
  });

  test('hides common secrets and leaves other text alone', () {
    for (final (input, secret) in [
      ('Authorization: Bearer abcdef123456', 'abcdef123456'),
      ('GET /?access_token=examplevalue&x=1', 'examplevalue'),
      ('{"password": "example value", "a": 1}', 'example value'),
      ('postgres://me:examplepw@db/x', 'examplepw'),
      ('jwt eyJhbGciOiJI.eyJzdWIiOiIx.c2lnbmF0dXJl', 'eyJzdWIi'),
    ]) {
      expect(redact(input), isNot(contains(secret)), reason: input);
      expect(redact(input), contains('[hidden]'));
    }
    const plain = 'A RenderFlex overflowed by 240 pixels on the right.';
    expect(redact(plain), plain);
  });
}
