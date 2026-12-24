import 'dart:async';

import 'package:dclash_flutter/services/core/core_config_reconciler.dart';
import 'package:dclash_flutter/services/core/core_metrics_parser.dart';
import 'package:dclash_flutter/services/core/core_route_watcher.dart';
import 'package:dclash_flutter/services/core/core_runtime_poller.dart';
import 'package:dclash_flutter/services/core/runtime_settings.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'a late watch reply cannot replace the next session, owners survive restart',
    () async {
      final stale = Completer<Map<String, int>>();
      final calls = <bool>[];
      final watch = CoreRouteWatcher(
        available: () => true,
        invoke: (method, [argument]) async {
          expect(method, 'watchRoute');
          calls.add(argument as bool);
          if (calls.length == 1) return stale.future;
          return {'core-epoch': 1, 'picks-version': 2};
        },
      );
      addTearDown(watch.dispose);
      final first = Object(), second = Object();
      final pending = watch.set(first, enabled: true);
      watch.reset();
      await watch.restore();
      stale.complete({'core-epoch': 5, 'picks-version': 12});
      await pending;
      expect(watch.state['core-epoch'], 1);
      await watch.set(second, enabled: true);
      await watch.set(first, enabled: false);
      expect(calls, [true, true, true]);
      await watch.set(second, enabled: false);
      expect(calls.last, false);
    },
  );

  test(
    'only adjacent snapshots share timestamps, never counters or metadata',
    () {
      final parser = ConnectionSnapshotParser();
      final row = <String, dynamic>{
        'start': '2026-01-01T09:09:09Z',
        'upload': 3,
      };
      final snapshot = {
        'connections': [row],
      };
      final first = parser.parse(snapshot).single;
      row['upload'] = 10;
      row['metadata'] = {'host': 'changed.invalid'};
      final next = parser.parse(snapshot).single;
      expect(next.startedAt, same(first.startedAt));
      expect(next.upload, 10);
      expect(next.host, 'changed.invalid');
      parser.parse({});
      final fresh = parser.parse(snapshot).single;
      expect(fresh.startedAt, isNot(same(first.startedAt)));
      parser.clear();
      expect(
        parser.parse(snapshot).single.startedAt,
        isNot(same(fresh.startedAt)),
      );
    },
  );

  test(
    'unchanged connection details and idle totals skip redundant refreshes',
    () async {
      var bytes = 10;
      final poller = CoreRuntimePoller(
        invoke: (method, [args]) async => switch (method) {
          'getConnections' => {
            'connections': [
              {'id': 'A', 'start': '2026-01-01T00:00:00Z', 'upload': bytes},
            ],
          },
          _ => {'up': bytes, 'down': 0},
        },
        isCurrent: (_) => true,
        interval: () => 1,
        onError: (error) => fail('$error'),
      );
      var changes = 0;
      final sub = poller.connections.listen((_) => changes++);
      addTearDown(sub.cancel);
      await poller.poll(1);
      await poller.poll(1, forceDetails: true);
      expect(changes, 1);
      final last = poller.trafficUpdate.value!;
      await poller.poll(1);
      expect(poller.trafficUpdate.value, same(last));
      bytes = 50;
      await poller.poll(1);
      expect(poller.trafficUpdate.value?.totalsOnly, isTrue);
      expect(poller.trafficUpdate.value?.connections, same(last.connections));
      await poller.poll(1, forceDetails: true);
      expect(changes, 2);
      expect(poller.connections.single.upload, 50);
    },
  );

  test(
    'preference observers only receive changes to their own values',
    () async {
      final s = SettingsService(memoryOnly: true);
      await s.initialize();
      final changes = <String>[];
      final listeners = [
        s.appearanceState.listen((_) => changes.add('theme')),
        s.dashboardCardsState.listen((_) => changes.add('cards')),
        s.floatingCardLayoutState.listen((_) => changes.add('layout')),
        s.trayState.listen((_) => changes.add('tray')),
        s.shortcutState.listen((_) => changes.add('shortcut')),
        s.proxyViewState.listen((_) => changes.add('nodes')),
        s.proxySelectionsState.listen((_) => changes.add('selection')),
        s.resourcesState.listen((_) => changes.add('resources')),
        s.scriptsState.listen((_) => changes.add('scripts')),
      ];
      addTearDown(() async {
        for (final listener in listeners) {
          await listener.cancel();
        }
      });
      await s.set('windowWidth', 1300);
      await s.set('dashboardCards', ['status']);
      await s.set('floatingCardLayout', false);
      await s.set('mode', 'global');
      await s.set('shortcutsEnabled', true);
      await s.set('proxySort', 'delay');
      await s.set('proxySelections', '{"a":{}}');
      await s.set('scripts', '{}');
      expect(changes, [
        'cards',
        'layout',
        'tray',
        'shortcut',
        'nodes',
        'selection',
        'scripts',
      ]);
      expect(() => s.dashboardCards.add('test'), throwsUnsupportedError);
    },
  );

  test('a previous session cannot block or overwrite a new poll', () async {
    var epoch = 1;
    final delayed = Completer<Map<String, int>>();
    final poller = CoreRuntimePoller(
      invoke: (method, [args]) async {
        if (method == 'getTraffic' && epoch == 1) return delayed.future;
        return {'up': epoch, 'down': epoch * 10};
      },
      isCurrent: (session) => epoch == session,
      interval: () => 1,
      onError: (error) => fail('$error'),
    );
    final pending = poller.poll(1);
    poller.cancel();
    epoch = 2;
    await poller.poll(2);
    expect(poller.upload.value, 2);
    delayed.complete({'up': 1, 'down': 10});
    await pending;
    expect(poller.download.value, 20);
    expect(poller.trafficUpdate.value?.session, 2);
  });

  test('an active profile edit takes priority over a live-only setting', () {
    final previous = CoreConfigSnapshot.fromFields(
      SettingsService.defaults,
      profileId: 'a',
      profileRevision: 3,
    );
    final next = CoreConfigSnapshot.fromFields(
      {...SettingsService.defaults, 'testTimeout': 10000},
      profileId: 'a',
      profileRevision: 4,
    );
    expect(
      CoreConfigReconciler.plan(previous, next, isAndroid: false).tier,
      CoreConfigChangeTier.hotReload,
    );
    expect(
      CoreConfigReconciler.plan(next, next, isAndroid: false).tier,
      CoreConfigChangeTier.none,
    );
    expect(
      CoreConfigReconciler.plan(
        next,
        next,
        isAndroid: false,
        forceProfileApply: true,
      ).tier,
      CoreConfigChangeTier.hotReload,
    );
  });

  group('runtime settings', () {
    late SettingsService settings;
    setUp(() async {
      settings = SettingsService(memoryOnly: true);
      await settings.initialize();
    });

    test('failed apply restores the value after pending writes', () async {
      final runtime = RuntimeSettings(
        settings,
        () async => throw StateError('rejected'),
      );
      final pending = settings.set('mode', 'direct');
      final rejected = runtime.set('mode', 'global');
      await pending;
      await expectLater(rejected, throwsStateError);
      expect(settings.network.mode, 'direct');
    });

    test('a later restore of the same value owns the setting', () async {
      final runtime = RuntimeSettings(settings, () async {
        await settings.restore({'mode': 'global', 'mixedPort': 7895});
        throw StateError('rejected');
      });
      await expectLater(runtime.set('mode', 'global'), throwsStateError);
      expect(settings.network.mode, 'global');
      expect(settings.network.mixedPort, 7895);
    });

    test(
      'serialized operations skip equal lists and recover after failure',
      () async {
        final applied = <int>[];
        final runtime = RuntimeSettings(settings, () async {
          applied.add(settings.network.mixedPort);
          if (applied.length == 1) throw StateError('rejected');
        });
        await runtime.set('bypassDomains', [...settings.network.bypassDomains]);
        final first = runtime.set('mixedPort', 7891);
        final second = runtime.set('mixedPort', 7892);
        await expectLater(first, throwsStateError);
        await second;
        expect(applied, [7891, 7892]);
        expect(settings.network.mixedPort, 7892);
      },
    );
  });
}
