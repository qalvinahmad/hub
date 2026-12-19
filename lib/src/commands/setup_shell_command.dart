import 'dart:io';

import 'package:args/command_runner.dart';

import '../logger.dart';
import '../shell_integration.dart';

/// `hub setup-shell`: adds a small `flutter` shell function so that
/// `flutter run hub` starts `hub run`.
class SetupShellCommand extends Command<int> {
  SetupShellCommand() {
    argParser
      ..addFlag(
        'print',
        negatable: false,
        help: 'Only print the snippet, do not change any file.',
      )
      ..addFlag(
        'remove',
        negatable: false,
        help: 'Remove the snippet from your shell startup file.',
      );
  }

  @override
  String get name => 'setup-shell';

  @override
  String get description =>
      'Enable `flutter run hub` as a shortcut for `hub run` in your shell.';

  @override
  Future<int> run() async {
    final shell = await ShellIntegration.detect();
    if (shell == null) {
      logger.error('Could not detect your shell. Use `hub run` directly.');
      return 69;
    }

    if (argResults!['print'] == true) {
      stdout.write(shell.snippet);
      return 0;
    }

    if (argResults!['remove'] == true) {
      if (shell.uninstall()) {
        logger.success('Removed the shortcut from ${shell.rcFile.path}.');
      } else {
        logger.info('The shortcut was not installed in ${shell.rcFile.path}.');
      }
      return 0;
    }

    shell.install();
    logger
      ..success('Added the `flutter run hub` shortcut to ${shell.rcFile.path}.')
      ..info('Open a new terminal, or run: ${logger.cyan(shell.reloadHint)}')
      ..info(
        logger.dim(
          'Other flutter commands are passed through unchanged. '
          'Undo with `hub setup-shell --remove`.',
        ),
      );
    return 0;
  }
}
