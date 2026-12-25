import 'dart:io';

import 'package:args/command_runner.dart';

import '../device/adb.dart';
import '../flutter_tool.dart';
import '../logger.dart';
import '../network.dart';
import '../project.dart';
import '../shell_integration.dart';
import '../version.dart';

/// `hub doctor`: checks everything `hub run` needs.
class DoctorCommand extends Command<int> {
  @override
  String get name => 'doctor';

  @override
  String get description =>
      'Check that this computer and project are ready for hub.';

  @override
  Future<int> run() async {
    var problems = 0;
    logger.info('hub $hubVersion\n');

    final flutter = await flutterVersion();
    if (flutter != null) {
      logger.success(flutter);
    } else {
      problems++;
      logger.error('Flutter not found on PATH.');
    }

    final project = FlutterProject.find(Directory.current);
    if (project != null) {
      logger.success('Flutter project: ${project.name}');
      if (project.hasAndroid) {
        logger.success('Android target found (hub run)');
      } else {
        logger.warn('No android/ folder, `hub run` needs one.');
      }
      if (project.hasWeb) {
        logger.success('Web target found (hub run --web)');
      } else {
        logger.warn('No web/ folder, `hub run --web` needs one.');
      }
    } else {
      logger.warn('Not inside a Flutter project.');
    }

    final address = await findLanAddress();
    if (address != null) {
      logger.success('Local network address: $address');
    } else {
      problems++;
      logger.error('No local network address. Connect to Wi-Fi.');
    }

    if (locateAdb() != null) {
      logger.success('adb found (hub mirror, hub mcp)');
    } else {
      logger.warn(
        'No adb. `hub mirror` and `hub mcp` need Android platform-tools.',
      );
    }

    final shell = await ShellIntegration.detect();
    if (shell != null && shell.isInstalled) {
      logger.success('`flutter run hub` shortcut enabled');
    } else {
      logger.warn(
        '`flutter run hub` shortcut not enabled. Run `hub setup-shell`.',
      );
    }

    logger.info('');
    if (problems == 0) {
      logger.success('Ready. Run `hub run` in your project.');
      return 0;
    }
    logger.error('$problems problem(s) found.');
    return 1;
  }
}
