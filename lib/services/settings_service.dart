import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../domains/resource_item.dart';
import '../domains/settings_slices.dart';
import '../storage/local_json_store.dart';
import '../storage/restore_transaction.dart';
import 'committed_state.dart';

class SettingsService extends GetxService {
  SettingsService({this.memoryOnly = false, this.preferences, this.directory});

  static const storageKey = 'cloudrift.settings.v1';
  static const currentSchemaVersion = 2;
  static const heavyBlobKeys = {'scripts', 'resources', 'proxySelections'};

  final bool memoryOnly;
  final SharedPreferences? preferences;
  final Directory? directory;
  SharedPreferences? _preferences;
  LocalJsonStore? _coreStore;
  final Map<String, LocalJsonStore> _blobStores = <String, LocalJsonStore>{};
  final Map<String, dynamic> _unknownFields = <String, dynamic>{};

  final fields = <String, dynamic>{}.obs;
  final appearanceVersion = 0.obs;
  final networkVersion = 0.obs;
  final observabilityVersion = 0.obs;
  final recoveredFromCorruption = false.obs;
  String? corruptPayload;

  final _secrets = <String, String>{};
  final _secure = const FlutterSecureStorage();
  Future<void> _writes = Future.value();
  final _writeVersions = <String, int>{};
  String? _validatedResources;

  final appearanceState = AppearanceSettings.fromMap(defaults).obs;
  final networkState = NetworkSettings.fromMap(defaults).obs;
  final observabilityState = ObservabilitySettings.fromMap(defaults).obs;
  final dashboardCardsState = Rx<List<String>>(
    List<String>.unmodifiable(defaults['dashboardCards'] as List),
  );
  final floatingCardLayoutState = true.obs;
  final proxyViewState = Rx(proxyViewSettings(defaults));
  final trayState = Rx(traySettings(defaults));
  final shortcutState = Rx(shortcutSettings(defaults));
  final scriptsState = ''.obs;
  final resourcesState = ''.obs;
  final proxySelectionsState = '{}'.obs;
  Map<String, dynamic> _snapshot = const {};

  /// An immutable, non-reactive snapshot. RxMap.value registers the enclosing
  /// Obx even when the caller only wants a single slice.
  Map<String, dynamic> get rawFields => _snapshot;
  List<String> get dashboardCards => dashboardCardsState.value;
  bool get floatingCardLayout => floatingCardLayoutState.value;
  ProxyViewSettings get proxyView => proxyViewState.value;
  AppearanceSettings get appearance => appearanceState.value;
  NetworkSettings get network => networkState.value;
  ObservabilitySettings get observability => observabilityState.value;

  static const defaults = <String, dynamic>{
    'mode': 'rule',
    'mixedPort': 7890,
    'systemProxy': false,
    'tunEnabled': false,
    'allowLan': false,
    'ipv6': false,
    'logLevel': 'info',
    'stack': 'mixed',
    'themeMode': 'system',
    'pureBlack': false,
    'floatingCardLayout': true,
    'motionPreference': 'system',
    'fontFamily': 'system',
    'locale': 'zh_CN',
    'accent': 'blue',
    'dnsOverride': '',
    'tunOverride': '',
    'snifferOverride': '',
    'ntpOverride': '',
    'addedRules': '',
    'hosts': '',
    'controllerEnabled': false,
    'controllerPort': 19090,
    'scripts': '',
    'resources': '',
    // Tracks one-time dashboard layout upgrades without re-enabling cards the
    // user has explicitly hidden.
    'dashboardLayoutVersion': 3,
    'dashboardCards': [
      'status',
      'outboundMode',
      'runtimeResources',
      'currentProfile',
      'currentOutbound',
      'healthSummary',
      'todayTraffic',
      'proxyGroups',
      'connections',
      'recentEvents',
      'serviceStatus',
    ],
    'proxySort': 'default',
    'proxyLayout': 'grid',
    'hideUnavailable': false,
    // Selected proxy nodes are stored by profile id and proxy group name.
    // The JSON string keeps the settings schema backward compatible while
    // allowing selections to be restored before the native core starts.
    'proxySelections': '{}',
    // Connections start automatically when an active profile is available.
    // Users can disable this in Startup & Window settings.
    'autoStart': true,
    'launchAtLogin': false,
    'minimizeToTray': true,
    'startHidden': false,
    'rememberWindowSize': true,
    'windowWidth': 1240,
    'windowHeight': 850,
    'shortcutsEnabled': false,
    'shortcutWindow': 'ctrl+alt+w',
    'shortcutConnection': 'ctrl+alt+c',
    'shortcutMode': 'ctrl+alt+m',
    'notifyProfileFailure': true,
    'nativeNotifications': false,
    'historyRetentionDays': 30,
    'recordTraffic': true,
    'recordTimeline': true,
    'recordNodeQuality': true,
    'recordHealthHistory': true,
    'pollIntervalSeconds': 1,
    'backgroundIntervalSeconds': 5,
    'reduceBackgroundRefresh': true,
    'autoCheckUpdates': false,

    'webdavUrl': '',
    'webdavUser': '',
    'testUrl': 'https://www.gstatic.com/generate_204',
    'testTimeout': 5000,
    'bypassDomains': ['localhost', '*.local', '127.*', '10.*', '192.168.*'],
    'accessControlEnabled': false,
    'accessControlMode': 'rejectSelected',
    'accessControlPackages': <String>[],
    'allowBypass': true,
    'unifiedDelay': true,
    'tcpConcurrent': true,
  };

  bool get _fileBacked => !memoryOnly && directory != null;

  void _initStores() {
    if (!_fileBacked || _coreStore != null) return;
    final settingsDir = Directory(p.join(directory!.path, 'settings'));
    final blobsDir = Directory(p.join(settingsDir.path, 'blobs'));
    _coreStore = PrivateFileJsonStore(
      directory: settingsDir,
      filename: 'preferences.v1.json',
    );
    for (final key in heavyBlobKeys) {
      _blobStores[key] = PrivateFileJsonStore(
        directory: blobsDir,
        filename: '$key.v1.txt',
      );
    }
  }

  Future<void> initialize() async {
    recoveredFromCorruption.value = false;
    corruptPayload = null;
    _unknownFields.clear();

    String? stored;
    var migratedFromLegacy = false;
    SharedPreferences? legacyPrefs;

    if (_fileBacked) {
      await RestoreTransaction(directory!).recover();
      _initStores();
      try {
        stored = await _coreStore!.read();
      } on FormatException catch (_) {
        recoveredFromCorruption.value = true;
      }
      if (stored == null && !recoveredFromCorruption.value) {
        try {
          legacyPrefs = preferences ?? await SharedPreferences.getInstance();
          stored = legacyPrefs.getString(storageKey);
          migratedFromLegacy = stored != null && stored.isNotEmpty;
        } on Object {
          stored = null;
        }
      }
    } else if (!memoryOnly) {
      _preferences ??= preferences ?? await SharedPreferences.getInstance();
      stored = _preferences?.getString(storageKey);
    }

    final decoded = <String, dynamic>{};
    if (stored != null && stored.isNotEmpty) {
      try {
        decoded.addAll(_decode(stored));
      } on FormatException {
        recoveredFromCorruption.value = true;
        corruptPayload = stored;
      }
    }

    final hadInlineBlobs = decoded.keys.any(heavyBlobKeys.contains);
    final storedSchemaVersion = decoded['schemaVersion'];
    final values = <String, dynamic>{};
    for (final entry in decoded.entries) {
      if (entry.key == 'schemaVersion') continue;
      if (defaults.containsKey(entry.key)) {
        values[entry.key] = entry.value;
      } else {
        _unknownFields[entry.key] = entry.value;
      }
    }

    final inlineBlobs = <String, String>{};
    if (_fileBacked) {
      // Recovery and the preferences read must finish before any blob read.
      // The three files themselves have independent corruption handling.
      await Future.wait(
        heavyBlobKeys.map((key) async {
          final inline = values[key];
          if (inline is String) inlineBlobs[key] = inline;
          try {
            final blobText = await _blobStores[key]!.read();
            if (blobText != null) values[key] = blobText;
          } on FormatException {
            recoveredFromCorruption.value = true;
            values.remove(key);
          }
        }),
      );
    }

    _migrateDashboardLayout(values);
    Map<String, dynamic> validated;
    try {
      validated = _validated({...defaults, ...values});
    } on FormatException {
      recoveredFromCorruption.value = true;
      corruptPayload ??= stored;
      _unknownFields.clear();
      validated = _validated({...defaults});
    }

    if (_fileBacked &&
        !recoveredFromCorruption.value &&
        (migratedFromLegacy ||
            hadInlineBlobs ||
            (stored != null &&
                stored.isNotEmpty &&
                storedSchemaVersion != currentSchemaVersion))) {
      await RestoreTransaction(directory!).commit({
        for (final key in inlineBlobs.keys)
          RestoreDocument.values.byName(key): validated[key] as String,
        RestoreDocument.preferences: _encodeCore(validated),
      });
      if (migratedFromLegacy && legacyPrefs != null) {
        try {
          await legacyPrefs.remove(storageKey);
        } on Object {
          // Best-effort cleanup after atomic file migration.
        }
      }
    }

    _validatedResources = validated['resources'] as String?;
    _publishFields(validated, bumpVersions: false);
  }

  static void _migrateDashboardLayout(Map<String, dynamic> values) {
    final version = values['dashboardLayoutVersion'];
    if (version is int && version >= 3) return;
    final layout = values['dashboardCards'];
    if (layout is List &&
        layout.isNotEmpty &&
        layout.every((item) => item is String)) {
      final cards = List<String>.from(layout);
      final isBeforeVersionTwo =
          version == null || version is! int || version < 2;
      if (version == null && !cards.contains('runtimeResources')) {
        final after = cards.indexOf('currentOutbound');
        cards.insert(after < 0 ? cards.length : after + 1, 'runtimeResources');
      }
      const previousDefault = [
        'status',
        'outboundMode',
        'currentProfile',
        'currentOutbound',
        'runtimeResources',
        'proxyGroups',
        'connections',
        'serviceStatus',
      ];
      bool matches(List<String> expected) =>
          cards.length == expected.length &&
          Iterable<int>.generate(
            cards.length,
          ).every((i) => cards[i] == expected[i]);
      if (isBeforeVersionTwo && matches(previousDefault)) {
        cards
          ..remove('runtimeResources')
          ..insert(2, 'runtimeResources');
      }
      const overviewDefault = [
        'status',
        'outboundMode',
        'runtimeResources',
        'currentProfile',
        'currentOutbound',
        'proxyGroups',
        'connections',
        'serviceStatus',
      ];
      values['dashboardCards'] = matches(overviewDefault)
          ? List<String>.from(defaults['dashboardCards'] as List)
          : cards;
    }
    values['dashboardLayoutVersion'] = 3;
  }

  static Map<String, dynamic> _decode(String value) {
    try {
      return Map<String, dynamic>.from(jsonDecode(value) as Map);
    } on Object catch (error) {
      throw FormatException('Settings could not be read: $error');
    }
  }

  T value<T>(String key) => fields[key] as T;

  static Map<String, dynamic> validate(Map<String, dynamic> values) =>
      _validated({...defaults, ...values});

  Future<void> setAll(Map<String, dynamic> values) => _enqueue(() async {
    if (values.keys.any((key) => !defaults.containsKey(key))) {
      throw const FormatException('Unknown setting');
    }
    final skipResources = !values.containsKey('resources')
        ? _validatedResources
        : null;
    await _persist(
      _validated({
        ...rawFields,
        ...values,
      }, skipValidatedResources: skipResources),
      touchedKeys: values.keys.toSet(),
    );
  });

  Future<void> set(String key, dynamic value) =>
      _enqueue(() => _setNow(key, value));

  Future<void> _setNow(String key, dynamic value) async {
    if (!defaults.containsKey(key)) {
      throw ArgumentError.value(key, 'key', 'Unknown setting');
    }
    final skipResources = key != 'resources' ? _validatedResources : null;
    await _persist(
      _validated({
        ...rawFields,
        key: value,
      }, skipValidatedResources: skipResources),
      touchedKeys: {key},
    );
  }

  /// Capture the previous value inside the same queue as restores. The undo
  /// becomes a no-op after any later write to this key, even an equal value.
  Future<Future<void> Function()?> setReversibly(String key, dynamic value) =>
      _enqueue(() async {
        final previous = rawFields[key];
        if (rawFields.containsKey(key) && _sameSettingValue(previous, value)) {
          return null;
        }
        await _setNow(key, value);
        final version = _writeVersions[key];
        return () => _enqueue(() async {
          if (_writeVersions[key] == version) await _setNow(key, previous);
        });
      });

  /// Compares inside the persistence queue, including any pending restore.
  Future<bool> compareAndSetString(
    String key, {
    required String expected,
    required String value,
  }) => _enqueue(() async {
    if (defaults[key] is! String) {
      throw ArgumentError.value(key, 'key', 'Expected a string setting');
    }
    if (rawFields[key] != expected) return false;
    await _setNow(key, value);
    return true;
  });

  Future<void> restore(Map<String, dynamic> values, {String? profileIndex}) =>
      _enqueue(() async {
        if (profileIndex != null && !_fileBacked) {
          throw StateError(
            'A joint profile restore requires file-backed settings.',
          );
        }
        final known = Map<String, dynamic>.from(values)
          ..removeWhere((key, _) => !defaults.containsKey(key));
        _migrateDashboardLayout(known);
        await _persist(
          _validated({...defaults, ...known}),
          touchedKeys: null,
          profileIndex: profileIndex,
        );
      });

  Map<String, dynamic> export() => {
    for (final entry in fields.entries)
      if (defaults.containsKey(entry.key))
        entry.key: entry.value is List
            ? List.of(entry.value as List)
            : entry.value,
  };

  String _encodeCore(Map<String, dynamic> next) => jsonEncode({
    'schemaVersion': currentSchemaVersion,
    ..._unknownFields,
    for (final entry in next.entries)
      if (!heavyBlobKeys.contains(entry.key)) entry.key: entry.value,
  });

  String _encodeLegacy(Map<String, dynamic> next) => jsonEncode({
    'schemaVersion': currentSchemaVersion,
    ..._unknownFields,
    ...next,
  });

  Future<void> _persist(
    Map<String, dynamic> next, {
    required Set<String>? touchedKeys,
    String? profileIndex,
  }) async {
    if (_fileBacked) {
      _initStores();
      final blobsToWrite = touchedKeys == null
          ? heavyBlobKeys
          : touchedKeys.where(heavyBlobKeys.contains);
      final documents = {
        for (final key in blobsToWrite)
          RestoreDocument.values.byName(key): next[key] as String,
        if (touchedKeys == null ||
            touchedKeys.any((key) => !heavyBlobKeys.contains(key)))
          RestoreDocument.preferences: _encodeCore(next),
        RestoreDocument.profiles: ?profileIndex,
      };
      if (documents.length > 1) {
        await RestoreTransaction(directory!).commit(documents);
      } else if (documents.isNotEmpty) {
        final entry = documents.entries.single;
        final store = entry.key == RestoreDocument.preferences
            ? _coreStore!
            : _blobStores[entry.key.name]!;
        await store.write(entry.value);
      }
    } else if (!memoryOnly) {
      final saved = await _preferences!.setString(
        storageKey,
        _encodeLegacy(next),
      );
      if (!saved) throw StateError('Could not save settings');
    }
    for (final key in touchedKeys ?? next.keys) {
      _writeVersions[key] = (_writeVersions[key] ?? 0) + 1;
    }
    _validatedResources = next['resources'] as String?;
    _publishFields(next, bumpVersions: true);
  }

  void _publishFields(Map<String, dynamic> next, {required bool bumpVersions}) {
    final old = _snapshot;
    if (old.length == next.length &&
        next.entries.every(
          (entry) => _sameSettingValue(old[entry.key], entry.value),
        )) {
      return;
    }
    final look = AppearanceSettings.fromMap(next);
    final connection = NetworkSettings.fromMap(next);
    final history = ObservabilitySettings.fromMap(next);
    _snapshot = Map.unmodifiable(next);
    // Publish the complete map only once. Slice subscribers are notified
    // exclusively when the value in their domain has changed.
    publishCommitted(() => fields.assignAll(Map.of(next)));
    void updateSlice<T>(Rx<T> state, T value, [RxInt? version]) {
      if (state.value == value) return;
      publishCommitted(() => state.value = value);
      if (bumpVersions && version != null) {
        publishCommitted(() => version.value++);
      }
    }

    updateSlice(observabilityState, history, observabilityVersion);
    updateSlice(networkState, connection, networkVersion);
    updateSlice(appearanceState, look, appearanceVersion);
    if (!_sameSettingValue(next['dashboardCards'], old['dashboardCards'])) {
      updateSlice(
        dashboardCardsState,
        List<String>.unmodifiable(next['dashboardCards'] as List),
      );
    }
    updateSlice(floatingCardLayoutState, next['floatingCardLayout'] as bool);
    updateSlice(proxyViewState, proxyViewSettings(next));
    updateSlice(trayState, traySettings(next));
    updateSlice(shortcutState, shortcutSettings(next));
    updateSlice(scriptsState, next['scripts'] as String);
    updateSlice(resourcesState, next['resources'] as String);
    updateSlice(proxySelectionsState, next['proxySelections'] as String);
  }

  static bool _sameSettingValue(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
      return true;
    }
    return a == b;
  }

  Future<T> _enqueue<T>(Future<T> Function() write) {
    final result = _writes.then((_) => write());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<String> readSecret(String key) async {
    if (memoryOnly) return _secrets[key] ?? '';
    return await _secure.read(key: 'cloudrift.$key') ?? '';
  }

  Future<void> writeSecret(String key, String value) async {
    if (memoryOnly) {
      _secrets[key] = value;
    } else {
      await _secure.write(key: 'cloudrift.$key', value: value);
    }
  }

  static Map<String, dynamic> _validated(
    Map<String, dynamic> data, {
    String? skipValidatedResources,
  }) {
    for (final entry in defaults.entries) {
      final value = data[entry.key];
      final valid = switch (entry.value) {
        bool() => value is bool,
        int() => value is int,
        String() => value is String,
        List() => value is List && value.every((item) => item is String),
        _ => false,
      };
      if (!valid) throw FormatException('Invalid setting: ${entry.key}');
    }
    if (!['rule', 'global', 'direct'].contains(data['mode'])) {
      throw const FormatException('Invalid routing mode');
    }
    if (!['mixed', 'system', 'gvisor'].contains(data['stack'])) {
      throw const FormatException('Invalid TUN stack');
    }
    final port = data['mixedPort'] as int;
    if (port < 1 || port > 65535) {
      throw const FormatException('Port must be between 1 and 65535');
    }
    if (!['system', 'light', 'dark'].contains(data['themeMode'])) {
      throw const FormatException('Invalid theme mode');
    }
    if (!['zh_CN', 'en_US'].contains(data['locale'])) {
      throw const FormatException('Invalid language');
    }
    for (final choice in {
      'accent': ['blue', 'purple', 'green', 'orange', 'pink'],
      'motionPreference': ['system', 'full', 'reduced'],
      'fontFamily': ['system', 'JetBrainsMono'],
      'proxySort': ['default', 'name', 'delay'],
      'proxyLayout': ['grid', 'list'],
      'accessControlMode': ['rejectSelected', 'acceptSelected'],
    }.entries) {
      if (!choice.value.contains(data[choice.key])) {
        throw FormatException('Invalid setting: ${choice.key}');
      }
    }
    final controllerPort = data['controllerPort'] as int;
    if (controllerPort < 1 ||
        controllerPort > 65535 ||
        controllerPort == port) {
      throw const FormatException(
        'Controller port must be valid and differ from the mixed port',
      );
    }
    final testUri = Uri.tryParse(data['testUrl'] as String);
    if (testUri == null ||
        testUri.scheme != 'https' ||
        testUri.host.isEmpty ||
        testUri.userInfo.isNotEmpty) {
      throw const FormatException('Use an HTTPS test URL');
    }
    final dashboard = data['dashboardCards'] as List;
    final availableCards = defaults['dashboardCards'] as List;
    if (dashboard.isEmpty ||
        dashboard.toSet().length != dashboard.length ||
        dashboard.any((key) => !availableCards.contains(key))) {
      throw const FormatException('Invalid dashboard layout');
    }
    if (![
      'silent',
      'error',
      'warning',
      'info',
      'debug',
    ].contains(data['logLevel'])) {
      throw const FormatException('Invalid log level');
    }
    final timeout = data['testTimeout'] as int;
    if (timeout < 1000 || timeout > 60000) {
      throw const FormatException('Timeout must be between 1000 and 60000 ms');
    }
    final retention = data['historyRetentionDays'] as int;
    if (![7, 14, 30, 90].contains(retention)) {
      throw const FormatException('Invalid history retention');
    }
    if (![1, 2, 5].contains(data['pollIntervalSeconds']) ||
        ![5, 10, 30].contains(data['backgroundIntervalSeconds'])) {
      throw const FormatException('Invalid refresh interval');
    }
    for (final key in ['windowWidth', 'windowHeight']) {
      final value = data[key] as int;
      final minimum = key == 'windowWidth' ? 390 : 640;
      if (value < minimum || value > 4096) {
        throw FormatException('Invalid window dimension: $key');
      }
    }
    final bindings = <String>{};
    for (final key in [
      'shortcutWindow',
      'shortcutConnection',
      'shortcutMode',
    ]) {
      final value = data[key] as String;
      if (!RegExp(
            r'^(ctrl|alt|shift|meta)(\+(ctrl|alt|shift|meta))*\+[a-z0-9]$',
          ).hasMatch(value) ||
          !bindings.add((value.split('+')..sort()).join('+'))) {
        throw const FormatException(
          'Shortcut bindings must be valid and unique',
        );
      }
      final parts = value.split('+');
      if (parts.toSet().length != parts.length) {
        throw const FormatException('Shortcut modifiers must be unique');
      }
    }
    final resourcesRaw = data['resources'] as String;
    if (skipValidatedResources == null ||
        resourcesRaw != skipValidatedResources) {
      ResourceEnvelope.decode(resourcesRaw);
    }
    return {
      for (final entry in data.entries)
        entry.key: entry.value is List
            ? List<String>.unmodifiable((entry.value as List).cast<String>())
            : entry.value,
    };
  }
}
