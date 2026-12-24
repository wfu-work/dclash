import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../domains/clash_profile.dart';
import '../../../domains/core_status.dart';
import '../../../domains/proxy_group.dart';
import '../../../services/core_ports.dart';
import '../../../services/settings_service.dart';
import '../../../utils/yaml_config.dart';

class ProxiesController extends GetxController {
  ProxiesController(this.core, this.settings);

  final CoreProxyPort core;
  final SettingsService settings;
  final query = ''.obs;
  final selectedGroup = ''.obs;
  final grid = true.obs;
  final testing = <String>{}.obs;
  final testingGroups = <String>{}.obs;
  final expandedGroups = <String, bool>{}.obs;
  final testingAll = false.obs;
  final previewGroups = <ProxyGroup>[].obs;
  final previewLoading = false.obs;
  final _workers = <Worker>[];
  final _scrollControllers = <String, ScrollController>{};
  final _nodeKeys = <String, Map<String, GlobalKey>>{};
  final _gridColumns = <String, int>{};
  int _previewRevision = 0;
  int _runRevision = 0;
  String? _activePath;
  (String, String, String)? _previewKey;
  Future<void>? _previewTask;

  @override
  void onInit() {
    super.onInit();
    grid.value = settings.proxyView.layout != 'list';
    _workers.add(
      ever(
        settings.proxyViewState,
        (view) => grid.value = view.layout != 'list',
      ),
    );
    _workers.add(ever(settings.proxySelectionsState, (_) => refreshPreview()));
    _workers.add(core.profiles.watchCommitted((_) => refreshPreview()));
    _workers.add(
      ever(core.status, (_) {
        _runRevision++;
        refreshPreview();
      }),
    );
    refreshPreview();
  }

  @override
  void onClose() {
    _runRevision++;
    _previewRevision++;
    _previewKey = null;
    _previewTask = null;
    for (final worker in _workers) {
      worker.dispose();
    }
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    _scrollControllers.clear();
    _nodeKeys.clear();
    _gridColumns.clear();
    super.onClose();
  }

  ScrollController scrollControllerFor(String groupName) =>
      _scrollControllers.putIfAbsent(groupName, ScrollController.new);

  GlobalKey nodeKeyFor(String groupName, String nodeName) => _nodeKeys
      .putIfAbsent(groupName, () => <String, GlobalKey>{})
      .putIfAbsent(nodeName, GlobalKey.new);

  void setGridColumns(String groupName, int columns) {
    _gridColumns[groupName] = columns;
  }

  int gridColumnsFor(String groupName, int fallback) =>
      _gridColumns[groupName] ?? fallback;

  List<ProxyGroup> get groups {
    // Preview builds may provide groups without an active profile. An active
    // stopped profile always uses the parsed configuration below.
    final useRuntime =
        core.running ||
        (core.profiles.active == null && core.groups.isNotEmpty);
    return useRuntime ? core.groups : previewGroups;
  }

  bool get hasActiveProfile => core.profiles.active != null;

  /// Reads the active profile for display while the core is stopped. This is
  /// deliberately kept separate from [CoreProxyPort.groups], which represents
  /// the live mihomo state and is empty until the service connects.
  Future<void> refreshPreview() {
    final profile = core.profiles.active;
    final status = core.status.value;
    if (profile?.path != _activePath) {
      _activePath = profile?.path;
      _runRevision++;
      _nodeKeys.clear();
      _gridColumns.clear();
      if (previewGroups.isNotEmpty) previewGroups.clear();
    }
    if (profile == null ||
        (status != CoreStatus.stopped && status != CoreStatus.failed)) {
      _previewRevision++;
      _previewKey = null;
      _previewTask = null;
      if (previewGroups.isNotEmpty) previewGroups.clear();
      previewLoading.value = false;
      return Future.value();
    }
    // Profile content files are immutable. Metadata-only commits and edits
    // to inactive profiles can share the same read, including while in flight.
    final selections = settings.proxySelectionsState.value;
    final key = (profile.id, profile.path, selections);
    if (_previewKey == key && _previewTask != null) return _previewTask!;
    _previewKey = key;
    return _previewTask = _loadPreview(profile, selections, ++_previewRevision);
  }

  Future<void> _loadPreview(
    ClashProfile profile,
    String selections,
    int revision,
  ) async {
    previewLoading.value = true;
    try {
      final content = await core.profiles.readContent(profile);
      if (revision != _previewRevision) return;
      final groups = await compute(_parsePreviewGroups, (
        content,
        profile.id,
        selections,
      ));
      if (revision != _previewRevision) return;
      previewGroups.value = groups;
    } catch (_) {
      // A failed read is retryable. The editor reports configuration errors.
      if (revision == _previewRevision) {
        _previewKey = null;
        if (previewGroups.isNotEmpty) previewGroups.clear();
      }
    } finally {
      if (revision == _previewRevision) previewLoading.value = false;
    }
  }

  ProxyGroup? get group {
    final available = groups;
    return available.firstWhereOrNull(
          (item) => item.name == selectedGroup.value,
        ) ??
        available.firstOrNull;
  }

  String get sort => settings.proxyView.sort;
  bool get hideUnavailable => settings.proxyView.hideUnavailable;
  int? delay(ProxyNode node) =>
      core.running ? core.delays[node.name] ?? node.delay : node.delay;

  List<ProxyNode> get visibleNodes {
    final search = query.value.trim().toLowerCase();
    final source = group?.nodes ?? const <ProxyNode>[];
    final view = settings.proxyView;
    if (search.isEmpty && !view.hideUnavailable && view.sort == 'default') {
      return source;
    }
    final filtered = source.where((node) {
      if (search.isNotEmpty &&
          !'${node.name} ${node.type}'.toLowerCase().contains(search)) {
        return false;
      }
      if (!view.hideUnavailable) return true;
      final latency = delay(node);
      return latency == null ? node.alive : latency >= 0;
    });
    // Read each reactive delay or normalized name once, outside the sort
    // comparator. No derived key survives the current filter operation.
    switch (view.sort) {
      case 'name':
        final keyed = [for (final n in filtered) (n.name.toLowerCase(), n)];
        keyed.sort((a, b) => a.$1.compareTo(b.$1));
        return [for (final entry in keyed) entry.$2];
      case 'delay':
        int latency(ProxyNode node) => switch (delay(node)) {
          null => 1 << 30,
          < 0 => 1 << 31,
          final value => value,
        };
        final keyed = [for (final n in filtered) (latency(n), n)];
        keyed.sort((a, b) {
          final order = a.$1.compareTo(b.$1);
          return order == 0 ? a.$2.name.compareTo(b.$2.name) : order;
        });
        return [for (final entry in keyed) entry.$2];
      default:
        return filtered.toList();
    }
  }

  Future<void> setSort(String value) => settings.set('proxySort', value);
  Future<void> setHideUnavailable(bool value) =>
      settings.set('hideUnavailable', value);

  Future<void> toggleLayout() async {
    final next = !grid.value;
    await settings.set('proxyLayout', next ? 'grid' : 'list');
    grid.value = next;
  }

  bool isExpanded(ProxyGroup value) => expandedGroups[value.name] ?? true;

  void toggleGroup(ProxyGroup value) {
    expandedGroups[value.name] = !isExpanded(value);
  }

  Future<void> select(ProxyNode node) async {
    final current = group;
    if (current != null && current.selectable) {
      await core.selectProxy(current.name, node.name);
    }
  }

  Future<void> test(ProxyNode node) async {
    if (!testing.add(node.name)) return;
    try {
      await core.testDelay(node.name);
    } finally {
      testing.remove(node.name);
    }
  }

  Future<void> testGroup(ProxyGroup value) async {
    if (!testingGroups.add(value.name)) return;
    try {
      final nodes = value.nodes;
      final revision = _runRevision;
      for (var offset = 0; offset < nodes.length; offset += 8) {
        if (revision != _runRevision || !core.running) return;
        await Future.wait(nodes.skip(offset).take(8).map(test));
      }
      if (revision == _runRevision && core.running) {
        await core.refreshRuntime();
      }
    } finally {
      testingGroups.remove(value.name);
    }
  }

  Future<void> testAll() async {
    if (testingAll.value) return;
    testingAll.value = true;
    try {
      await core.testAll();
    } finally {
      testingAll.value = false;
    }
  }

  static Map<String, String> _savedProxySelections(
    String profileId,
    String raw,
  ) {
    if (raw.trim().isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      final profile = decoded is Map ? decoded[profileId] : null;
      if (profile is! Map) return <String, String>{};
      return {
        for (final entry in profile.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } on Object {
      return <String, String>{};
    }
  }

  static List<ProxyGroup> _parsePreviewGroups((String, String, String) input) {
    final (content, profileId, selections) = input;
    final config = parseConfig(content);
    final savedSelections = _savedProxySelections(profileId, selections);
    final nodesByName = <String, ProxyNode>{};
    for (final raw in config['proxies'] as List? ?? const []) {
      if (raw is! Map || raw['name'] is! String || raw['type'] is! String) {
        continue;
      }
      final name = raw['name'] as String;
      nodesByName[name] = ProxyNode(name: name, type: raw['type'] as String);
    }

    final groupTypes = <String, String>{};
    final rawGroups = config['proxy-groups'] as List? ?? const [];
    for (final raw in rawGroups) {
      if (raw is Map && raw['name'] is String && raw['type'] is String) {
        groupTypes[raw['name'] as String] = raw['type'] as String;
      }
    }

    final result = <ProxyGroup>[];
    for (final raw in rawGroups) {
      if (raw is! Map || raw['name'] is! String || raw['type'] is! String) {
        continue;
      }
      final name = raw['name'] as String;
      final type = raw['type'] as String;
      final names = _proxyNames(raw['proxies']);
      final effectiveNames = names.isEmpty && nodesByName.isNotEmpty
          ? nodesByName.keys.toList()
          : names;
      final nodes = <ProxyNode>[];
      final seen = <String>{};
      for (final nodeName in effectiveNames) {
        if (!seen.add(nodeName)) continue;
        nodes.add(
          nodesByName[nodeName] ??
              ProxyNode(
                name: nodeName,
                type: groupTypes[nodeName] ?? _builtInType(nodeName),
              ),
        );
      }
      final saved = savedSelections[name];
      final selected = saved != null && nodes.any((node) => node.name == saved)
          ? saved
          : raw['now'] is String && (raw['now'] as String).isNotEmpty
          ? raw['now'] as String
          : nodes.firstOrNull?.name ?? '';
      result.add(
        ProxyGroup(name: name, type: type, selected: selected, nodes: nodes),
      );
    }

    if (result.isEmpty && nodesByName.isNotEmpty) {
      final nodes = nodesByName.values.toList(growable: false);
      result.add(
        ProxyGroup(
          name: '全部节点',
          type: 'Proxy',
          selected: nodes.first.name,
          nodes: nodes,
        ),
      );
    }
    return result;
  }

  static List<String> _proxyNames(dynamic value) => value is List
      ? value.whereType<String>().where((name) => name.isNotEmpty).toList()
      : const [];

  static String _builtInType(String name) {
    switch (name.toUpperCase()) {
      case 'DIRECT':
      case 'REJECT':
      case 'REJECT-DROP':
      case 'PASS':
        return 'Built-in';
      default:
        return 'Proxy group';
    }
  }
}
