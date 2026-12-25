# Contributing to hub

Thanks for helping. Bug reports from real phones and networks are the most useful contribution, so please open an issue even if you are not sure it is a bug.

## Reporting a bug

Use the [bug report form](https://github.com/qalvinahmad/hub/issues/new?template=bug_report.yml) and include the output of `hub doctor`.

## Working on the code

You need Dart 3.11 or later and Flutter on your `PATH`.

```bash
git clone https://github.com/<you>/hub
cd hub
dart pub get
dart pub global activate --source path .   # your local copy becomes `hub`
```

Before opening a pull request:

```bash
dart format .
dart analyze
dart test
```

In the pull request, describe what changed and how you tested it on a phone (device, OS, APK or web mode).

## Project layout

| Path | What it holds |
| --- | --- |
| `bin/hub.dart` | Entry point of the `hub` command |
| `lib/src/commands/` | One file per group of commands |
| `lib/src/device/` | adb, pairing, access rules, diagnostics, APK reading and the scrcpy protocol |
| `lib/src/mirror/` | Local server and page for `hub mirror` |
| `lib/src/mcp/` | Tools of `hub mcp` |
| `example/diagnostics_demo/` | App that overflows, crashes and freezes on purpose |
| `lib/src/dev_server.dart` | Local HTTP and WebSocket server |
| `lib/src/landing_page.dart` | Page shown on the phone |
| `lib/src/shell_integration.dart` | The `flutter run hub` shortcut |
| `docs/` | Website served by GitHub Pages |

## Website

The site at https://qalvinahmad.github.io/hub/ is the single file `docs/index.html`. Open it in a browser to preview changes.
