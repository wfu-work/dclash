import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domains/clash_connection.dart';
import '../domains/core_status.dart';
import '../domains/proxy_group.dart';
import '../domains/traffic_statistics.dart';
import '../platform/core_error.dart';
import '../platform/core_lifecycle.dart';
import '../platform/core_rpc.dart';
import '../platform/core_runtime.dart';
import '../platform/helper_client.dart';
import '../platform/port_conflict.dart';
import '../platform/startup.dart';
import '../storage/atomic_file.dart';
import 'config_builder.dart';
import 'core/core_config_reconciler.dart';
import 'core/core_event_batcher.dart';
import 'core/core_proxy_selection_store.dart';
import 'core/core_recovery_controller.dart';
import 'core_ports.dart';
import 'profile_service.dart';
import 'settings_service.dart';

class CoreService extends GetxService
    with WidgetsBindingObserver
    implements
        CoreActivityPort,
        CoreLifecyclePort,
        CoreProfilePort,
        CoreProxyPort {
  CoreService(
    this.profiles,
    this.settings, {
    this.preview = false,
    CoreRuntime Function()? runtimeFactory,
    Future<Directory> Function()? supportDirectory,
    PortInspector? portInspector,
    this.recoveryBaseDelay = const Duration(seconds: 1),
    this.recoveryStablePeriod = const Duration(seconds: 30),
    this.eventBatchWindow = Duration.zero,
    bool? isAndroid,
  }) : _runtimeFactory = runtimeFactory ?? createCoreRuntime,
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
       _portInspector =
           portInspector ??
           (!preview && runtimeFactory == null
               ? const SystemPortInspector()
               : const AlwaysAvailablePortInspector()),
       _isAndroid = isAndroid ?? Platform.isAndroid {
    _lifecycle = CoreLifecycle(
      apply: _applyIntent,
      cancelStart: () => _runtime?.cancelPendingStart(),
    );
    _recovery = CoreRecoveryController(
      baseDelay: recoveryBaseDelay,
      stablePeriod: recoveryStablePeriod,
      canSchedule: () => !preview && !_maintenance && !_lifecycle.desired,
      isRunning: () => running,
      requestStart: () => _lifecycle.request(true),
      requestStop: () => _lifecycle.request(false),
      markFailed: () => status.value = CoreStatus.failed,
      onError: _recordError,
    );
    _eventBatcher = CoreEventBatcher(
      logs: logs,
      requests: requests,
      dnsQueries: dnsQueries,
      delays: delays,
      batchWindow: eventBatchWindow,
    );
    _selectionStore = CoreProxySelectionStore(settings, onError: _recordError);
  }

  @override
  final ProfileService profiles;
  @override
  final SettingsService settings;
  final bool preview;
  final CoreRuntime Function() _runtimeFactory;
  final Future<Directory> Function() _supportDirectory;
  final PortInspector _portInspector;
  final Duration recoveryBaseDelay;
  final Duration recoveryStablePeriod;
  final Duration eventBatchWindow;
  final bool _isAndroid;

  late final CoreLifecycle _lifecycle;
  late final CoreRecoveryController _recovery;
  late final CoreEventBatcher _eventBatcher;
  late final CoreProxySelectionStore _selectionStore;

  @override
  final status = CoreStatus.stopped.obs;
  final error = RxnString();
  final errorCategory = Rxn<CoreErrorCategory>();
  final portConflict = Rxn<PortConflictInfo>();
  RxBool get recovering => _recovery.recovering;
  RxBool get recoveryExhausted => _recovery.recoveryExhausted;
  RxInt get recoveryAttempt => _recovery.recoveryAttempt;

  @override
  final groups = <ProxyGroup>[].obs;
  @override
  final connections = <ClashConnection>[].obs;
  final trafficUpdate = Rxn<CoreTrafficUpdate>();
  @override
  final logs = <CoreLog>[].obs;
  @override
  final requests = <Map<String, dynamic>>[].obs;
  @override
  final dnsQueries = <Map<String, dynamic>>[].obs;
  final providers = <Map<String, dynamic>>[].obs;
  final routeState = <String, dynamic>{}.obs;
  final _routeWatchers = <Object>{};
  final upload = 0.obs,
      download = 0.obs,
      totalUpload = 0.obs,
      totalDownload = 0.obs,
      memory = 0.obs;
  final startedAt = Rxn<DateTime>();
  final version = ''.obs;
  @override
  final delays = <String, int>{}.obs;

  CoreRuntime? _runtime;
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;
  Timer? _pollTimer;
  Worker? _settingsWorker, _profileWorker, _profileContentWorker;
  Set<String> _knownProfileIds = <String>{};
  bool _selectionPruneScheduled = false;
  String _observedProfile = '';
  bool _initialized = false;
  bool _polling = false;
  bool _foreground = true;
  int? _scheduledInterval;
  DateTime? _lastDetailPollAt;
  bool _maintenance = false;
  static const _tileChannel = MethodChannel('com.cloudrift.dclash/tile');
  int _epoch = 0;
  int _runtimeRefreshRevision = 0;
  CoreConfigSnapshot? _appliedSnapshot;
  String _desiredFingerprint = '';

  @override
  bool get running => status.value == CoreStatus.running;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    WidgetsBinding.instance.addObserver(this);
    if (preview) {
      version.value = 'Preview fixture · mihomo';
      groups.assignAll(const [
        ProxyGroup(
          name: 'Preview · Proxy',
          type: 'Selector',
          selected: 'Preview · Tokyo',
          nodes: [
            ProxyNode(name: 'Preview · Tokyo', type: 'Shadowsocks'),
            ProxyNode(name: 'Preview · Singapore', type: 'VLESS'),
          ],
        ),
      ]);
      return;
    }
    _knownProfileIds = profiles.profiles.map((profile) => profile.id).toSet();
    if (_knownProfileIds.isNotEmpty) {
      unawaited(
        _selectionStore.prune({..._knownProfileIds, ?profiles.active?.id}),
      );
    }
    _settingsWorker = debounce(settings.fields, (_) {
      if (running && _scheduledInterval != pollIntervalSeconds) {
        _schedulePoll(_epoch);
      }
      final currentFingerprint = CoreConfigSnapshot.fromFields(
        settings.rawFields,
        profileId: profiles.active?.id,
      ).fingerprint();
      if (_lifecycle.desired && _desiredFingerprint != currentFingerprint) {
        unawaited(reload().catchError(_recordError));
      }
    }, time: const Duration(milliseconds: 250));
    _observedProfile = _profileFingerprint();
    _profileContentWorker = ever(profiles.profiles, (_) {
      _scheduleSelectionPrune();
      final fingerprint = _profileFingerprint();
      if (fingerprint == _observedProfile) return;
      _observedProfile = fingerprint;
      if (_lifecycle.desired) unawaited(reload().catchError(_recordError));
    });
    _profileWorker = ever(profiles.activeId, (_) {
      if (_lifecycle.desired) unawaited(reload().catchError(_recordError));
    });
    if (_isAndroid) {
      _tileChannel.setMethodCallHandler((call) async {
        if (call.method == 'start') {
          unawaited(start().catchError(_recordError));
        }
      });
    }
  }

  Future<void> pruneProxySelections(Set<String> validProfileIds) =>
      _selectionStore.prune(validProfileIds);

  void _scheduleSelectionPrune() {
    if (_selectionPruneScheduled) return;
    _selectionPruneScheduled = true;
    scheduleMicrotask(() {
      _selectionPruneScheduled = false;
      if (!_initialized) return;
      final currentIds = profiles.profiles.map((profile) => profile.id).toSet();
      final removedIds = _knownProfileIds.difference(currentIds);
      _knownProfileIds = currentIds;
      if (removedIds.isNotEmpty) {
        unawaited(_selectionStore.removeProfiles(removedIds));
      }
    });
  }

  @override
  Future<void> start() async {
    _recovery.cancel(resetAttempt: true);
    if (_maintenance) {
      return Future.error(
        const CoreException(
          'maintenance',
          'Wait for configuration maintenance to finish before connecting',
        ),
      );
    }
    if (preview) {
      return Future.error(
        const CoreException(
          'preview',
          'Preview is read only; VPN operations are disabled',
        ),
      );
    }
    try {
      await _lifecycle.request(true);
    } catch (error) {
      await _handleStartFailure(error);
      rethrow;
    }
  }

  @override
  Future<void> stop() {
    _recovery.cancel(resetAttempt: true);
    return _lifecycle.request(false);
  }

  @override
  Future<void> toggle() =>
      _lifecycle.desired && status.value != CoreStatus.failed
      ? stop()
      : start();

  /// Resolves a local port conflict by switching the conflicting setting
  /// (`mixedPort` or `controllerPort`) to [newPort] and reconnecting.
  Future<void> switchPortAndReconnect(
    PortConflictInfo conflict,
    int newPort,
  ) async {
    if (newPort < 1 || newPort > 65535) {
      throw const FormatException('Port must be between 1 and 65535.');
    }
    if (_lifecycle.desired && !running) {
      await _lifecycle.request(false);
    }
    await settings.set(conflict.settingKey, newPort);
    _clearError();
    await start();
  }

  @override
  Future<void> reload() {
    if (_maintenance) {
      return Future.error(
        const CoreException(
          'maintenance',
          'Configuration maintenance is still in progress',
        ),
      );
    }
    return _lifecycle.desired ? _lifecycle.request(true) : Future.value();
  }

  @override
  Future<T> withStoppedCore<T>(Future<T> Function() action) async {
    if (_maintenance ||
        _lifecycle.desired ||
        _runtime != null ||
        const [
          CoreStatus.starting,
          CoreStatus.stopping,
          CoreStatus.running,
        ].contains(status.value)) {
      throw const CoreException(
        'core_busy',
        'Stop the core before configuration maintenance',
      );
    }
    _maintenance = true;
    try {
      return await action();
    } finally {
      _maintenance = false;
    }
  }

  Future<void> _applyIntent(bool desired, int revision) async {
    if (!desired) {
      status.value = CoreStatus.stopping;
      try {
        await _tearDown();
      } catch (e) {
        _recordError(e);
        if (revision == _lifecycle.revision) status.value = CoreStatus.failed;
        rethrow;
      }
      status.value = CoreStatus.stopped;
      return;
    }
    final profile = profiles.active;
    if (profile == null) {
      await _tearDown();
      status.value = CoreStatus.failed;
      final failure = const CoreException(
        'profile_required',
        'Select or import a profile before connecting.',
      );
      _recordError(failure);
      throw failure;
    }
    _clearError();
    final fields = Map<String, dynamic>.from(settings.fields);
    final desiredSnapshot = CoreConfigSnapshot.fromFields(
      fields,
      profileId: profile.id,
    );
    _desiredFingerprint = desiredSnapshot.fingerprint();
    if (running && _runtime != null && _appliedSnapshot != null) {
      final plan = CoreConfigReconciler.plan(
        _appliedSnapshot,
        desiredSnapshot,
        isAndroid: _isAndroid,
      );
      switch (plan.tier) {
        case CoreConfigChangeTier.none:
          await _applyProfile(fields, revision, desiredSnapshot);
          return;
        case CoreConfigChangeTier.liveRuntime:
          await _applyLiveRuntime(plan, fields, revision, desiredSnapshot);
          return;
        case CoreConfigChangeTier.hotReload:
          await _applyProfile(
            fields,
            revision,
            desiredSnapshot,
            updateSystemProxy: plan.updateSystemProxy,
          );
          return;
        case CoreConfigChangeTier.fullRestart:
          break;
      }
    }
    status.value = CoreStatus.starting;
    try {
      if (_runtime != null) await _tearDown();
      if (revision != _lifecycle.revision) return;
      await _checkPortsAvailable(fields);
      if (revision != _lifecycle.revision) return;
      final home = await _supportDirectory();
      await home.create(recursive: true);
      fields['providerDirectory'] = p.join(home.path, 'providers');
      fields['profileName'] = profile.name;
      final runtime = _runtime = _runtimeFactory();
      final epoch = ++_epoch;
      _eventSubscription = runtime.events.listen(
        (event) {
          if (epoch == _epoch) _handleEvent(event);
        },
        onError: (Object e) {
          if (epoch == _epoch) _recordError(e);
        },
      );
      await runtime.open(home.path, fields);
      if (revision != _lifecycle.revision) {
        await _tearDown();
        return;
      }
      TrafficAmount? baseline;
      try {
        final counters = _map(
          await runtime
              .invoke('getTotalTraffic', false)
              .timeout(const Duration(seconds: 1)),
        );
        if (counters['up'] is num && counters['down'] is num) {
          baseline = TrafficAmount(
            _integer(counters['up']),
            _integer(counters['down']),
          );
        }
      } on Object {
        // If the optional baseline is unavailable, the first poll seeds it.
      }
      if (epoch != _epoch || revision != _lifecycle.revision) return;
      trafficUpdate.value = CoreTrafficUpdate(
        session: epoch,
        baseline: true,
        totals: baseline,
      );
      final content = await ConfigBuilder.build(
        await profiles.readContent(profile),
        fields,
        script: profile.script,
        sharedScriptIds: profile.sharedScriptIds,
        profileRules: profile.standardRules,
        matchTarget: profile.matchTarget,
      );
      await writePrivateText(File(p.join(home.path, 'config.yaml')), content);
      final savedSelections = _selectionStore.forProfile(profile.id);
      fields['selectedMap'] = savedSelections;
      _messageResult(
        await runtime.invoke('setupConfig', {
          'selected-map': savedSelections,
          'test-url':
              fields['testUrl'] ?? 'https://www.gstatic.com/generate_204',
        }),
      );
      if (revision != _lifecycle.revision) {
        await _tearDown();
        return;
      }
      await runtime.start(fields);
      if (revision != _lifecycle.revision) {
        await _tearDown();
        return;
      }
      await runtime.invoke('startLog');
      try {
        version.value = '${await runtime.invoke('getVersion')}';
      } on CoreException {
        version.value = 'mihomo';
      }
      _appliedSnapshot = desiredSnapshot;
      startedAt.value = DateTime.now();
      _recovery.markHealthyStart();
      status.value = CoreStatus.running;
      if (_routeWatchers.isNotEmpty) {
        try {
          final route = await runtime.invoke('watchRoute', true);
          if (epoch == _epoch && running) _updateRouteState(_map(route));
        } on Object {
          // Diagnostic route watching must not fail core startup.
        }
      }
      await refreshRuntime();
      _schedulePoll(epoch);
    } catch (e) {
      final failure = await _enrichPortConflict(e, fields);
      _recordError(failure);
      try {
        await _tearDown();
      } catch (cleanup) {
        _recordError(StateError('$failure; cleanup: $cleanup'));
      }
      if (revision == _lifecycle.revision) status.value = CoreStatus.failed;
      if (identical(failure, e)) {
        rethrow;
      }
      throw failure;
    }
  }

  Future<void> _applyLiveRuntime(
    CoreConfigPlan plan,
    Map<String, dynamic> fields,
    int revision,
    CoreConfigSnapshot desiredSnapshot,
  ) async {
    final runtime = _runtime;
    if (runtime == null || revision != _lifecycle.revision) return;
    var current = _appliedSnapshot;
    try {
      if (plan.updateMode) {
        _messageResult(
          await runtime.invoke('updateConfig', {'mode': fields['mode']}),
        );
        if (current != null) {
          current = current.withField('mode', fields['mode']);
        }
      }
      if (revision != _lifecycle.revision || !identical(runtime, _runtime)) {
        return;
      }
      if (plan.updateSystemProxy) {
        await runtime.setSystemProxy(fields['systemProxy'] == true, fields);
      }
      if (revision != _lifecycle.revision || !identical(runtime, _runtime)) {
        return;
      }
      _appliedSnapshot = desiredSnapshot;
    } catch (e) {
      if (current != null) _appliedSnapshot = current;
      _recordError(e);
      rethrow;
    }
  }

  Future<void> _applyProfile(
    Map<String, dynamic> fields,
    int revision,
    CoreConfigSnapshot desiredSnapshot, {
    bool updateSystemProxy = false,
  }) async {
    final profile = profiles.active;
    final runtime = _runtime;
    if (profile == null || runtime == null || revision != _lifecycle.revision) {
      return;
    }
    try {
      final home = await _supportDirectory();
      fields['providerDirectory'] = p.join(home.path, 'providers');
      final content = await ConfigBuilder.build(
        await profiles.readContent(profile),
        fields,
        script: profile.script,
        sharedScriptIds: profile.sharedScriptIds,
        profileRules: profile.standardRules,
        matchTarget: profile.matchTarget,
      );
      if (revision != _lifecycle.revision || !identical(runtime, _runtime)) {
        return;
      }
      final file = File(p.join(home.path, 'config.yaml'));
      final previous = await file.exists() ? await file.readAsString() : null;
      await writePrivateText(file, content);
      try {
        _messageResult(
          await invoke('setupConfig', {
            // A UI snapshot may be stale and an automatic group's current
            // node is not a manual override. Restore only explicit choices.
            'selected-map': _selectionStore.forProfile(profile.id),
            'test-url':
                fields['testUrl'] ?? 'https://www.gstatic.com/generate_204',
          }),
        );
      } catch (e) {
        if (previous != null) {
          await writePrivateText(file, previous);
        } else if (await file.exists()) {
          await file.delete();
        }
        rethrow;
      }
      if (revision != _lifecycle.revision || !identical(runtime, _runtime)) {
        return;
      }
      if (updateSystemProxy) {
        await runtime.setSystemProxy(fields['systemProxy'] == true, fields);
      }
      if (revision != _lifecycle.revision || !identical(runtime, _runtime)) {
        return;
      }
      _appliedSnapshot = desiredSnapshot;
      await refreshRuntime();
    } catch (e) {
      _recordError(e);
      rethrow;
    }
  }

  Future<void> _tearDown() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    _lastDetailPollAt = null;
    _eventBatcher.flush();
    final closingEpoch = _epoch++;
    final runtime = _runtime;
    Object? failure;
    if (runtime != null) {
      if (startedAt.value != null) {
        try {
          final snapshot = _map(
            await runtime
                .invoke('getConnections')
                .timeout(const Duration(seconds: 1)),
          );
          _publishTrafficSnapshot(snapshot, closingEpoch);
        } on Object {
          // Statistics must never prevent a failed core from stopping.
        }
      }
      try {
        await runtime.stop();
      } catch (e) {
        failure = e;
      }
      try {
        await runtime.close();
        _runtime = null;
      } catch (e) {
        failure ??= e;
      }
    }
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    routeState.clear();
    startedAt.value = null;
    upload.value = download.value = memory.value = 0;
    connections.clear();
    _appliedSnapshot = null;
    if (failure != null) {
      _recordError(failure);
      throw failure;
    }
  }

  int get pollIntervalSeconds =>
      !_foreground && settings.fields['reduceBackgroundRefresh'] == true
      ? settings.fields['backgroundIntervalSeconds'] as int? ?? 5
      : settings.fields['pollIntervalSeconds'] as int? ?? 1;

  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    if (running) _schedulePoll(_epoch);
  }

  @override
  Future<void> restart() async {
    if (!running) {
      throw const CoreException('not_running', 'Connect before restarting');
    }
    await stop();
    await start();
  }

  /// A desktop process can exit before its IPC handshake completes (for
  /// example while the host is entering or leaving sleep). Treat that as a
  /// recoverable start failure after returning the lifecycle intent to the
  /// stopped state.
  Future<void> _handleStartFailure(Object error) async {
    if (preview ||
        _maintenance ||
        !_lifecycle.desired ||
        recovering.value ||
        CoreRecoveryController.isNonRecoverable(error)) {
      return;
    }
    try {
      await _lifecycle.request(false);
    } catch (cleanup) {
      _recordError(cleanup);
      return;
    }
    if (_lifecycle.desired) return;
    status.value = CoreStatus.failed;
    _recovery.schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    setForeground(foreground);
    if (foreground) unawaited(_reconcileAfterResume());
  }

  Future<void> _reconcileAfterResume() async {
    if (preview ||
        _maintenance ||
        !_lifecycle.desired ||
        running ||
        recovering.value ||
        recoveryExhausted.value ||
        portConflict.value != null) {
      return;
    }
    try {
      await _lifecycle.request(true);
    } catch (error) {
      await _handleStartFailure(error);
    }
  }

  void _schedulePoll(int epoch) {
    _scheduledInterval = pollIntervalSeconds;
    _pollTimer?.cancel();
    _pollTimer = Timer(Duration(seconds: pollIntervalSeconds), () async {
      if (!running || epoch != _epoch) return;
      try {
        await _poll(epoch);
      } catch (e) {
        if (epoch == _epoch) _recordError(e);
      }
      if (running && epoch == _epoch) _schedulePoll(epoch);
    });
  }

  @override
  Future<void> refreshRuntime() async {
    if (_runtime == null) return;
    final epoch = _epoch;
    final revision = ++_runtimeRefreshRevision;
    final results = await Future.wait([
      invoke('getProxies'),
      invoke('getExternalProviders'),
    ]);
    if (_runtime == null ||
        epoch != _epoch ||
        revision != _runtimeRefreshRevision) {
      return;
    }
    final proxyData = _map(results[0]);
    final map = _map(proxyData['proxies']);
    final names = proxyData['all'] as List? ?? map.keys.toList();
    groups.assignAll([
      for (final name in names)
        if (_map(map[name])['all'] is List)
          ProxyGroup(
            name: '$name',
            type: '${_map(map[name])['type'] ?? 'Selector'}',
            selected: '${_map(map[name])['now'] ?? ''}',
            nodes: [
              for (final node in _map(map[name])['all'] as List)
                ProxyNode(
                  name: '$node',
                  type: '${_map(map[node])['type'] ?? ''}',
                  delay: delays['$node'],
                  alive: delays['$node'] == null || delays['$node']! >= 0,
                ),
            ],
          ),
    ]);
    final data = results[1];
    providers.assignAll(
      data is List
          ? data.whereType<Map>().map((e) => Map<String, dynamic>.from(e))
          : const [],
    );
    await _poll(_epoch, forceDetails: true);
  }

  Future<void> _poll(int epoch, {bool forceDetails = false}) async {
    if (_polling || _runtime == null) return;
    _polling = true;
    try {
      final detailInterval = Duration(
        seconds: pollIntervalSeconds < 5 ? 5 : pollIntervalSeconds,
      );
      final now = DateTime.now();
      final includeDetails =
          forceDetails ||
          _lastDetailPollAt == null ||
          now.difference(_lastDetailPollAt!) >= detailInterval;
      final results = await Future.wait([
        invoke('getTraffic', false),
        invoke('getTotalTraffic', false),
        if (includeDetails) invoke('getConnections'),
        if (includeDetails) invoke('getMemoryStats'),
      ]);
      if (epoch != _epoch) return;
      final traffic = _map(results[0]);
      final total = _map(results[1]);
      upload.value = _integer(traffic['up']);
      download.value = _integer(traffic['down']);
      totalUpload.value = _integer(total['up']);
      totalDownload.value = _integer(total['down']);
      var snapshot = <String, dynamic>{};
      List<ClashConnection>? parsedConnections;
      if (includeDetails) {
        snapshot = _map(results[2]);
        final stats = _map(results[3]);
        final rss = _integer(stats['rss']);
        memory.value = rss > 0
            ? rss
            : _integer(stats['heapInuse']) +
                  _integer(stats['stackInuse']) +
                  _integer(stats['runtimeOther']);
        parsedConnections = (snapshot['connections'] as List? ?? [])
            .whereType<Map>()
            .take(10000)
            .map(_connectionFromMap)
            .toList();
        _lastDetailPollAt = DateTime.now();
        connections.assignAll(parsedConnections.take(5000));
      }
      _publishTrafficSnapshot(
        snapshot,
        epoch,
        total: total,
        parsedConnections: parsedConnections,
      );
    } finally {
      _polling = false;
    }
  }

  static ClashConnection _connectionFromMap(Map raw) {
    final c = _map(raw), metadata = _map(c['metadata']);
    String firstValue(String first, String fallback) {
      final text = '${metadata[first] ?? ''}';
      return text.isNotEmpty ? text : '${metadata[fallback] ?? ''}';
    }

    return ClashConnection(
      id: '${c['id'] ?? ''}',
      host: firstValue('host', 'destinationIP'),
      network: '${metadata['network'] ?? ''}',
      source: '${metadata['sourceIP'] ?? ''}:${metadata['sourcePort'] ?? ''}',
      destination:
          '${metadata['destinationIP'] ?? ''}:${metadata['destinationPort'] ?? ''}',
      rule: '${c['rule'] ?? ''}',
      chains: (c['chains'] as List? ?? []).whereType<String>().toList(),
      upload: _integer(c['upload']),
      download: _integer(c['download']),
      startedAt: DateTime.tryParse('${c['start']}') ?? DateTime.now(),
      process: firstValue('process', 'processPath'),
    );
  }

  void _publishTrafficSnapshot(
    Map<String, dynamic> snapshot,
    int session, {
    Map<String, dynamic>? total,
    List<ClashConnection>? parsedConnections,
  }) {
    final up = snapshot['uploadTotal'] ?? total?['up'];
    final down = snapshot['downloadTotal'] ?? total?['down'];
    final connections =
        parsedConnections ??
        (snapshot.containsKey('connections')
            ? (snapshot['connections'] as List? ?? [])
                  .whereType<Map>()
                  .take(10000)
                  .map(_connectionFromMap)
                  .toList()
            : trafficUpdate.value?.connections ?? const []);
    trafficUpdate.value = CoreTrafficUpdate(
      session: session,
      totals: up is num && down is num
          ? TrafficAmount(_integer(up), _integer(down))
          : null,
      connections: connections,
    );
  }

  void _handleEvent(Map<String, dynamic> event) {
    final type = event['type'];
    final rawData = event['data'];
    final data = rawData is Map<String, dynamic> ? rawData : _map(rawData);
    switch (type) {
      case 'log':
        _eventBatcher.enqueueLog(
          CoreLog(
            level: '${data['LogLevel'] ?? data['level'] ?? 'info'}',
            message:
                '${data['Payload'] ?? data['payload'] ?? data['message'] ?? event['data']}',
            time: DateTime.now(),
          ),
        );
      case 'request':
        _eventBatcher.enqueueRequest(data);
        trafficUpdate.value = CoreTrafficUpdate(
          session: _epoch,
          connections: [_connectionFromMap(data)],
        );
      case 'dns':
        _eventBatcher.enqueueDns(data);
      case 'delay':
        final name = data['name'];
        if (name is String) {
          _eventBatcher.enqueueDelay(name, _integer(data['value']));
        }
      case 'loaded':
        if (running) unawaited(refreshRuntime().catchError(_recordError));
      case 'routeChanged':
        _updateRouteState(data);
      case 'requestTraffic':
        final updates = event['data'];
        if (updates is List) {
          final rawUpdates = updates.whereType<Map>().toList(growable: false);
          trafficUpdate.value = CoreTrafficUpdate(
            session: _epoch,
            counters: [
              for (final raw in rawUpdates)
                ConnectionTrafficCounter(
                  '${raw['id'] ?? ''}',
                  _integer(raw['upload']),
                  _integer(raw['download']),
                ),
            ],
          );
          _eventBatcher.enqueueRequestTraffic(rawUpdates);
        }
      case 'geoUpdate':
        if (data['error'] is String && (data['error'] as String).isNotEmpty) {
          _recordError(data['error']);
        }
      case 'crash':
        final crashCode =
            event['code'] is String && (event['code'] as String).isNotEmpty
            ? event['code'] as String
            : 'process_exit';
        final failure = CoreException(
          crashCode,
          '${event['data'] ?? 'Core stopped unexpectedly'}',
        );
        _recordError(failure);
        status.value = CoreStatus.failed;
        final shouldRecover =
            _lifecycle.desired &&
            !CoreRecoveryController.isNonRecoverable(failure);
        final cleanup = _lifecycle.request(false);
        final crashRevision = _lifecycle.revision;
        unawaited(
          cleanup
              .then<void>((_) {
                if (crashRevision == _lifecycle.revision) {
                  status.value = CoreStatus.failed;
                  if (shouldRecover) _recovery.schedule();
                }
              })
              .catchError((error) {
                _recordError(error);
              }),
        );
    }
  }

  @override
  Future<void> setMode(String mode) async {
    if (!['rule', 'global', 'direct'].contains(mode)) {
      throw const CoreException('mode', 'Invalid proxy mode');
    }
    final previous = settings.fields['mode'] ?? 'rule';
    final runtime = _runtime;
    final applied = _appliedSnapshot;
    final nativeApplied = running && runtime != null;
    if (nativeApplied) {
      _messageResult(await runtime.invoke('updateConfig', {'mode': mode}));
    }
    try {
      await settings.set('mode', mode);
    } catch (e) {
      if (nativeApplied && identical(runtime, _runtime)) {
        try {
          _messageResult(
            await runtime.invoke('updateConfig', {'mode': previous}),
          );
        } catch (rollback) {
          _recordError('Mode save failed: $e; core rollback failed: $rollback');
        }
      }
      rethrow;
    }
    if (nativeApplied &&
        running &&
        identical(runtime, _runtime) &&
        applied != null &&
        identical(_appliedSnapshot, applied)) {
      final updated = applied.withField('mode', mode);
      _appliedSnapshot = updated;
      _desiredFingerprint = updated.fingerprint();
    } else if (_lifecycle.desired) {
      await reload();
    }
  }

  @override
  Future<void> selectProxy(String group, String name) async {
    final profileId = _appliedSnapshot?.profileId ?? profiles.active?.id;
    final epoch = _epoch;
    _runtimeRefreshRevision++;
    final response = _map(
      await invoke('changeProxy', {'group-name': group, 'proxy-name': name}),
    );
    _messageResult(response['message']);
    await _selectionStore.remember(profileId, group, name);
    if (epoch == _epoch) await refreshRuntime();
  }

  @override
  Future<int?> testDelay(String name) async {
    final result = await invoke('asyncTestDelay', {
      'proxy-name': name,
      'test-url':
          settings.fields['testUrl'] ?? 'https://www.gstatic.com/generate_204',
      'timeout': settings.fields['testTimeout'] ?? 5000,
    });
    if (result == null) return null;
    final value = _integer(_map(result)['value']);
    delays[name] = value;
    return value;
  }

  @override
  Future<void> testAll() async {
    final names = groups
        .expand((group) => group.nodes)
        .map((node) => node.name)
        .toSet()
        .toList();
    for (var offset = 0; offset < names.length; offset += 8) {
      await Future.wait(names.skip(offset).take(8).map(testDelay));
    }
    await refreshRuntime();
  }

  @override
  Future<void> closeAll() async {
    await invoke('closeConnections');
    await _poll(_epoch, forceDetails: true);
  }

  @override
  Future<void> closeConnection(String id) async {
    await invoke('closeConnection', id);
    await _poll(_epoch, forceDetails: true);
  }

  Future<void> updateProvider(String name) async {
    _messageResult(await invoke('updateExternalProvider', name));
    await refreshRuntime();
  }

  Future<void> updateGeo(String name) async {
    _messageResult(await invoke('updateGeoData', name));
  }

  /// Watches only while a diagnostic page needs route validity information.
  /// Owners share the native watch so closing one page cannot stop another.
  Future<void> setRouteWatching(Object owner, {required bool enabled}) async {
    if (enabled) {
      _routeWatchers.add(owner);
    } else {
      _routeWatchers.remove(owner);
    }
    if (!running || preview) return;
    final epoch = _epoch;
    final response = await invoke('watchRoute', _routeWatchers.isNotEmpty);
    if (epoch == _epoch && running) _updateRouteState(_map(response));
  }

  void _updateRouteState(Map<String, dynamic> data) {
    final epoch = data['core-epoch'], picks = data['picks-version'];
    if (epoch is! int || picks is! int) return;
    final previousEpoch = routeState['core-epoch'] as int?;
    final previousPicks = routeState['picks-version'] as int?;
    if (previousEpoch != null &&
        (epoch < previousEpoch ||
            (epoch == previousEpoch && picks < (previousPicks ?? 0)))) {
      return;
    }
    if (epoch == previousEpoch && picks == previousPicks) return;
    routeState.assignAll(data);
  }

  Future<dynamic> invoke(String method, [dynamic arguments]) async {
    if (preview) {
      throw const CoreException(
        'preview',
        'Preview is read only; core operations are disabled',
      );
    }
    if (method == 'installHelper' || method == 'uninstallHelper') {
      await HelperClient.manage(
        DesktopCoreRuntime.artifactDirectory,
        uninstall: method == 'uninstallHelper',
      );
      return null;
    }
    final runtime = _runtime;
    if (runtime == null) {
      throw const CoreException(
        'not_running',
        'Connect the core before using this operation',
      );
    }
    return runtime.invoke(method, arguments);
  }

  Future<bool> isLaunchAtLoginEnabled() async {
    if (preview) return false;
    return DesktopStartup.isEnabled();
  }

  Future<void> setLaunchAtLogin(bool enabled) async {
    if (preview) {
      throw const CoreException('preview', 'Preview cannot change login items');
    }
    await DesktopStartup.setEnabled(enabled);
  }

  Future<void> disposeRuntime() async {
    _recovery.dispose();
    if (_initialized) {
      _initialized = false;
      WidgetsBinding.instance.removeObserver(this);
      if (_isAndroid) _tileChannel.setMethodCallHandler(null);
    }
    _settingsWorker?.dispose();
    _settingsWorker = null;
    _profileWorker?.dispose();
    _profileWorker = null;
    _profileContentWorker?.dispose();
    _profileContentWorker = null;
    await _lifecycle.close();
    _eventBatcher.dispose();
  }

  @override
  void onClose() {
    unawaited(disposeRuntime().catchError(_recordError));
    super.onClose();
  }

  Future<void> _checkPortsAvailable(Map<String, dynamic> fields) async {
    final mixedPort = _integer(fields['mixedPort'] ?? 7890);
    final allowLan = fields['allowLan'] == true;
    final controllerEnabled = fields['controllerEnabled'] == true;
    final controllerPort = _integer(fields['controllerPort'] ?? 19090);

    if (mixedPort > 0 &&
        !await _portInspector.isPortAvailable(
          mixedPort,
          allowLan: allowLan,
          checkUdp: true,
        )) {
      throw await _buildPortConflict(
        port: mixedPort,
        settingKey: 'mixedPort',
        allowLan: allowLan,
        checkUdp: true,
        exclude: controllerEnabled && controllerPort > 0
            ? {controllerPort}
            : const <int>{},
      );
    }

    if (controllerEnabled &&
        controllerPort > 0 &&
        !await _portInspector.isPortAvailable(
          controllerPort,
          allowLan: false,
          checkUdp: false,
        )) {
      throw await _buildPortConflict(
        port: controllerPort,
        settingKey: 'controllerPort',
        allowLan: false,
        checkUdp: false,
        exclude: mixedPort > 0 ? {mixedPort} : const <int>{},
      );
    }
  }

  Future<Object> _enrichPortConflict(
    Object failure,
    Map<String, dynamic> fields,
  ) async {
    if (failure is PortConflictException) return failure;
    if (classifyCoreError(failure) != CoreErrorCategory.portConflict) {
      return failure;
    }
    final mixedPort = _integer(fields['mixedPort'] ?? 7890);
    final controllerEnabled = fields['controllerEnabled'] == true;
    final controllerPort = _integer(fields['controllerPort'] ?? 19090);
    final allowLan = fields['allowLan'] == true;
    final text = failure.toString().toLowerCase();
    final isController =
        controllerEnabled &&
        (text.contains('controller') || text.contains('$controllerPort'));
    final port = isController ? controllerPort : mixedPort;
    final settingKey = isController ? 'controllerPort' : 'mixedPort';
    return _buildPortConflict(
      port: port,
      settingKey: settingKey,
      allowLan: !isController && allowLan,
      checkUdp: !isController,
      exclude: isController
          ? {if (mixedPort > 0) mixedPort}
          : {if (controllerEnabled && controllerPort > 0) controllerPort},
      detail: coreErrorMessage(failure),
    );
  }

  Future<PortConflictException> _buildPortConflict({
    required int port,
    required String settingKey,
    required bool allowLan,
    required bool checkUdp,
    Set<int> exclude = const <int>{},
    String? detail,
  }) async {
    final occupant = await _portInspector.findOccupant(port);
    final suggested = await _portInspector.findAvailablePort(
      port,
      allowLan: allowLan,
      checkUdp: checkUdp,
      exclude: exclude,
    );
    return PortConflictException(
      PortConflictInfo(
        port: port,
        settingKey: settingKey,
        processName: occupant?.name,
        processId: occupant?.pid,
        suggestedPort: suggested,
        detail: detail,
      ),
    );
  }

  void _recordError(Object e) {
    errorCategory.value = classifyCoreError(e);
    error.value = coreErrorMessage(e);
    portConflict.value = e is PortConflictException ? e.conflict : null;
  }

  void recordError(Object e) => _recordError(e);

  String? get errorCategoryLabel => errorCategory.value?.labelKey;

  void _clearError() {
    error.value = null;
    errorCategory.value = null;
    portConflict.value = null;
  }

  String _profileFingerprint() {
    final active = profiles.active;
    return active == null
        ? ''
        : jsonEncode([
            active.id,
            active.path,
            active.updatedAt?.toIso8601String(),
            active.script,
            active.sharedScriptIds,
            active.standardRules,
            active.matchTarget,
          ]);
  }

  static void _messageResult(dynamic result) {
    if (result is String && result.isNotEmpty) {
      throw CoreException('core_error', result);
    }
  }

  static Map<String, dynamic> _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  static int _integer(dynamic value) =>
      value is num ? value.toInt() : int.tryParse('$value') ?? 0;
}
