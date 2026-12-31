<p align="center"><img src="assets/icon.png" width="96" alt="Flutter Hub icon" /></p>

# hub

[Website](https://qalvinahmad.github.io/hub/) | [pub.dev](https://pub.dev/packages/hub_flutter) | [Report a bug](https://github.com/qalvinahmad/hub/issues/new?template=bug_report.yml)

Run your Flutter app on a real phone over Wi-Fi. Type one command, scan the QR code with your phone camera, and install the app. No USB cable, no `adb pair`, no developer options.

![hub: build, scan, install](https://raw.githubusercontent.com/qalvinahmad/hub/main/.github/showcase/hub-promo.gif)

```
$ flutter run hub

  hub · my_app (debug APK)

  ███████████████████████████
  ██ ▄▄▄▄▄ █▀▄█▀ ▄█ ▄▄▄▄▄ ██
  ██ █   █ █▄▀▀▄▀██ █   █ ██
  ██ █▄▄▄█ █ ▄ █▀ █ █▄▄▄█ ██
  ...

  Scan with your phone camera. Phone and computer must be on the same Wi-Fi.
  http://192.168.1.10:8787/?t=Xk2...

  r  rebuild   q  quit

✓ Build #1 ready in 41s (18.2 MB). Tap "Install app" on your phone.
```

## Install

```bash
dart install hub_flutter
```

Requires Dart 3.11 or later (bundled with recent Flutter releases). Make sure Dart's global bin folder is on your `PATH` (the installer prints the exact folder if it is not). Then check your setup:

```bash
hub doctor
```

To try the latest code from GitHub before a release:

```bash
dart pub global activate --source git https://github.com/qalvinahmad/hub
```

## Enable `flutter run hub`

```bash
hub setup-shell
```

This adds a small `flutter` function to your shell startup file (`.zshrc`, `.bashrc`, fish `config.fish` or the PowerShell `$PROFILE`). It turns `flutter run hub` into `hub run`. Every other `flutter` command passes through unchanged.

```bash
hub setup-shell --print    # show the snippet without changing anything
hub setup-shell --remove   # undo
```

Flutter has no plugin system for its own commands, so this shortcut lives in your shell. `hub run` always works without it.

## Usage

Run inside a Flutter project:

```bash
flutter run hub            # or: hub run
```

1. hub builds a debug APK and starts a small server on your computer.
2. A QR code appears in the terminal. Scan it with the phone camera.
3. The page that opens has an **Install app** button. Android asks once to allow installs from your browser.
4. Edit your code. hub rebuilds when files in `lib/`, `assets/` or `pubspec.yaml` change, and the page on your phone shows the new build.

### Web preview

```bash
flutter run hub --web
```

Runs the app with `flutter run -d web-server` and shows a QR code that opens it in the phone browser. Nothing to install, and it works on iPhone too. Plugins that only exist on Android or iOS are not available in this mode.

### Options

| Option | Description |
| --- | --- |
| `--web` | Open the app in the phone browser instead of installing an APK. |
| `--release` | Build a release APK. |
| `--no-watch` | Do not rebuild on file changes. Press `r` to rebuild. |
| `-p, --port` | Port to serve on. Default `8787`; the next free port is used if taken. |
| `--host` | Address for the phone to use, if the detected one is wrong. |
| `--mirror` | Also mirror the phones, and install and open each build on them. |

## Mirror and control phones

hub can show the screens of your Android phones on the computer and let an agent such as Claude Code or Cursor test your app on them. Unlike `hub run`, this uses `adb`, so each phone needs developer options once:

- **Android 11 or later:** turn on **Wireless debugging**, run `hub pair`, then choose **Pair device with QR code** and scan. Repeat for each phone.
- **Older phones:** turn on **USB debugging** and connect a cable.
- Some brands also need **USB debugging (Security settings)** before they accept taps.

```bash
hub pair              # scan once per phone
hub allow             # approve the connected phones
hub mirror            # screens in the browser: click, drag, scroll, type
hub run --mirror      # all of it, and every build is installed and opened on the phones
```

The first mirror downloads the [scrcpy](https://github.com/Genymobile/scrcpy) server (Apache-2.0) and checks its SHA-256. The page needs a browser with WebCodecs, such as Chrome or Edge. On a Mac, [Hub for macOS](https://github.com/qalvinahmad/hub-macos) shows each phone in a window of its own.

- **Drop files on a phone.** An `.apk` is installed. Photos, videos and other files go to the phone's Download folder and appear in the gallery. Nothing on the phone is overwritten.
- **Frame rate.** **Auto** starts at 30 fps and moves between 15 and 60, depending on how well the phone, the network and the computer keep up. Each change interrupts the video for a moment. You can also pick a fixed rate up to 120. `hub mirror --max-fps 30` sets a limit.
- **Private** opens a second screen that only the computer shows, while someone else keeps using the phone. Choose an app there. It needs Android 10 or later and works best from Android 13. Some limits come from Android:
  - An app runs in one place at a time. Opening it on the private screen takes it off the phone's screen.
  - Closing the private screen, or changing its frame rate, closes its apps.
  - Sound, volume, notifications and the clipboard are shared with the phone, and some apps refuse to run there.

### Agents (MCP)

In Claude Code, inside your Flutter project:

```bash
claude mcp add hub -- hub mcp
```

In Cursor, `.cursor/mcp.json`:

```json
{ "mcpServers": { "hub": { "command": "hub", "args": ["mcp", "--project", "/path/to/my_app"] } } }
```

| Tools | What the agent can do |
| --- | --- |
| `devices` `screenshot` `ui_tree` `wait_for` | See the phones and what is on screen. |
| `start_recording` `stop_recording` | Record the screen as MP4, without sound, for up to three minutes. |
| `tap` `long_press` `swipe` `drag` `scroll` `type_text` `press_key` | Use the app, by text or by position. |
| `launch_app` `stop_app` `rebuild` | Open or close the app, or build and install it again. |
| `diagnostics` `logs` | Read overflows, Flutter exceptions, Java, Kotlin and native crashes, freezes and the app log. |
| `app_info` | Check version, ABIs, size by part, signer, permissions, and whether the phone runs your latest build. |
| `compare_devices` | Compare the same screen on several phones. |
| `clear_app_data` `uninstall_app` | Only after you confirm. |
| `apps` | List the apps on the phone. Needs `--any-app`. |
| `list_files` `pull_file` | Find and copy photos, videos and downloads. Needs `--files`. |

To let the agent use the whole phone instead of one app, and copy files from it:

```bash
claude mcp add --scope user hub -- hub mcp --any-app --files
```

It can then also see private things such as chats and notifications. Recordings, saved screenshots and copied files go to `Downloads/hub`; change that with `--save-to`.

On a Mac, the **Agents** tab of [Hub for macOS](https://github.com/qalvinahmad/hub-macos) does all of this with buttons.

While a **Private** screen is open, the agent works there and leaves the phone's own screen alone. It then uses screenshots and positions, because Android does not list the elements of a private screen, and it cannot record video. Keep the window open and not minimized.

What keeps you in control:

- Nothing works until you approve a phone with `hub allow`. `hub revoke` takes it back.
- `hub stop`, or **Stop agents** on the mirror page, blocks agents at once. Only you can run `hub resume`.
- Agents can only use the app of the current project. `hub mcp --package` adds one, `--any-app` lifts the limit.
- Agents cannot reach files on the phone without `--files`, and then only the shared storage. They can copy files, not change or delete them.
- A recording is thrown away when an app outside the session comes to the front, or when you stop agents.
- The MCP server uses stdio and the mirror listens on localhost with a token. Neither is open to the network.
- hub sends logs and screenshots only to the agent you connected, and masks common secrets in logs. Screenshots are not masked.

Limits: apps that block screenshots appear black. Flutter errors with widget and line come from debug builds made by hub, not from release builds or `flutter run`. iPhone is not supported.

## Commands

| Command | Description |
| --- | --- |
| `hub run` | Build, serve and show the QR code. |
| `hub pair` | Pair phones by QR code (Android 11 or later). |
| `hub allow`, `hub revoke` | Approve phones for mirroring and agents, or undo it. |
| `hub mirror` | Show and control the phones on this computer. |
| `hub mcp` | Start the MCP server for agents. |
| `hub stop`, `hub resume` | Block agents, or let them continue. |
| `hub doctor` | Check Flutter, the project and the network. |
| `hub setup-shell` | Enable the `flutter run hub` shortcut. |
| `hub --version` | Print the version. |

## Troubleshooting

**The phone cannot open the page.** Check that both devices are on the same Wi-Fi network. Some public and office networks block traffic between devices ("client isolation"); a phone hotspot works as a fallback. Allow incoming connections on the port (default 8787) in your computer's firewall.

**Wrong address in the QR code.** With VPNs or several network adapters, pass the right one: `hub run --host 192.168.1.10`.

**"App not installed" on Android.** A debug build cannot replace an installed build signed with a different key. Uninstall the old app first.

## How it works

`hub run` runs `flutter build apk`, then serves the APK from a local HTTP server. The QR code holds the server address and a random session token; requests without the token are refused. The page on the phone listens over a WebSocket and shows each new build as soon as it is ready.

While it runs, `hub run` also announces the computer and project name every two seconds on UDP port 8788, so [hub for Android](https://github.com/qalvinahmad/hub-android) can open its scanner by itself. The token is never part of it.

## Screenshots

The page on the phone follows the build live and offers each new APK as soon as it is ready. It follows the phone's light or dark theme.

| Building | Ready | Build failed |
| --- | --- | --- |
| ![Building](https://raw.githubusercontent.com/qalvinahmad/hub/main/.github/showcase/screenshots/phone-building-light.png) | ![Ready to install](https://raw.githubusercontent.com/qalvinahmad/hub/main/.github/showcase/screenshots/phone-ready-light.png) | ![Build failed](https://raw.githubusercontent.com/qalvinahmad/hub/main/.github/showcase/screenshots/phone-failed-dark.png) |

`hub run` in the terminal:

![hub run in a terminal](https://raw.githubusercontent.com/qalvinahmad/hub/main/.github/showcase/screenshots/terminal-run.png)

## Roadmap

- Hub companion app for Android: scan once, get updates without reinstalling.
- Hot reload on the phone through the companion app.
- iOS support.

## Tech stack

Dart · Flutter · shelf · WebSocket · QR code · CLI

## Documentation

- [Documentation](docs/README.md): features, platforms and how to try it
- [Changelog](CHANGELOG.md): what changed and when

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Bug reports with the output of `hub doctor` help the most.

## License

MIT. See [LICENSE](LICENSE).
