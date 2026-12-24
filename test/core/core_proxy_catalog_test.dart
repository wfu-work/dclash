import 'dart:async';

import 'package:dclash_flutter/domains/proxy_group.dart';
import 'package:dclash_flutter/services/core/core_proxy_catalog.dart';
import 'package:dclash_flutter/services/core/core_proxy_selection_store.dart';
import 'package:dclash_flutter/services/settings_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'core_service_test.dart' show proxySnapshot;

void main() {
  late CoreProxyCatalog catalog;
  late List<Completer<int>> probes;
  late int refreshes;
  late String selected;
  late int providerCount;
  setUp(() async {
    final settings = SettingsService(memoryOnly: true);
    await settings.initialize();
    probes = [];
    refreshes = 0;
    selected = 'Tokyo';
    providerCount = 1;
    catalog = CoreProxyCatalog(
      settings: settings,
      selections: CoreProxySelectionStore(settings),
      refresh: () async {
        refreshes++;
      },
      invoke: (method, [args]) async {
        switch (method) {
          case 'getProxies':
            return proxySnapshot(selected);
          case 'getExternalProviders':
            return [
              {
                'name': 'P',
                'usage': {'count': providerCount},
              },
            ];
          case 'asyncTestDelay':
            final probe = Completer<int>();
            probes.add(probe);
            return {'value': await probe.future};
          default:
            throw StateError(method);
        }
      },
    );
  });
  test(
    'unchanged snapshots stay silent, each changed list publishes once',
    () async {
      final groupChanges = <int>[];
      var providerChanges = 0;
      final groups = ever(
        catalog.groups,
        (value) => groupChanges.add(value.length),
      );
      final providers = ever(catalog.providers, (_) => providerChanges++);
      addTearDown(groups.dispose);
      addTearDown(providers.dispose);
      await catalog.load();
      await catalog.load();
      expect(
        catalog.groups.first.nodes.first,
        same(catalog.groups.last.nodes.first),
      );
      selected = 'Seoul';
      await catalog.load();
      expect(groupChanges, [2, 2]);
      expect(providerChanges, 1);
      providerCount++;
      await catalog.load();
      expect(groupChanges, [2, 2]);
      expect(providerChanges, 2);
    },
  );

  test('a late failure belongs to its original session', () async {
    final old = catalog.testDelay('Tokyo');
    catalog.reset();
    final current = catalog.testDelay('Tokyo');
    probes.first.completeError(StateError('closed'));
    expect(await old, isNull);
    probes.last.completeError(StateError('current failure'));
    await expectLater(current, throwsStateError);
  });

  test('only the newest probe for a node can publish', () async {
    final older = catalog.testDelay('Tokyo');
    final newer = catalog.testDelay('Tokyo');
    probes.last.complete(20);
    expect(await newer, 20);
    probes.first.complete(80);
    expect(await older, isNull);
    expect(catalog.delays['Tokyo'], 20);
  });

  test('reset drops late results and cancels the rest of a batch', () async {
    catalog.groups.add(
      ProxyGroup(
        name: 'Group',
        type: 'Selector',
        selected: '0',
        nodes: List.generate(20, (i) => ProxyNode(name: '$i', type: 'SS')),
      ),
    );
    final pending = catalog.testAll();
    expect(probes, hasLength(8));
    catalog.reset();
    for (final probe in probes) {
      probe.complete(25);
    }
    await pending;
    expect(probes, hasLength(8));
    expect(catalog.delays, isEmpty);
    expect(refreshes, 0);
  });
}
