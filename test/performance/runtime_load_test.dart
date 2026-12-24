import 'dart:io';

import 'package:dclash_flutter/app/pages/proxies/proxies_controller.dart';
import 'package:dclash_flutter/domains/clash_connection.dart';
import 'package:dclash_flutter/domains/core_status.dart';
import 'package:dclash_flutter/services/core/core_event_batcher.dart';
import 'package:dclash_flutter/services/core/core_proxy_catalog.dart';
import 'package:dclash_flutter/services/core/core_proxy_selection_store.dart';
import 'package:dclash_flutter/services/core/core_runtime_poller.dart';
import 'package:dclash_flutter/services/core_service.dart';
import 'package:dclash_flutter/services/profile_service.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

/// Local, synthetic workloads. Assert correctness and bounded publication
/// counts in CI. Timings are diagnostic and depend on the host and build mode.
Future<void> measure(String label, Future<void> Function() run) async {
  await run();
  final samples = <int>[];
  for (var i = 0; i < 9; i++) {
    final watch = Stopwatch()..start();
    await run();
    samples.add(watch.elapsedMicroseconds);
  }
  samples.sort();
  debugPrint(
    'LOAD $label median=${samples[4]}us rss=${ProcessInfo.currentRss ~/ (1024 * 1024)}MiB',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('file-backed settings and profile index startup', () async {
    final dir = await Directory.systemTemp.createTemp('dclash_load_');
    addTearDown(() => dir.delete(recursive: true));
    final settings = Directory('${dir.path}/settings');
    await settings.create();
    await File(
      '${settings.path}/preferences.v1.json',
    ).writeAsString('{"schemaVersion":2,"autoStart":false}');
    await measure('settings+profiles', () async {
      final s = SettingsService(directory: dir);
      final profiles = ProfileService(directory: dir);
      try {
        await s.initialize();
        await profiles.initialize();
        expect(s.rawFields['autoStart'], false);
      } finally {
        profiles.onClose();
      }
    });
  });

  test(
    '10000 nodes in four groups share immutable nodes and publish once',
    () async {
      final settings = SettingsService(memoryOnly: true);
      await settings.initialize();
      final names = List.generate(10000, (i) => 'Node ${(i * 7919) % 10000}');
      final groups = ['A', 'B', 'C', 'D'];
      final snapshot = {
        'all': groups,
        'proxies': {
          for (final group in groups)
            group: {'type': 'Selector', 'now': names.first, 'all': names},
          for (final name in names) name: {'type': 'ss'},
        },
      };
      final catalog = CoreProxyCatalog(
        settings: settings,
        selections: CoreProxySelectionStore(settings),
        invoke: (method, [args]) async =>
            method == 'getProxies' ? snapshot : [],
        refresh: () async {},
      );
      var notifications = 0;
      final sub = catalog.groups.listen((_) => notifications++);
      addTearDown(sub.cancel);
      await measure('10000 nodes x4', () async {
        await catalog.load();
      });
      expect(notifications, 1);
      expect(
        catalog.groups.last.nodes.last,
        same(catalog.groups.first.nodes.last),
      );
      final core = CoreService(ProfileService(), settings)
        ..status.value = CoreStatus.running;
      core.groups.addAll(catalog.groups);
      core.delays.addAll({
        for (var i = 0; i < names.length; i++) names[i]: (i * 13) % 700,
      });
      final view = ProxiesController(core, settings);
      addTearDown(view.onClose);
      for (final sort in ['name', 'delay']) {
        await view.setSort(sort);
        await measure('10000 sort $sort', () async {
          final nodes = view.visibleNodes;
          expect(nodes, hasLength(10000));
          expect(nodes.first.name, 'Node 0');
        });
      }
    },
  );

  test(
    '5000 connections retain exact totals and suppress unchanged rows',
    () async {
      final snapshot = {
        'connections': [
          for (var i = 0; i < 5000; i++)
            {
              'id': 'c$i',
              'start': DateTime.utc(2026, 12, 24, 9, 0, 0, i).toIso8601String(),
              'chains': ['N$i', 'Proxy'],
              'metadata': {
                'host': 'node$i.invalid',
                'network': 'tcp',
                'process': 'Client',
              },
              'upload': i,
              'download': i * 2,
            },
        ],
      };
      final poller = CoreRuntimePoller(
        invoke: (method, [args]) async =>
            method == 'getConnections' ? snapshot : {'up': 100, 'down': 200},
        isCurrent: (_) => true,
        interval: () => 1,
        onError: (e) => fail('$e'),
      );
      var events = 0;
      final sub = poller.connections.listen((_) => events++);
      addTearDown(sub.cancel);
      await measure(
        '5000 connections',
        () => poller.poll(1, forceDetails: true),
      );
      expect(events, 1);
      expect(poller.connections.length, 5000);
      expect(poller.trafficUpdate.value!.connections.last.download, 9998);
      expect(poller.trafficUpdate.value!.totals!.total, 300);
      var change = 0;
      await measure('5000 connections 10% churn', () async {
        change++;
        final rows = snapshot['connections']!;
        for (var i = 0; i < rows.length; i += 10) {
          rows[i]['start'] = DateTime.utc(
            2026,
            12,
            24,
            9,
            change,
            0,
            i,
          ).toIso8601String();
          rows[i]['download'] = i + change;
        }
        await poller.poll(1, forceDetails: true);
      });
      expect(poller.connections.first.download, change);
      expect(poller.connections.first.startedAt.minute, change);
      expect(events, change + 1);
    },
  );

  test('100000 logs keep the newest 1000 and emit once per burst', () async {
    final logs = <CoreLog>[].obs;
    final batch = CoreEventBatcher(
      logs: logs,
      requests: <Map<String, dynamic>>[].obs,
      dnsQueries: <Map<String, dynamic>>[].obs,
      delays: <String, int>{}.obs,
    );
    addTearDown(batch.dispose);
    var notifications = 0;
    final sub = logs.listen((_) => notifications++);
    addTearDown(sub.cancel);
    final now = DateTime.now();
    await measure('100000 logs', () async {
      final previous = notifications;
      for (var i = 0; i < 100000; i++) {
        batch.enqueueLog(CoreLog(level: 'info', message: 'log $i', time: now));
      }
      batch.flush();
      expect(logs.length, 1000);
      expect(logs.first.message, 'log 99000');
      expect(logs.last.message, 'log 99999');
      expect(notifications, previous + 1);
    });
  });
}
