import 'dart:io';

import 'android_artifact_naming.dart';
import 'verify_macos_bundle.dart';
import 'flutter_command.dart' as flutter_command;

/// Builds a Flutter target with optional explicit native-hook configuration.
/// Run serially with other Flutter commands, including tool/test.dart.
Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty || arguments.first.startsWith('-')) {
    stderr.writeln(
      'Usage: dart tool/build.dart <target> '
      '[--isolated-cargo-home=<path>] [flutter build options]',
    );
    exitCode = 64;
    return;
  }
  await buildFlutter(arguments.first, arguments.skip(1).toList());
}

/// Passes an optional isolated Cargo home through a lock-managed override file
/// under `.dart_tool/` so git-tracked `pubspec.yaml` is never rewritten.
Future<void> buildFlutter(String target, List<String> arguments) async {
  const option = '--isolated-cargo-home=';
  final cargoOptions = arguments.where((value) => value.startsWith(option));
  if (cargoOptions.length > 1) {
    throw ArgumentError('Only one isolated Cargo home can be provided.');
  }
  final cargoOption = cargoOptions.firstOrNull;
  final flutterArguments = arguments
      .where((value) => !value.startsWith(option))
      .toList();
  Map<String, Object?>? hookOverrides;
  if (cargoOption != null) {
    final path = cargoOption.substring(option.length);
    if (path.isEmpty) {
      throw ArgumentError('An isolated Cargo home is required.');
    }
    final cargoHome = Directory(path).absolute;
    await cargoHome.create(recursive: true);
    hookOverrides = {
      'rust_api': {
        'cargo_home': cargoHome.uri.toString(),
        'cargo_isolated': true,
      },
    };
  }
  exitCode = await flutter_command.runFlutter([
    'build',
    target,
    ...flutterArguments,
  ], hookOverrides: hookOverrides);
  if (exitCode == 0 && target == 'macos') {
    await verifyBuiltMacOSBundle(flutterArguments);
  } else if (exitCode == 0 && (target == 'apk' || target == 'appbundle')) {
    await renameBuiltAndroidArtifacts(target, flutterArguments);
  }
}
