import 'dart:io';

import 'package:dclash_flutter/app/cloudrift_app.dart';
import 'package:dclash_flutter/app/pages/profiles/profiles_controller.dart';
import 'package:dclash_flutter/configs/app_services.dart';
import 'package:dclash_flutter/domains/script_library.dart';
import 'package:dclash_flutter/platform/core_rpc.dart';
import 'package:dclash_flutter/services/backup_service.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'core_service_test.dart' show TestRuntime;

Future<Directory> _newDirectory() async {
  final dir = await Directory.systemTemp.createTemp('dclash_review_');
  addTearDown(() async {
    await dir.delete(recursive: true);
  });
  return dir;
}

Future<ProfileService> _profiles(Directory dir) async {
  final service = ProfileService(directory: dir);
  addTearDown(service.onClose);
  await service.initialize();
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final action in [
    'add inactive',
    'rename inactive',
    'delete inactive',
    'edit active',
  ]) {
    test('one profile commit has one effect – $action', () async {
      final d = await _newDirectory();
      final p = await _profiles(d);
      final a = await p.saveContent(name: 'a', content: 'proxies: []');
      final b = await p.saveContent(name: 'b', content: 'proxies: []');
      final s = SettingsService(memoryOnly: true);
      await s.initialize();
      final runtimes = <TestRuntime>[];
      final c = CoreService(
        p,
        s,
        runtimeFactory: () {
          final runtime = TestRuntime();
          runtimes.add(runtime);
          return runtime;
        },
        supportDirectory: () async => d,
      );
      await c.initialize();
      addTearDown(c.disposeRuntime);
      final ctl = ProfilesController(p, c);
      await c.start();
      runtimes.single.calls.clear();
      final changes = <String>[];
      final observer = ever(c.status, (status) => changes.add(status.name));
      addTearDown(observer.dispose);
      switch (action) {
        case 'add inactive':
          await ctl.save(name: 'c', content: 'proxies: []');
        case 'rename inactive':
          await ctl.updateProfile(b.copyWith(name: 'renamed'));
        case 'delete inactive':
          await ctl.remove(b);
        case 'edit active':
          await ctl.save(
            id: a.id,
            name: 'a',
            content: 'proxies: []\nrules: [ "MATCH,REJECT" ]',
          );
      }
      // 等待设置监听器的 250 ms 防抖时间结束，检查是否出现了额外操作。
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(p.active?.id, a.id);
      expect(
        runtimes
            .expand((runtime) => runtime.calls)
            .where(
              const {'setupConfig', 'open', 'close', 'stop', 'start'}.contains,
            )
            .toList(),
        action == 'edit active' ? ['setupConfig'] : <String>[],
        reason: 'states: $changes',
      );
      expect(changes, isNot(contains('failed')));
      expect(c.running, isTrue);
    });
  }
  test(
    'explicit activation retries rejected content without retrying on inactive edits',
    () async {
      final directory = await _newDirectory();
      final profiles = await _profiles(directory);
      final active = await profiles.saveContent(
        name: 'a',
        content: 'proxies: []',
      );
      final settings = SettingsService(memoryOnly: true);
      await settings.initialize();
      final runtime = TestRuntime();
      final core = CoreService(
        profiles,
        settings,
        runtimeFactory: () => runtime,
        supportDirectory: () async => directory,
      );
      await core.initialize();
      addTearDown(core.disposeRuntime);
      final controller = ProfilesController(profiles, core);
      await core.start();
      runtime.calls.clear();
      runtime.setupMessage = 'temporarily unavailable';
      await expectLater(
        controller.updateProfile(
          active.copyWith(standardRules: ['MATCH,DIRECT']),
        ),
        throwsA(isA<CoreException>()),
      );
      runtime.setupMessage = '';
      await controller.save(name: 'b', content: 'proxies: []');
      expect(runtime.calls.where((m) => m == 'setupConfig'), hasLength(1));
      await controller.activate(profiles.active!);
      await controller.activate(profiles.active!);
      expect(runtime.calls.where((m) => m == 'setupConfig'), hasLength(2));
      expect(core.error.value, isNull);
    },
  );

  test('every accepted profile index can be read on restart', () async {
    final d = await _newDirectory();
    final p = await _profiles(d);
    for (int i = 0; i < 5; i++) {
      final profile = await p.saveContent(
        name: 'test$i',
        content: 'proxies: []',
      );
      await p.update(
        profile.copyWith(script: '//$i'.padRight(850 * 1024, 'x')),
      );
    }
    final saved = p.profiles.toList();
    expect(saved, hasLength(5));
    expect(
      await File('${d.path}/profiles/index.json').length(),
      lessThan(4096),
    );
    final reopened = await _profiles(d);
    expect(reopened.profiles.toList(), saved);
    expect(reopened.activeId.value, p.activeId.value);
  });
  test('a failed backup import preserves the old settings on disk', () async {
    final d = await _newDirectory();
    final profiles = await _profiles(d);
    final settings = SettingsService(directory: d);
    await settings.initialize();
    final backup = BackupService(profiles, settings);
    String scripts(String name) => ScriptLibrary(
      scripts: [LibraryScript(id: 'test', name: name, content: '// example')],
    ).encode();
    await settings.setAll({
      'mode': 'global',
      'scripts': scripts('from backup'),
    });
    final archive = await backup.exportArchive();
    await settings.setAll({
      'mode': 'rule',
      'scripts': scripts('before restore'),
    });
    final old = settings.export();
    // 文件型设置按顺序写入，用同名目录模拟第二个文件写入失败。
    // 更换存储实现后，应将故障注入点同步移至对应的提交阶段。
    final blocked = Directory('${d.path}/settings/blobs/resources.v1.txt');
    await blocked.create();
    await expectLater(
      backup.importArchive(archive),
      throwsA(isA<FileSystemException>()),
    );
    await blocked.delete();
    expect(settings.export(), old);
    final reopened = SettingsService(directory: d);
    await reopened.initialize();
    expect(reopened.fields['scripts'], old['scripts']);
    expect(reopened.export(), old);
  });
  testWidgets('window width writes leave the root app widget intact', (
    tester,
  ) async {
    Get.testMode = true;
    addTearDown(Get.reset);
    await tester.binding.setSurfaceSize(const Size(1240, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final s = SettingsService(memoryOnly: true);
    await s.initialize();
    final p = ProfileService();
    final c = CoreService(p, s, preview: true);
    final services = AppServices(
      settings: s,
      profiles: p,
      core: c,
      backup: BackupService(p, s),
    );
    await tester.pumpWidget(CloudriftApp(services: services));
    await tester.pumpAndSettle();
    GetMaterialApp root() =>
        tester.widget<GetMaterialApp>(find.byType(GetMaterialApp));
    final initial = root();
    await tester.pump();
    expect(root(), same(initial));
    final version = s.appearanceVersion.value;
    await s.set('windowWidth', 1250);
    await tester.pump();
    final after = root();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(s.appearanceVersion.value, version);
    expect(
      after,
      same(initial),
      reason: 'A window size preference should not rebuild GetMaterialApp.',
    );
  });
  test('features and dependent services use the core ports', () {
    final violations = <String>[];
    final directImport = RegExp(
      r'''(?:import|export)\s+['"][^'"]*core_service\.dart['"]''',
    );
    for (final dir in ['lib/app', 'lib/services']) {
      for (final file in Directory(
        dir,
      ).listSync(recursive: true).whereType<File>()) {
        if (file.path.endsWith('.dart') &&
            directImport.hasMatch(file.readAsStringSync())) {
          violations.add(file.path);
        }
      }
    }
    expect(violations, isEmpty);
  });
}
