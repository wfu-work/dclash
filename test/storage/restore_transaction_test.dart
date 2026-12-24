import 'dart:convert';
import 'dart:io';

import 'package:dclash_flutter/repositories/profile_repository.dart';
import 'package:dclash_flutter/services/backup_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:dclash_flutter/storage/restore_transaction.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  late Directory root;
  late ProfileService profiles;
  late SettingsService settings;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('dclash_restore_');
    settings = SettingsService(directory: root);
    await settings.initialize();
    profiles = ProfileService(directory: root);
    await profiles.initialize();
    await profiles.saveContent(name: 'before', content: 'proxies: []');
    await settings.setAll({
      'mode': 'direct',
      'scripts': '{"version":1,"scripts":[]}',
    });
  });

  tearDown(() async {
    profiles.onClose();
    await root.delete(recursive: true);
  });

  for (final last in RestoreDocument.values) {
    test(
      'restart rolls back an interrupted import after ${last.name}',
      () async {
        // Model process termination between two filesystem operations, including
        // the case where all destinations were replaced but the marker remains.
        final journal = await Directory('${root.path}/.restore-v1').create();
        final existed = <String, bool>{};
        for (final key in RestoreDocument.values) {
          final target = key.file(root);
          existed[key.name] = await target.exists();
          if (existed[key.name]!) {
            await target.copy('${journal.path}/${key.name}');
          }
        }
        await File(
          '${journal.path}/pending.json',
        ).writeAsString(jsonEncode(existed));
        for (final key in RestoreDocument.values) {
          await key.file(root).writeAsString('interrupted');
          if (key == last) break;
        }
        final reopened = SettingsService(directory: root);
        await reopened.initialize();
        final reopenedProfiles = ProfileService(directory: root);
        addTearDown(reopenedProfiles.onClose);
        await reopenedProfiles.initialize();
        expect(reopened.export(), settings.export());
        expect(reopenedProfiles.profiles, profiles.profiles);
        expect(await RestoreDocument.resources.file(root).exists(), isFalse);
        expect(await journal.exists(), isFalse);
      },
    );
  }

  test(
    'joint restore reopens with matching settings, index, YAML and script',
    () async {
      final backup = BackupService(profiles, settings);
      await profiles.update(
        profiles.active!.copyWith(script: '// archived script'),
      );
      final bytes = await backup.exportArchive();
      await profiles.remove(profiles.active!.id);
      await profiles.saveContent(name: 'after', content: 'proxies: []');
      await settings.set('mode', 'global');
      await backup.importArchive(bytes);
      final reopened = SettingsService(directory: root);
      await reopened.initialize();
      final reopenedProfiles = ProfileService(directory: root);
      addTearDown(reopenedProfiles.onClose);
      await reopenedProfiles.initialize();
      expect(reopened.network.mode, 'direct');
      expect(reopenedProfiles.active!.name, 'before');
      expect(reopenedProfiles.active!.script, '// archived script');
      expect(
        await reopenedProfiles.readContent(reopenedProfiles.active!),
        'proxies: []',
      );
      expect(await Directory('${root.path}/.restore-v1').exists(), isFalse);
    },
  );

  for (final source in ['settings', 'profiles']) {
    test(
      'a throwing $source listener cannot undo a committed import',
      () async {
        final backup = BackupService(profiles, settings);
        await profiles.update(profiles.active!.copyWith(script: '// original'));
        final archive = await backup.exportArchive();
        await profiles.remove(profiles.active!.id);
        await profiles.saveContent(name: 'other', content: 'proxies: []');
        await settings.set('mode', 'global');
        final errors = <FlutterErrorDetails>[];
        final previous = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = previous);
        final listener = everAll([
          if (source == 'settings') settings.fields else profiles.profiles,
        ], (_) => throw StateError('observer failed'));
        addTearDown(listener.dispose);
        await backup.importArchive(archive);
        final reopened = await ProfileRepository(root).read();
        expect(reopened.profiles.single.script, '// original');
        expect(reopened.activeId, profiles.active!.id);
        expect(settings.network.mode, 'direct');
        expect(errors.single.exception, isA<StateError>());
      },
    );
  }

  test(
    'v1 multibyte scripts survive unrelated edits and ZIP restores',
    () async {
      final index = RestoreDocument.profiles.file(root);
      final legacy = jsonDecode(await index.readAsString()) as Map;
      final script = '// ${'界' * 400000}';
      (legacy['profiles'] as List).single['script'] = script;
      await index.writeAsString(jsonEncode(legacy));
      await profiles.initialize();
      await profiles.saveContent(name: 'other', content: 'proxies: []');
      expect(
        (await ProfileRepository(root).read()).profiles.first.script,
        script,
      );
      final backup = BackupService(profiles, settings);
      final archive = await backup.exportArchive();
      await profiles.remove(profiles.active!.id);
      await backup.importArchive(archive);
      expect(
        (await ProfileRepository(root).read()).profiles.first.script,
        script,
      );
    },
  );

  test('a commit repairs a missing script still held by the profile', () async {
    await profiles.update(profiles.active!.copyWith(script: '// saved'));
    final dir = Directory('${root.path}/profiles/scripts');
    await (await dir.list().single).delete();
    await profiles.update(profiles.active!.copyWith(name: 'renamed'));
    expect(
      (await ProfileRepository(root).read()).profiles.single.script,
      '// saved',
    );
  });

  test('oversized legacy inline scripts migrate without data loss', () async {
    final index = RestoreDocument.profiles.file(root);
    final json = jsonDecode(await index.readAsString()) as Map;
    final first = (json['profiles'] as List).single as Map;
    final all = <Map>[];
    for (var i = 0; i < 5; i++) {
      final id = 'p$i';
      final name = '$id-${'a' * 32}.yaml';
      await File(
        profiles.active!.path,
      ).copy('${root.path}/profiles/data/$name');
      all.add({
        ...first,
        'id': id,
        'path': name,
        'script': '//$i'.padRight(900 * 1024, 'x'),
      });
    }
    await index.writeAsString(
      jsonEncode({'version': 1, 'profiles': all, 'activeId': 'p2'}),
    );
    expect(await index.length(), greaterThan(ProfileRepository.maxIndexBytes));
    final reopened = ProfileService(directory: root);
    addTearDown(reopened.onClose);
    await reopened.initialize();
    expect(reopened.active!.script, all[2]['script']);
    expect(await index.length(), lessThan(ProfileRepository.maxIndexBytes));
    final restored = await ProfileRepository(root).read();
    expect(restored.profiles, reopened.profiles);
  });

  test(
    'a rejected multibyte script leaves the last committed index readable',
    () async {
      final index = RestoreDocument.profiles.file(root);
      final before = await index.readAsString();
      final invalid = profiles.active!.copyWith(script: '界' * 400000);
      await expectLater(profiles.update(invalid), throwsFormatException);
      expect(await index.readAsString(), before);
      expect(
        (await ProfileRepository(root).read()).profiles,
        profiles.profiles,
      );
    },
  );

  test(
    'identical scripts live until the last referring profile is removed',
    () async {
      final first = profiles.active!.copyWith(
        script: 'x' * ProfileRepository.maxScriptBytes,
      );
      await profiles.update(first);
      final second = await profiles.duplicate(first.id);
      final scripts = Directory('${root.path}/profiles/scripts');
      expect(await scripts.list().length, 1);
      await profiles.remove(first.id);
      expect((await ProfileRepository(root).read()).profiles.single, second);
      await profiles.update(second.copyWith(script: ''));
      expect(await scripts.list().length, 0);
      expect(
        (await ProfileRepository(root).read()).profiles.single.script,
        isEmpty,
      );
    },
  );

  test(
    'an index may reach the byte limit but cannot exceed it by one',
    () async {
      final repo = ProfileRepository(root);
      final active = profiles.active!;
      final index = RestoreDocument.profiles.file(root);
      final available = ProfileRepository.maxIndexBytes - await index.length();
      final exact = active.copyWith(url: 'x' * available);
      await repo.commit([exact], active.id);
      expect(await index.length(), ProfileRepository.maxIndexBytes);
      expect((await repo.read()).profiles.single, exact);
      await expectLater(
        repo.commit([exact.copyWith(url: '${exact.url}x')], active.id),
        throwsFormatException,
      );
      expect((await repo.read()).profiles.single, exact);
    },
  );

  test(
    'metadata exceeding the index byte limit is rejected before replacement',
    () async {
      final repo = ProfileRepository(root);
      final active = profiles.active!;
      final large = active.copyWith(
        url: '界' * (ProfileRepository.maxIndexBytes ~/ 3),
      );
      await expectLater(repo.commit([large], active.id), throwsFormatException);
      expect((await repo.read()).profiles.single, active);
    },
  );
}
