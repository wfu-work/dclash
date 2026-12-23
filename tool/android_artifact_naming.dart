import 'dart:io';

/// Renames Flutter's generic Android build outputs (`app-arm64-v8a-release.apk`,
/// `app-release.apk`, `app-release.aab`, ...) to match dclash's cross-platform
/// release artifact naming (`dclash-<version>-android-<abi>.apk`).
Future<List<File>> renameBuiltAndroidArtifacts(
  String target,
  List<String> flutterArguments, {
  Directory? projectRoot,
}) async {
  if (target != 'apk' && target != 'appbundle') return const [];
  final root = projectRoot ?? Directory.current;
  final version = resolveAppVersionLabel(
    File('${root.path}/pubspec.yaml'),
    flutterArguments,
  );
  final buildMode = _resolveBuildMode(flutterArguments);
  final preview = flutterArguments.any(
    (arg) => arg == '--dart-define=DC_PREVIEW=true',
  );

  if (target == 'apk') {
    return _renameApks(
      Directory('${root.path}/build/app/outputs/flutter-apk'),
      version: version,
      buildMode: buildMode,
      preview: preview,
    );
  }
  return _renameBundles(
    Directory('${root.path}/build/app/outputs/bundle/$buildMode'),
    version: version,
    buildMode: buildMode,
    preview: preview,
  );
}

/// Computes the target filename for a Flutter APK output such as
/// `app-arm64-v8a-release.apk` or `app-release.apk`. Returns `null` if [name]
/// does not match a Flutter output for [buildMode].
String? formattedApkFileName(
  String name, {
  required String version,
  required String buildMode,
  bool preview = false,
}) {
  final universalName = 'app-$buildMode.apk';
  final String abi;
  if (name == universalName) {
    abi = 'universal';
  } else {
    final suffix = '-$buildMode.apk';
    if (!name.startsWith('app-') ||
        !name.endsWith(suffix) ||
        name.length <= 'app-'.length + suffix.length) {
      return null;
    }
    abi = name.substring('app-'.length, name.length - suffix.length);
  }
  final previewTag = preview ? '-preview' : '';
  final modeTag = buildMode == 'release' ? '' : '-$buildMode';
  return 'dclash-$version-android-$abi$previewTag$modeTag.apk';
}

/// Computes the target filename for a Flutter App Bundle output such as
/// `app-release.aab`.
String? formattedBundleFileName(
  String name, {
  required String version,
  required String buildMode,
  bool preview = false,
}) {
  if (name != 'app-$buildMode.aab') return null;
  final previewTag = preview ? '-preview' : '';
  final modeTag = buildMode == 'release' ? '' : '-$buildMode';
  return 'dclash-$version-android$previewTag$modeTag.aab';
}

String resolveAppVersionLabel(File pubspec, List<String> flutterArguments) {
  String? buildName;
  String? buildNumber;
  for (var i = 0; i < flutterArguments.length; i++) {
    final arg = flutterArguments[i];
    if (arg.startsWith('--build-name=')) {
      buildName = arg.substring('--build-name='.length).trim();
    } else if (arg == '--build-name' && i + 1 < flutterArguments.length) {
      buildName = flutterArguments[++i].trim();
    } else if (arg.startsWith('--build-number=')) {
      buildNumber = arg.substring('--build-number='.length).trim();
    } else if (arg == '--build-number' && i + 1 < flutterArguments.length) {
      buildNumber = flutterArguments[++i].trim();
    }
  }

  String pubspecVersion = '0.0.0';
  if (pubspec.existsSync()) {
    final match = RegExp(
      r'^\s*version\s*:\s*([^\s#]+)',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync());
    if (match != null) {
      pubspecVersion = match.group(1)!.trim();
    }
  }

  final parts = pubspecVersion.split('+');
  final name = (buildName != null && buildName.isNotEmpty)
      ? buildName
      : parts.first;
  final number = (buildNumber != null && buildNumber.isNotEmpty)
      ? buildNumber
      : (parts.length > 1 ? parts[1] : null);
  final raw = (number != null && number.isNotEmpty && number != name)
      ? '$name+$number'
      : name;
  return raw.replaceAll(RegExp(r'[^0-9A-Za-z._+-]'), '-');
}

String _resolveBuildMode(List<String> flutterArguments) {
  if (flutterArguments.contains('--debug')) return 'debug';
  if (flutterArguments.contains('--profile')) return 'profile';
  return 'release';
}

Future<List<File>> _renameApks(
  Directory outputDir, {
  required String version,
  required String buildMode,
  required bool preview,
}) async {
  if (!outputDir.existsSync()) return const [];
  final renamed = <File>[];
  final entries = outputDir.listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in entries) {
    final base = file.uri.pathSegments.last;
    final targetName = formattedApkFileName(
      base,
      version: version,
      buildMode: buildMode,
      preview: preview,
    );
    if (targetName == null) continue;
    final target = File('${outputDir.path}/$targetName');
    if (target.existsSync()) target.deleteSync();
    final moved = await file.rename(target.path);
    renamed.add(moved);

    final sha1Source = File('${file.path}.sha1');
    if (sha1Source.existsSync()) {
      final sha1Target = File('${target.path}.sha1');
      if (sha1Target.existsSync()) sha1Target.deleteSync();
      await sha1Source.rename(sha1Target.path);
    }
    stdout.writeln('Packaged Android APK: ${moved.path}');
  }
  return renamed;
}

Future<List<File>> _renameBundles(
  Directory outputDir, {
  required String version,
  required String buildMode,
  required bool preview,
}) async {
  if (!outputDir.existsSync()) return const [];
  final renamed = <File>[];
  for (final file in outputDir.listSync().whereType<File>()) {
    final base = file.uri.pathSegments.last;
    final targetName = formattedBundleFileName(
      base,
      version: version,
      buildMode: buildMode,
      preview: preview,
    );
    if (targetName == null) continue;
    final target = File('${outputDir.path}/$targetName');
    if (target.existsSync()) target.deleteSync();
    final moved = await file.rename(target.path);
    renamed.add(moved);
    stdout.writeln('Packaged Android AAB: ${moved.path}');
  }
  return renamed;
}
