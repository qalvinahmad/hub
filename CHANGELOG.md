## Unreleased

- `hub pair`, `hub allow` and `hub mirror`: show and control several Android phones on the computer. `hub run --mirror` also installs and opens each build on them.
- `hub mcp`: an MCP server that lets agents see and use your app on approved phones, read overflows, exceptions and crashes, and inspect the installed APK. `hub stop` blocks it at once.
- Serve each build from its own copy, so a phone that is still downloading an APK is not cut off when the next build overwrites Flutter's output.
- Add tests for the local server (session token, health check, APK download, WebSocket state), session tokens and the landing page.
- Update `lints` to 6.x and format with the current Dart formatter.

## 0.1.1

- Update to `qr` 4.x (requires Dart 3.11 or later).
- Add a usage example and API docs for `FlutterProject`.

## 0.1.0

- `hub run`: builds a debug or release APK, serves it over the local network and shows a QR code in the terminal.
- Rebuilds on changes in `lib/`, `assets/` and `pubspec.yaml`, and updates the page on the phone.
- `hub run --web`: opens the app in the phone browser through `flutter run -d web-server`.
- `hub setup-shell`: enables `flutter run hub` as a shortcut for `hub run`.
- `hub doctor`: checks Flutter, the project and the network.
