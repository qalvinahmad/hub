import 'dart:io';

import 'package:hub_flutter/hub_flutter.dart';

Future<void> main(List<String> arguments) async {
  final exitCode = await HubCommandRunner().run(arguments);
  await Future.wait([stdout.flush(), stderr.flush()]);
  exit(exitCode);
}
