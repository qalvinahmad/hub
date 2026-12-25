import 'dart:io';

import 'package:args/command_runner.dart';

import 'commands/device_commands.dart';
import 'commands/doctor_command.dart';
import 'commands/run_command.dart';
import 'commands/setup_shell_command.dart';
import 'version.dart';

/// Entry point for the `hub` executable.
class HubCommandRunner extends CommandRunner<int> {
  HubCommandRunner()
    : super(
        'hub',
        'Run your Flutter app on a real phone over Wi-Fi by scanning a QR code.',
      ) {
    argParser.addFlag(
      'version',
      negatable: false,
      help: 'Print the hub version.',
    );
    addCommand(RunCommand());
    addCommand(PairCommand());
    addCommand(AllowCommand());
    addCommand(RevokeCommand());
    addCommand(MirrorCommand());
    addCommand(McpCommand());
    addCommand(StopCommand());
    addCommand(ResumeCommand());
    addCommand(DoctorCommand());
    addCommand(SetupShellCommand());
  }

  @override
  Future<int> run(Iterable<String> args) async {
    try {
      final results = parse(args);
      if (results['version'] == true) {
        stdout.writeln('hub $hubVersion');
        return 0;
      }
      return await runCommand(results) ?? 0;
    } on UsageException catch (e) {
      stderr
        ..writeln(e.message)
        ..writeln()
        ..writeln(e.usage);
      return 64;
    }
  }
}
