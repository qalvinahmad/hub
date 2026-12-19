import 'dart:io';

import 'package:path/path.dart' as p;

const _startMarker = '# >>> hub shell integration >>>';
const _endMarker = '# <<< hub shell integration <<<';

/// Shells hub can add the `flutter run hub` shortcut to.
enum ShellKind { posix, fish, powershell }

/// Where the shortcut lives and what it looks like for one shell.
class ShellIntegration {
  ShellIntegration(this.kind, this.rcFile);

  final ShellKind kind;
  final File rcFile;

  /// Picks the shell and its startup file for this computer.
  static Future<ShellIntegration?> detect() async {
    if (Platform.isWindows) {
      final profile = await _powershellProfile();
      if (profile == null) return null;
      return ShellIntegration(ShellKind.powershell, File(profile));
    }
    final home = Platform.environment['HOME'];
    if (home == null) return null;
    final shell = Platform.environment['SHELL'] ?? '';
    if (shell.endsWith('fish')) {
      return ShellIntegration(
        ShellKind.fish,
        File(p.join(home, '.config', 'fish', 'config.fish')),
      );
    }
    final rc = shell.endsWith('zsh') ? '.zshrc' : '.bashrc';
    return ShellIntegration(ShellKind.posix, File(p.join(home, rc)));
  }

  static Future<String?> _powershellProfile() async {
    for (final executable in ['pwsh', 'powershell']) {
      try {
        final result = await Process.run(executable, [
          '-NoProfile',
          '-Command',
          r'$PROFILE',
        ]);
        final path = '${result.stdout}'.trim();
        if (result.exitCode == 0 && path.isNotEmpty) return path;
      } on ProcessException {
        continue;
      }
    }
    return null;
  }

  /// The shell function that turns `flutter run hub ...` into `hub run ...`
  /// and passes every other flutter command through untouched.
  String get snippet {
    final body = switch (kind) {
      ShellKind.posix =>
        r'''
flutter() {
  if [ "$1" = "run" ] && [ "$2" = "hub" ]; then
    shift 2
    command hub run "$@"
  else
    command flutter "$@"
  fi
}''',
      ShellKind.fish =>
        r'''
function flutter
  if test (count $argv) -ge 2; and test "$argv[1]" = run; and test "$argv[2]" = hub
    command hub run $argv[3..-1]
  else
    command flutter $argv
  end
end''',
      ShellKind.powershell =>
        r'''
function flutter {
  if ($args.Count -ge 2 -and $args[0] -eq 'run' -and $args[1] -eq 'hub') {
    & hub run @($args | Select-Object -Skip 2)
  } else {
    & (Get-Command flutter -CommandType Application | Select-Object -First 1) @args
  }
}''',
    };
    return '$_startMarker\n'
        '# Lets you type `flutter run hub` as a shortcut for `hub run`.\n'
        '$body\n'
        '$_endMarker\n';
  }

  bool get isInstalled =>
      rcFile.existsSync() && rcFile.readAsStringSync().contains(_startMarker);

  /// Adds the snippet, replacing an older copy if there is one.
  void install() {
    final current = rcFile.existsSync()
        ? _withoutBlock(rcFile.readAsStringSync())
        : '';
    final separator = current.isEmpty || current.endsWith('\n') ? '' : '\n';
    rcFile.parent.createSync(recursive: true);
    rcFile.writeAsStringSync('$current$separator\n$snippet');
  }

  /// Removes the snippet. Returns false when it was not there.
  bool uninstall() {
    if (!isInstalled) return false;
    rcFile.writeAsStringSync(_withoutBlock(rcFile.readAsStringSync()));
    return true;
  }

  static String _withoutBlock(String content) {
    final pattern = RegExp(
      '\\n?${RegExp.escape(_startMarker)}[\\s\\S]*?${RegExp.escape(_endMarker)}\\n?',
    );
    final result = content
        .replaceAll(pattern, '\n')
        .replaceAll(RegExp(r'\n{2,}$'), '\n');
    return result.trim().isEmpty ? '' : result;
  }

  String get reloadHint => switch (kind) {
    ShellKind.posix || ShellKind.fish => 'source ${rcFile.path}',
    ShellKind.powershell => r'. $PROFILE',
  };
}
