# Flutter Hub documentation

Open-source Dart CLI (pub.dev: hub_flutter) that runs a Flutter app on a real phone over Wi-Fi. Type flutter run hub, scan the QR code with the phone camera and install the build. No USB cable or adb pairing; rebuilds when you save.

## Contents

- [Try it](#try-it)
- [Features](#features)
- [Platforms and technology](#platforms-and-technology)
- [Source code](#source-code)

## Try it

- Open the [live demo](https://pub.dev/packages/hub_flutter) in a browser.
- To install it yourself, follow the steps in the [README](../README.md).
- Watch the [promo video](https://drive.google.com/file/d/1d0OdNdSAW5G9cYlkGD3lhANLuGn3g-jW/view).
- See the screenshots in the [README](../README.md).

## Features

- flutter run hub: builds a debug or release APK and prints a QR code in the terminal
- Local server guarded by a random session token; only the person who scans can download
- Phone page follows the build live over WebSocket and offers each new APK
- Rebuilds automatically on changes in lib/, assets/ and pubspec.yaml
- web mode opens the app in the phone browser, works on iPhone too
- hub doctor checks Flutter, the project targets and the network
- hub setup-shell adds the flutter run hub shortcut for zsh, bash, fish and PowerShell
- 160/160 pub.dev points, MIT licensed
- Coming in 0.2.0: hub mirror shows and controls phones on the computer
- Coming in 0.2.0: hub mcp lets AI agents such as Claude Code tap, type, take screenshots, record the screen and copy files, only on phones you approve

## Platforms and technology

| | |
|---|---|
| Version | 0.1.0 |
| Category | Developer Tools |
| Platforms | macOS, Windows, Linux, Android |
| Built with | Dart, Flutter, shelf, WebSocket, QR code, CLI |

## Source code

The source code is in this repository. [How it works](../README.md#how-it-works) explains the main steps.

Changes are listed in the [changelog](../CHANGELOG.md).
