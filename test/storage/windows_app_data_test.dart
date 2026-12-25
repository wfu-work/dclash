import 'dart:io';

import 'package:dclash_flutter/platform/windows_app_data.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory roaming;
  late Directory legacy;
  late Directory current;

  setUp(() async {
    roaming = await Directory.systemTemp.createTemp('dclash-roaming-');
    legacy = Directory(p.join(roaming.path, 'com.cloudrift', 'Cloudrift'));
    current = Directory(p.join(roaming.path, 'dclash', 'dclash'));
    await legacy.create(recursive: true);
  });
  tearDown(() => roaming.delete(recursive: true));

  test(
    'upgrading keeps profiles and preferences together and is idempotent',
    () async {
      final profiles = ProfileService(directory: legacy);
      await profiles.initialize();
      final original = await profiles.saveContent(
        name: 'Original',
        content: 'proxies: []',
      );
      profiles.onClose();
      await File(
        p.join(legacy.path, 'shared_preferences.json'),
      ).writeAsString('prefs');
      await migrateWindowsAppData(roaming);
      await migrateWindowsAppData(roaming);
      final reopened = ProfileService(directory: current);
      addTearDown(reopened.onClose);
      await reopened.initialize();
      expect(reopened.active?.id, original.id);
      expect(await reopened.readContent(reopened.active!), 'proxies: []');
      expect(
        await File(
          p.join(current.path, 'shared_preferences.json'),
        ).readAsString(),
        'prefs',
      );
    },
  );

  test('existing installations are never merged or overwritten', () async {
    await current.create(recursive: true);
    final oldFile = File(p.join(legacy.path, 'shared_preferences.json'));
    final newFile = File(p.join(current.path, 'shared_preferences.json'));
    await oldFile.writeAsString('old');
    await newFile.writeAsString('new');
    await migrateWindowsAppData(roaming);
    expect(await newFile.readAsString(), 'new');
    expect(await oldFile.readAsString(), 'old');
  });

  test('unrecognized directories stay in place', () async {
    await migrateWindowsAppData(roaming);
    expect(await legacy.exists(), isTrue);
    expect(await current.exists(), isFalse);
  });
}
