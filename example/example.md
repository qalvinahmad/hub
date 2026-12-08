# Using hub

Install the CLI once:

```bash
dart install hub_flutter
```

Inside any Flutter project with an `android/` folder:

```bash
hub run
```

Scan the QR code with your phone camera, then tap **Install app**. Save a file in `lib/` and the page on your phone offers the new build.

Open the app in the phone browser instead:

```bash
hub run --web
```

Enable the `flutter run hub` shortcut:

```bash
hub setup-shell
flutter run hub
```

Check your setup:

```bash
hub doctor
```
