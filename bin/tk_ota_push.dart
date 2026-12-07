import 'dart:io';

import 'package:tk_ota_push/src/cli/runner.dart';

/// Point d'entrée de la CLI : `dart run tk_ota_push ...` ou `tk-ota-push ...`.
Future<void> main(List<String> arguments) async {
  exitCode = await TkOtaPushRunner().run(arguments);
}
