import 'dart:io';

import 'package:path/path.dart' as p;

/// Windows derives the support path from the executable's CompanyName and
/// ProductName. Run before any plugin creates the new directory, so profiles,
/// legacy preferences and encrypted credentials stay together on upgrade.
Future<void> migrateWindowsAppData(Directory roaming) async {
  if (!p.isAbsolute(roaming.path)) return;
  final current = Directory(p.join(roaming.path, 'dclash', 'dclash'));
  final legacy = Directory(p.join(roaming.path, 'com.cloudrift', 'Cloudrift'));
  Future<FileSystemEntityType> type(Directory directory) =>
      FileSystemEntity.type(directory.path, followLinks: false);

  if (await type(current) != FileSystemEntityType.notFound ||
      await type(legacy.parent) != FileSystemEntityType.directory ||
      await type(legacy) != FileSystemEntityType.directory) {
    return;
  }
  final parentType = await type(current.parent);
  if (parentType != FileSystemEntityType.directory &&
      parentType != FileSystemEntityType.notFound) {
    return;
  }
  // Only adopt a recognizable installation. Never follow an old directory
  // link or an unrelated folder with the previous product name.
  if (!await Directory(p.join(legacy.path, 'profiles')).exists() &&
      !await Directory(p.join(legacy.path, 'settings')).exists() &&
      !await File(p.join(legacy.path, 'shared_preferences.json')).exists()) {
    return;
  }
  await current.parent.create(recursive: true);
  // A same-volume directory rename on Windows never replaces an existing
  // destination. Don't merge independent installations or copy secrets.
  await legacy.rename(current.path);
}
