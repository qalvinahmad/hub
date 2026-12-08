## 0.1.1

- Update to `qr` 4.x (requires Dart 3.11 or later).
- Add a usage example and API docs for `FlutterProject`.

## 0.1.0

- `hub run`: builds a debug or release APK, serves it over the local network and shows a QR code in the terminal.
- Rebuilds on changes in `lib/`, `assets/` and `pubspec.yaml`, and updates the page on the phone.
- `hub run --web`: opens the app in the phone browser through `flutter run -d web-server`.
- `hub setup-shell`: enables `flutter run hub` as a shortcut for `hub run`.
- `hub doctor`: checks Flutter, the project and the network.
