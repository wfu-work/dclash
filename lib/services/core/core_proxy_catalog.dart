import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:get/get.dart';

import '../../domains/proxy_group.dart';
import '../../platform/core_rpc.dart';
import '../settings_service.dart';
import 'core_metrics_parser.dart';
import 'core_proxy_selection_store.dart';

/// Owns the proxy snapshot for one applied configuration. Refreshes compete
/// with selections, while independent node probes can complete concurrently.
class CoreProxyCatalog {
  CoreProxyCatalog({
    required this.invoke,
    required this.settings,
    required this.selections,
    required this.refresh,
  });

  final Future<dynamic> Function(String, [dynamic]) invoke;
  final SettingsService settings;
  final CoreProxySelectionStore selections;
  final Future<void> Function() refresh;
  final groups = <ProxyGroup>[].obs;
  final providers = <Map<String, dynamic>>[].obs;
  final delays = <String, int>{}.obs;
  final _probes = <String, Object>{};
  int _generation = 0;
  int _revision = 0;

  void reset() {
    _generation++;
    _revision++;
    _probes.clear();
    if (delays.isNotEmpty) delays.clear();
    if (groups.isNotEmpty) groups.clear();
    if (providers.isNotEmpty) providers.clear();
  }

  Future<bool> load() async {
    final revision = ++_revision;
    final List<dynamic> results;
    try {
      results = await Future.wait([
        invoke('getProxies'),
        invoke('getExternalProviders'),
      ]);
    } catch (_) {
      if (revision != _revision) return false;
      rethrow;
    }
    if (revision != _revision) return false;
    final nextGroups = _parseGroups(results.first);
    final data = results.last;
    final nextProviders = <Map<String, dynamic>>[
      if (data is List)
        for (final entry in data.whereType<Map>())
          Map<String, dynamic>.from(entry),
    ];
    if (!listEquals(groups, nextGroups)) groups.value = nextGroups;
    if (!const DeepCollectionEquality().equals(providers, nextProviders)) {
      providers.value = nextProviders;
    }
    return true;
  }

  List<ProxyGroup> _parseGroups(dynamic data) {
    if (data is! Map) return [];
    final proxies = data['proxies'];
    if (proxies is! Map) return [];
    final all = data['all'];
    final names = all is List ? all : proxies.keys;
    // A node commonly belongs to many groups. Share its immutable value.
    final nodes = <String, ProxyNode>{};
    ProxyNode node(String name) => nodes.putIfAbsent(name, () {
      final info = proxies[name];
      final delay = delays[name];
      return ProxyNode(
        name: name,
        type: info is Map ? '${info['type'] ?? ''}' : '',
        delay: delay,
        alive: delay == null || delay >= 0,
      );
    });
    final result = <ProxyGroup>[];
    for (final name in names.whereType<String>()) {
      final group = proxies[name];
      if (group is! Map) continue;
      final members = group['all'];
      if (members is! List) continue;
      result.add(
        ProxyGroup(
          name: name,
          type: '${group['type'] ?? 'Selector'}',
          selected: '${group['now'] ?? ''}',
          nodes: members.whereType<String>().map(node).toList(growable: false),
        ),
      );
    }
    return result;
  }

  Future<void> select(String? profileId, String group, String name) async {
    final generation = _generation;
    _revision++;
    final response = coreMap(
      await invoke('changeProxy', {'group-name': group, 'proxy-name': name}),
    );
    _check(response['message']);
    await selections.remember(profileId, group, name);
    if (generation == _generation) await refresh();
  }

  Future<int?> testDelay(String name) async {
    final token = _probes[name] = Object();
    final network = settings.network;
    try {
      final result = await invoke('asyncTestDelay', {
        'proxy-name': name,
        'test-url': network.testUrl,
        'timeout': network.testTimeout,
      });
      if (_probes[name] != token || result == null) return null;
      final value = coreInteger(coreMap(result)['value']);
      if (delays[name] != value) delays[name] = value;
      return value;
    } catch (_) {
      if (_probes[name] != token) return null;
      rethrow;
    } finally {
      if (_probes[name] == token) _probes.remove(name);
    }
  }

  Future<void> testAll() async {
    final generation = _generation;
    final names = {
      for (final group in groups)
        for (final node in group.nodes) node.name,
    }.toList();
    for (var offset = 0; offset < names.length; offset += 8) {
      if (generation != _generation) return;
      await Future.wait(names.skip(offset).take(8).map(testDelay));
    }
    if (generation == _generation) await refresh();
  }

  Future<void> updateProvider(String name) async {
    final generation = _generation;
    _check(await invoke('updateExternalProvider', name));
    if (generation == _generation) await refresh();
  }

  Future<void> updateGeo(String name) async {
    _check(await invoke('updateGeoData', name));
  }

  static void _check(dynamic message) {
    if (message is String && message.isNotEmpty) {
      throw CoreException('core_error', message);
    }
  }
}
