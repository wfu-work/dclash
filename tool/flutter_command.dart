import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Runs one Flutter command while holding a repository-wide process lock.
///
/// Hook overrides are written strictly inside the lock into
/// `.dart_tool/dclash_hook_overrides.json` and cleaned up on exit so concurrent
/// commands never race and git-tracked `pubspec.yaml` is never mutated.
Future<int> runFlutter(
  List<String> arguments, {
  Map<String, Object?>? hookOverrides,
}) async {
  final lockDirectory = Directory('.dart_tool');
  await lockDirectory.create(recursive: true);
  final lockFile = File(
    '${lockDirectory.path}${Platform.pathSeparator}flutter-command.lock',
  );
  final overridesFile = File(
    '${lockDirectory.path}${Platform.pathSeparator}dclash_hook_overrides.json',
  );
  final lock = await lockFile.open(mode: FileMode.writeOnlyAppend);
  try {
    await lock.lock(FileLock.blockingExclusive);
    if (hookOverrides != null) {
      await overridesFile.writeAsString(jsonEncode(hookOverrides));
    } else if (await overridesFile.exists()) {
      await overridesFile.delete();
    }
    final executable = Platform.environment['DCLASH_FLUTTER']?.trim();
    final flutter = executable == null || executable.isEmpty
        ? (Platform.isWindows ? 'flutter.bat' : 'flutter')
        : executable;
    final process = await Process.start(
      flutter,
      arguments,
      mode: ProcessStartMode.inheritStdio,
      runInShell: Platform.isWindows,
    );
    final signals = <StreamSubscription<ProcessSignal>>[];
    try {
      for (final signal in [
        ProcessSignal.sigint,
        if (!Platform.isWindows) ProcessSignal.sigterm,
      ]) {
        signals.add(signal.watch().listen((_) => process.kill(signal)));
      }
      return await process.exitCode;
    } finally {
      for (final signal in signals) {
        await signal.cancel();
      }
    }
  } finally {
    if (await overridesFile.exists()) {
      try {
        await overridesFile.delete();
      } on FileSystemException {
        // Best-effort cleanup of gitignored override file.
      }
    }
    await lock.unlock();
    await lock.close();
  }
}

Future<void> main(List<String> arguments) async {
  exitCode = await runFlutter(arguments);
}
