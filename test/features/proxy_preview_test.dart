import 'dart:async';
import 'dart:io';

import 'package:dclash_flutter/app/pages/proxies/proxies_controller.dart';
import 'package:dclash_flutter/domains/clash_profile.dart';
import 'package:dclash_flutter/domains/core_status.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountedProfiles extends ProfileService {
  int reads = 0;
  Completer<String>? gate;
  @override
  Future<String> readContent(ClashProfile profile) async {
    reads++;
    if (gate != null) return gate!.future;
    return 'proxies: [{name: Tokyo, type: ss}, {name: Seoul, type: ss}]\n'
        'proxy-groups: [{name: Proxy, type: select, proxies: [Tokyo, Seoul]}]';
  }
}

void main() {
  test(
    'offline preview coalesces reads and ignores stale results while running',
    () async {
      const active = ClashProfile(
        id: 'p',
        name: 'Active',
        source: ProfileSource.custom,
        path: 'a.yaml',
      );
      final profiles = _CountedProfiles();
      profiles.profiles.add(active);
      profiles.activeId.value = 'p';
      final settings = SettingsService(memoryOnly: true);
      await settings.initialize();
      final core = CoreService(profiles, settings);
      final controller = ProxiesController(core, settings)..onInit();
      addTearDown(controller.onClose);
      await Future.wait([
        controller.refreshPreview(),
        controller.refreshPreview(),
      ]);
      expect(profiles.reads, 1);
      expect(controller.group?.selected, 'Tokyo');
      profiles.profiles.add(
        const ClashProfile(
          id: 'b',
          name: 'Inactive',
          source: ProfileSource.custom,
          path: 'b.yaml',
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(profiles.reads, 1);
      await settings.set('proxySelections', '{"p":{"Proxy":"Seoul"}}');
      await controller.refreshPreview();
      expect(controller.group?.selected, 'Seoul');
      core.status.value = CoreStatus.running;
      await controller.refreshPreview();
      expect(controller.previewGroups, isEmpty);
      expect(profiles.reads, 2);
      profiles.gate = Completer<String>();
      core.status.value = CoreStatus.stopped;
      final late = controller.refreshPreview();
      core.status.value = CoreStatus.running;
      profiles.gate!.complete('proxies: [{name: Old, type: ss}]');
      await late;
      expect(controller.previewGroups, isEmpty);
      expect(controller.previewLoading.value, isFalse);
      expect(profiles.reads, 3);
    },
  );

  test('parses the active profile while the core is stopped', () async {
    final directory = await Directory.systemTemp.createTemp('dclash-proxy-');
    addTearDown(() => directory.delete(recursive: true));

    final settings = SettingsService(memoryOnly: true);
    await settings.initialize();
    final profiles = ProfileService(directory: directory);
    await profiles.initialize();
    await profiles.saveContent(
      name: 'Preview profile',
      content: '''
proxies:
  - name: Tokyo
    type: ss
    server: example.com
    port: 443
    cipher: aes-128-gcm
    password: secret
  - name: Seoul
    type: vmess
    server: example.net
    port: 443
proxy-groups:
  - name: 自动选择
    type: select
    proxies: [Tokyo, Seoul, DIRECT]
''',
    );

    final core = CoreService(profiles, settings);
    final controller = ProxiesController(core, settings);
    controller.onInit();
    await controller.refreshPreview();

    expect(core.running, isFalse);
    expect(controller.groups.map((group) => group.name), ['自动选择']);
    expect(controller.groups.single.nodes.map((node) => node.name), [
      'Tokyo',
      'Seoul',
      'DIRECT',
    ]);
    expect(controller.groups.single.nodes.last.type, 'Built-in');
    controller.onClose();
  });
}
