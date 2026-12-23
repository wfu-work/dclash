import 'dart:io';

import 'flutter_command.dart' as flutter_command;

Future<void> main(List<String> arguments) async {
  exitCode = await flutter_command.runFlutter(
    ['test', ...arguments],
    hookOverrides: const {
      'setup': {'build_assets': false},
      'rust_api': {'build_assets': false},
    },
  );
}
