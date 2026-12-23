import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'build.dart';
import 'error.dart';
import 'logging.dart';
import 'target.dart';

typedef CoreBuildFunction = Future<BuildReport> Function(BuildRequest request);

final _log = Logger('setup_hooks');

/// Path to the lock-managed hook override file written by `tool/test.dart` and
/// `tool/build.dart` so commands never rewrite git-tracked `pubspec.yaml`.
String hookOverridesPath(String rootDir) =>
    p.join(rootDir, '.dart_tool', 'dclash_hook_overrides.json');

Map<String, Object?>? readHookOverrides(String rootDir, String packageName) {
  final file = File(hookOverridesPath(rootDir));
  if (!file.existsSync()) return null;
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map) return null;
  final scoped = decoded[packageName];
  if (scoped is Map) {
    return scoped.map((key, value) => MapEntry('$key', value));
  }
  return decoded.map((key, value) => MapEntry('$key', value));
}

/// CI and `tool/test.dart` disable native builds via `build_assets: false`
/// (either in `pubspec.yaml` user-defines or `.dart_tool/dclash_hook_overrides.json`).
bool buildsAssets(BuildInput input, {String? rootDir}) {
  if (input.userDefines['build_assets'] == false) return false;
  if (rootDir != null) {
    final overrides = readHookOverrides(rootDir, 'setup');
    if (overrides != null && overrides['build_assets'] == false) return false;
  }
  return true;
}

final class CoreBuilder implements Builder {
  const CoreBuilder({
    CoreBuildFunction build = buildPlatform,
    Architecture? hostArchitecture,
  }) : _build = build,
       _hostArchitecture = hostArchitecture;

  final CoreBuildFunction _build;
  final Architecture? _hostArchitecture;

  @override
  Future<void> run({
    required BuildInput input,
    required BuildOutputBuilder output,
    Logger? logger,
  }) async {
    try {
      await _run(input: input, output: output);
    } finally {
      closeLogging();
    }
  }

  Future<void> _run({
    required BuildInput input,
    required BuildOutputBuilder output,
  }) async {
    final BuildReport report;
    String? rootDir;
    try {
      if (!buildsAssets(input)) {
        initLogging(logFile: hookLogPath(repositoryRoot(input)));
        _log.info(
          '=== ${DateTime.now().toIso8601String()} skipped: '
          'user-define build_assets=false pid $pid',
        );
        return;
      }
      final request = requestFor(input);
      if (request == null) return;
      rootDir = request.rootDir;
      final overridesFile = File(hookOverridesPath(rootDir));
      output.dependencies.add(overridesFile.uri);
      if (!buildsAssets(input, rootDir: rootDir)) {
        initLogging(logFile: hookLogPath(rootDir));
        _log.info(
          '=== ${DateTime.now().toIso8601String()} skipped: '
          'hook-override build_assets=false pid $pid',
        );
        return;
      }
      initLogging(logFile: hookLogPath(rootDir));
      _log.info(
        '=== ${DateTime.now().toIso8601String()} ${request.target} pid $pid',
      );
      report = await _build(request);
    } on BuildException catch (error, stackTrace) {
      throw BuildError(
        message: error.message,
        wrappedException: error,
        wrappedTrace: stackTrace,
      );
    } on CommandFailedException catch (error, stackTrace) {
      throw BuildError(
        message: error.toString(),
        wrappedException: error,
        wrappedTrace: stackTrace,
      );
    } on ProcessException catch (error, stackTrace) {
      throw InfraError(
        message: 'Cannot run ${error.executable}: ${error.message}',
        wrappedException: error,
        wrappedTrace: stackTrace,
      );
    } on FileSystemException catch (error, stackTrace) {
      throw InfraError(
        message: error.toString(),
        wrappedException: error,
        wrappedTrace: stackTrace,
      );
    }
    output.dependencies.addAll([
      for (final path in report.inputs) Uri.file(path),
      for (final path in report.outputDirectories) Uri.directory(path),
    ]);
  }

  BuildRequest? requestFor(BuildInput input) {
    if (!input.config.buildCodeAssets) return null;
    final code = input.config.code;
    // Android's Core is the gomobile AAR the :core Gradle module builds.
    final platform = switch (code.targetOS) {
      OS.linux => 'linux',
      OS.macOS => 'macos',
      OS.windows => 'windows',
      _ => null,
    };
    if (platform == null) return null;
    final goarch = switch (code.targetArchitecture) {
      Architecture.arm => 'arm',
      Architecture.arm64 => 'arm64',
      Architecture.x64 => 'amd64',
      final other => throw BuildException('No Core build for $platform $other'),
    };
    final target = Target.resolve(platform: platform, goarch: goarch);

    final host = _hostArchitecture ?? Architecture.current;
    if (code.targetOS == OS.macOS && code.targetArchitecture != host) {
      _log.info('Skipping non-host macOS slice: $target');
      return null;
    }

    final rootDir = repositoryRoot(input);
    return BuildRequest(
      rootDir: rootDir,
      harnessDir: p.join(p.fromUri(input.packageRoot), 'setup_hooks'),
      target: target,
    );
  }

  String repositoryRoot(BuildInput input) {
    final packageRoot = p.fromUri(input.packageRoot);
    final rootDir = p.normalize(p.join(packageRoot, '..', '..'));
    if (!Directory(p.join(rootDir, 'core')).existsSync() ||
        !File(p.join(rootDir, 'pubspec.yaml')).existsSync()) {
      throw InfraError(
        message:
            'The setup package must live at plugins/setup of the DClash '
            'repository; $rootDir has no core/ and pubspec.yaml',
      );
    }
    return rootDir;
  }
}
