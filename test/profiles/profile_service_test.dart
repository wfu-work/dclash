import 'dart:io';
import 'package:dclash_flutter/domains/clash_profile.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/utils/bounded_http.dart';
import 'package:dclash_flutter/utils/yaml_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

const mihomoSubscription = '''
proxies:
  - name: Test node
    type: vless
    server: proxy.example
    port: 443
    uuid: 2a70e3a9-b4ce-4f20-908d-e99950a0a611
    network: tcp
    tls: true
proxy-groups:
  - name: Proxy
    type: select
    proxies: [Test node]
rules: ["MATCH,Proxy"]
''';

const legacySubscription = '''
proxies:
  - name: Test node
    type: trojan
    server: proxy.example
    port: 8443
    password: fixture
    network: ws
proxy-groups:
  - name: Proxy
    type: select
    proxies: [Test node]
rules: ["MATCH,Proxy"]
''';

void main() {
  late Directory directory;
  late ProfileService profiles;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'cloudrift_profiles_test_',
    );
    profiles = ProfileService(directory: directory);
    await profiles.initialize();
  });
  tearDown(() async {
    profiles.onClose();
    await directory.delete(recursive: true);
  });
  test(
    'subscription import and refresh request the Mihomo node format',
    () async {
      // Read the actual build version so a core upgrade cannot silently leave
      // subscription servers seeing an older client's capabilities.
      final build =
          loadYaml(await File('build_config.yaml').readAsString()) as YamlMap;
      final expectedAgent = 'Clash.Meta/${build['core_version']}';
      final agents = <String?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        final agent = request.headers.value(HttpHeaders.userAgentHeader);
        agents.add(agent);
        request.response.write(
          agent == expectedAgent ? mihomoSubscription : legacySubscription,
        );
        await request.response.close();
      });
      addTearDown(() async {
        await subscription.cancel();
        await server.close(force: true);
      });

      final imported = await profiles.importUrl(
        'http://127.0.0.1:${server.port}/subscription#display-name',
      );
      final importedConfig = parseConfig(await profiles.readContent(imported));
      expect((importedConfig['proxies'] as List).single['type'], 'vless');

      // An existing subscription saved by the old version must upgrade in place
      // when refreshed, preserving its identity and active selection.
      await profiles.saveContent(
        id: imported.id,
        name: imported.name,
        content: legacySubscription,
      );
      await profiles.refresh(imported.id);
      expect(profiles.profiles, hasLength(1));
      expect(profiles.activeId.value, imported.id);
      final refreshed = parseConfig(
        await profiles.readContent(profiles.active!),
      );
      expect(refreshed['proxies'], importedConfig['proxies']);
      expect(agents, [expectedAgent, expectedAgent]);
    },
  );
  test(
    'subscription redirects retain the format without changing other downloads',
    () async {
      final build =
          loadYaml(await File('build_config.yaml').readAsString()) as YamlMap;
      final expectedAgent = 'Clash.Meta/${build['core_version']}';
      final requests = <(String, String?)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        requests.add((
          request.uri.path,
          request.headers.value(HttpHeaders.userAgentHeader),
        ));
        if (request.uri.path == '/subscription') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, '/download');
        } else {
          request.response.write('proxies: []');
        }
        await request.response.close();
      });
      addTearDown(() async {
        await subscription.cancel();
        await server.close(force: true);
      });

      final base = Uri.parse('http://127.0.0.1:${server.port}');
      await profiles.importUrl(base.resolve('/subscription').toString());
      await boundedHttp(base.resolve('/resource'));
      expect(requests, [
        ('/subscription', expectedAgent),
        ('/download', expectedAgent),
        ('/resource', 'dclash/0.1'),
      ]);
    },
  );
  test(
    'duplicating preserves the override script in the committed copy',
    () async {
      final original = await profiles.saveContent(
        name: 'Original',
        content: 'proxies: []',
      );
      const script = 'function main(config) { return config; }';
      await profiles.update(original.copyWith(script: script));
      final duplicate = await profiles.duplicate(original.id);
      final reopened = ProfileService(directory: directory);
      await reopened.initialize();
      addTearDown(reopened.onClose);
      expect(
        reopened.profiles
            .firstWhere((value) => value.id == duplicate.id)
            .script,
        script,
      );
    },
  );
  test(
    'duplicating and reopening preserve per-profile shared script selection',
    () async {
      final original = await profiles.saveContent(
        name: 'Original',
        content: 'proxies: []',
      );
      await profiles.update(
        original.copyWith(sharedScriptIds: const ['second', 'first']),
      );
      final duplicate = await profiles.duplicate(original.id);
      final reopened = ProfileService(directory: directory);
      await reopened.initialize();
      addTearDown(reopened.onClose);
      expect(
        reopened.profiles
            .firstWhere((value) => value.id == original.id)
            .sharedScriptIds,
        ['second', 'first'],
      );
      expect(
        reopened.profiles
            .firstWhere((value) => value.id == duplicate.id)
            .sharedScriptIds,
        ['second', 'first'],
      );
    },
  );
  test('duplicating and reopening preserve standard extension rules', () async {
    final original = await profiles.saveContent(
      name: 'Original',
      content: 'rules: [MATCH,DIRECT]',
    );
    await profiles.update(
      original.copyWith(
        standardRules: const ['DOMAIN-SUFFIX,lan.example,DIRECT'],
        matchTarget: 'Proxy',
      ),
    );
    final duplicate = await profiles.duplicate(original.id);
    final reopened = ProfileService(directory: directory);
    await reopened.initialize();
    addTearDown(reopened.onClose);
    for (final id in [original.id, duplicate.id]) {
      final restored = reopened.profiles.firstWhere((value) => value.id == id);
      expect(restored.standardRules, ['DOMAIN-SUFFIX,lan.example,DIRECT']);
      expect(restored.matchTarget, 'Proxy');
    }
  });
  test(
    'private profile content and index use owner-only permissions',
    () async {
      if (Platform.isWindows) return;
      final profile = await profiles.saveContent(
        name: 'Private',
        content: 'proxies: []',
      );
      expect((await File(profile.path).stat()).mode & 0x1ff, 0x180);
      expect(
        (await File('${directory.path}/profiles/index.json').stat()).mode &
            0x1ff,
        0x180,
      );
    },
  );
  test(
    'authenticated redirects cannot forward credentials to another origin',
    () async {
      final source = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var targetRequests = 0;
      final targetSubscription = target.listen((request) async {
        targetRequests++;
        request.response.write('proxies: []');
        await request.response.close();
      });
      final sourceSubscription = source.listen((request) async {
        request.response.statusCode = 302;
        request.response.headers.set(
          'location',
          'http://127.0.0.1:${target.port}/profile',
        );
        await request.response.close();
      });
      try {
        await expectLater(
          profiles.importUrl(
            'http://user:password@127.0.0.1:${source.port}/profile',
          ),
          throwsException,
        );
        expect(targetRequests, 0);
        expect(profiles.profiles, isEmpty);
      } finally {
        await sourceSubscription.cancel();
        await targetSubscription.cancel();
        await source.close(force: true);
        await target.close(force: true);
      }
    },
  );
  test('invalid edit leaves the last valid persisted content intact', () async {
    final original = await profiles.saveContent(
      name: '../safe',
      content: 'proxies: []',
    );
    await profiles.activate(original.id);
    await expectLater(
      profiles.saveContent(
        id: original.id,
        name: 'edited',
        content: 'proxies: invalid',
      ),
      throwsException,
    );
    final reopened = ProfileService(directory: directory);
    await reopened.initialize();
    expect(reopened.activeId.value, original.id);
    expect(await reopened.readContent(reopened.active!), 'proxies: []');
    expect(reopened.active!.name.contains('/'), false);
  });
  test('failed index replacement keeps previous committed revision', () async {
    final original = await profiles.saveContent(
      name: 'first',
      content: 'proxies: []',
    );
    final index = File('${directory.path}/profiles/index.json');
    final bytes = await index.readAsBytes();
    await index.delete();
    await Directory(index.path).create();
    await expectLater(
      profiles.saveContent(
        id: original.id,
        name: 'changed',
        content: 'rules: []',
      ),
      throwsException,
    );
    expect(profiles.profiles.single.name, 'first');
    expect(await profiles.readContent(profiles.profiles.single), 'proxies: []');
    await Directory(index.path).delete();
    await index.writeAsBytes(bytes);
  });
  test(
    'removing active profile deterministically selects remaining profile',
    () async {
      final a = await profiles.saveContent(name: 'A', content: 'proxies: []');
      final b = await profiles.saveContent(name: 'B', content: 'proxies: []');
      await profiles.activate(a.id);
      await profiles.remove(a.id);
      expect(profiles.activeId.value, b.id);
    },
  );
  test(
    'same URL refreshes one record and failed refresh preserves content',
    () async {
      var valid = true;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        request.response.headers.set(
          'subscription-userinfo',
          'upload=2; download=3; total=100; expire=1900000000',
        );
        request.response.write(valid ? 'proxies: []' : 'proxies: invalid');
        await request.response.close();
      });
      try {
        final url = 'http://127.0.0.1:${server.port}/subscription';
        final first = await profiles.importUrl(url);
        final second = await profiles.importUrl(url, name: 'Renamed');
        expect(first.id, second.id);
        expect(profiles.profiles.length, 1);
        expect(second.used, 5);
        valid = false;
        await expectLater(profiles.refresh(first.id), throwsException);
        expect(
          await profiles.readContent(profiles.profiles.single),
          'proxies: []',
        );
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    },
  );
  test('restoring a malformed snapshot is all or nothing', () async {
    final first = await profiles.saveContent(
      name: 'Original',
      content: 'proxies: []',
    );
    final snapshot = await profiles.exportSnapshot();
    final entries = snapshot['profiles'] as List;
    (entries.single as Map)['content'] = 'proxies: bad';
    await expectLater(profiles.restoreSnapshot(snapshot), throwsException);
    expect(profiles.profiles.single.id, first.id);
    expect(await profiles.readContent(first), 'proxies: []');
  });
  test(
    'editing, removing, and restoring profiles clean up superseded YAML files',
    () async {
      final dataDir = Directory('${directory.path}/profiles/data');
      final first = await profiles.saveContent(
        name: 'A',
        content: 'proxies: []',
      );
      final firstPath = first.path;
      expect(await File(firstPath).exists(), isTrue);

      final updated = await profiles.saveContent(
        id: first.id,
        name: 'A2',
        content: 'proxies: []\nrules: []',
      );
      expect(updated.path, isNot(firstPath));
      expect(await File(firstPath).exists(), isFalse);
      expect(await File(updated.path).exists(), isTrue);

      final snapshot = await profiles.exportSnapshot();
      final second = await profiles.saveContent(
        name: 'B',
        content: 'proxies: []',
      );
      final secondPath = second.path;
      await profiles.remove(second.id);
      expect(await File(secondPath).exists(), isFalse);

      final preRestorePath = profiles.profiles.single.path;
      await profiles.restoreSnapshot(snapshot);
      expect(await File(preRestorePath).exists(), isFalse);
      final filesOnDisk = dataDir
          .listSync()
          .whereType<File>()
          .map((file) => file.path)
          .toSet();
      expect(filesOnDisk, {profiles.profiles.single.path});
    },
  );
  test(
    'expire=0 and legacy Unix-epoch expiresAt normalize to no expiration',
    () async {
      var expireHeader = 'expire=0';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        request.response.headers.set(
          'subscription-userinfo',
          'upload=0; download=1024; total=500000; $expireHeader',
        );
        request.response.write('proxies: []');
        await request.response.close();
      });
      try {
        final url = 'http://127.0.0.1:${server.port}/permanent';
        final imported = await profiles.importUrl(url);
        expect(imported.expiresAt, isNull);
        expect(imported.effectiveExpiresAt, isNull);

        // Transitioning from a dated expiry back to expire=0 clears expiresAt.
        expireHeader = 'expire=1900000000';
        await profiles.refresh(imported.id);
        expect(profiles.profiles.single.effectiveExpiresAt, isNotNull);
        expireHeader = 'expire=0';
        await profiles.refresh(imported.id);
        expect(profiles.profiles.single.expiresAt, isNull);

        // Legacy persisted 1970-01-01 JSON entries also normalize to null.
        final decoded = ClashProfile.fromJson({
          ...imported.toJson(),
          'expiresAt': DateTime.fromMillisecondsSinceEpoch(0).toIso8601String(),
        });
        expect(decoded.expiresAt, isNull);
        expect(decoded.effectiveExpiresAt, isNull);
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    },
  );
}
