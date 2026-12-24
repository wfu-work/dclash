import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domains/clash_connection.dart';
import '../domains/clash_profile.dart';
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
import 'core/core_config_applier.dart';
import 'core/core_config_reconciler.dart';
import 'core/core_diagnostics.dart';
import 'core/core_event_batcher.dart';
import 'core/core_event_dispatcher.dart';
import 'core/core_metrics_parser.dart';
import 'core/core_port_checker.dart';
import 'core/core_proxy_catalog.dart';
import 'core/core_proxy_selection_store.dart';
import 'core/core_recovery_controller.dart';
import 'core/core_route_watcher.dart';
import 'core/core_runtime_poller.dart';
import 'core/runtime_settings.dart';
import 'core_ports.dart';
import 'profile_service.dart';
import 'settings_service.dart';

class CoreService extends GetxService
    with WidgetsBindingObserver
    implements
        CoreDashboardPort,
        CoreDesktopPort,
        CoreTelemetryPort,
        CoreSettingsPort,
        CoreToolsPort,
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
  }

  @override
  final ProfileService profiles;
  @override
  final SettingsService settings;
  @override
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
  late final _routes = CoreRouteWatcher(
    invoke: invoke,
    available: () => running && !preview,
  );
  late final _events = CoreEventDispatcher(
    batcher: _eventBatcher,
    trafficUpdate: trafficUpdate,
    onRoute: _routes.accept,
    onError: _recordError,
    onLoaded: () {
      if (running) unawaited(refreshRuntime().catchError(_recordError));
    },
    onStop: () => unawaited(stop().catchError(_recordError)),
    onCrash: (error) => unawaited(
      _recovery.handleFailure(_lifecycle, error, duringStart: false),
    ),
  );
  late final _selectionStore = CoreProxySelectionStore(
    settings,
    onError: _recordError,
  );
  late final _catalog = CoreProxyCatalog(
    invoke: invoke,
    settings: settings,
    selections: _selectionStore,
    refresh: refreshRuntime,
  );
  @override
  late final diagnostics = CoreDiagnostics(invoke);
  @override
  late final runtimeSettings = RuntimeSettings(settings, () {
    _settingsTimer?.cancel();
    return _lifecycle.desired && !_maintenance
        ? _lifecycle.request(true)
        : Future.value();
  });
  late final _configApplier = CoreConfigApplier(profiles, _selectionStore);
  late final _ports = CorePortChecker(_portInspector);
  late final _poller = CoreRuntimePoller(
    invoke: invoke,
    isCurrent: (epoch) => running && _runtime != null && epoch == _epoch,
    interval: () => pollIntervalSeconds,
    onError: _recordError,
  );

  @override
  final status = CoreStatus.stopped.obs;
  @override
  final error = RxnString();
  final errorCategory = Rxn<CoreErrorCategory>();
  @override
  final portConflict = Rxn<PortConflictInfo>();
  @override
  RxBool get recovering => _recovery.recovering;
  @override
  RxBool get recoveryExhausted => _recovery.recoveryExhausted;
  @override
  RxInt get recoveryAttempt => _recovery.recoveryAttempt;

  @override
  RxList<ProxyGroup> get groups => _catalog.groups;
  @override
  RxList<ClashConnection> get connections => _poller.connections;
  @override
  Rxn<CoreTrafficUpdate> get trafficUpdate => _poller.trafficUpdate;
  @override
  final logs = <CoreLog>[].obs;
  @override
  final requests = <Map<String, dynamic>>[].obs;
  @override
  final dnsQueries = <Map<String, dynamic>>[].obs;
  @override
  RxList<Map<String, dynamic>> get providers => _catalog.providers;
  @override
  RxMap<String, dynamic> get routeState => _routes.state;
  @override
  RxInt get upload => _poller.upload;
  @override
  RxInt get download => _poller.download;
  @override
  RxInt get totalUpload => _poller.totalUpload;
  @override
  RxInt get totalDownload => _poller.totalDownload;
  @override
  RxInt get memory => _poller.memory;
  @override
  final startedAt = Rxn<DateTime>();
  @override
  final version = ''.obs;
  @override
  RxMap<String, int> get delays => _catalog.delays;

  CoreRuntime? _runtime;
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;
  Worker? _settingsWorker, _profileWorker, _intervalWorker;
  Timer? _settingsTimer;
  Set<String> _knownProfileIds = <String>{};
  ClashProfile? _observedProfile;
  int _profileRevision = 0;
  ({int revision, int commit, Future<void> result})? _profileApply;
  int? _manualReloadRevision;
  bool _initialized = false;
  bool _foreground = true;
  bool _maintenance = false;
  static const _tileChannel = MethodChannel('com.cloudrift.dclash/tile');
  int _epoch = 0;
  CoreConfigSnapshot? _appliedSnapshot;
  CoreConfigSnapshot? _desiredSnapshot;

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
    _intervalWorker = ever(settings.observabilityState, (_) {
      if (running && _poller.scheduledInterval != pollIntervalSeconds) {
        _poller.schedule(_epoch);
      }
    });
    _settingsWorker = everAll([settings.networkState, settings.scriptsState], (
      _,
    ) {
      _settingsTimer?.cancel();
      _settingsTimer = Timer(const Duration(milliseconds: 250), () {
        if (_lifecycle.desired &&
            !_maintenance &&
            _desiredSnapshot?.sameSettings(settings.rawFields) != true) {
          unawaited(_lifecycle.request(true).catchError(_recordError));
        }
      });
    });
    _observedProfile = profiles.active;
    _profileWorker = profiles.watchCommitted((snapshot) {
      final removed = _knownProfileIds.difference(snapshot.ids);
      _knownProfileIds = snapshot.ids;
      if (removed.isNotEmpty) {
        unawaited(_selectionStore.removeProfiles(removed));
      }
      if (snapshot.active != _observedProfile) {
        unawaited(_reconcileProfile(snapshot.active).catchError(_recordError));
      }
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

  /// The profile observer and the initiating controller share one result.
  @override
  Future<void> reconcileProfile() => _reconcileProfile(profiles.active);

  Future<void> _reconcileProfile(ClashProfile? current) {
    final previous = _observedProfile;
    _observedProfile = current;
    if (previous == current) {
      final apply = _profileApply;
      if (apply != null &&
          apply.commit == profiles.commitVersion &&
          apply.revision == _lifecycle.revision) {
        return apply.result;
      }
      // A later explicit activation may retry rejected content. Unrelated
      // commits never enter this branch through the profile observer.
      if (!running || _appliedSnapshot?.profileRevision == _profileRevision) {
        return Future.value();
      }
      return _requestProfileApply();
    }
    _profileApply = null;
    if (previous != null &&
        current != null &&
        previous.id == current.id &&
        previous.path == current.path &&
        previous.updatedAt == current.updatedAt &&
        previous.script == current.script &&
        listEquals(previous.sharedScriptIds, current.sharedScriptIds) &&
        listEquals(previous.standardRules, current.standardRules) &&
        previous.matchTarget == current.matchTarget) {
      return Future.value();
    }
    _profileRevision++;
    return _requestProfileApply();
  }

  Future<void> _requestProfileApply() {
    if (!_lifecycle.desired || _maintenance) return Future.value();
    final result = _lifecycle.request(true);
    _profileApply = (
      revision: _lifecycle.revision,
      commit: profiles.commitVersion,
      result: result,
    );
    return result;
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
  @override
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
    if (!_lifecycle.desired) return Future.value();
    _manualReloadRevision = _lifecycle.revision + 1;
    return _lifecycle.request(true);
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
    if (_profileApply?.revision != revision) _profileApply = null;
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
    final fields = Map<String, dynamic>.from(settings.rawFields);
    final desiredSnapshot = CoreConfigSnapshot.fromFields(
      fields,
      profileId: profile.id,
      profileRevision: _profileRevision,
    );
    _desiredSnapshot = desiredSnapshot;
    if (running && _runtime != null && _appliedSnapshot != null) {
      final plan = CoreConfigReconciler.plan(
        _appliedSnapshot,
        desiredSnapshot,
        isAndroid: _isAndroid,
        forceProfileApply:
            revision == _manualReloadRevision &&
            _appliedSnapshot!.sameSettings(desiredSnapshot.fields),
      );
      switch (plan.tier) {
        case CoreConfigChangeTier.none:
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
      await _ports.check(fields);
      if (revision != _lifecycle.revision) return;
      final home = await _supportDirectory();
      await home.create(recursive: true);
      fields['providerDirectory'] = p.join(home.path, 'providers');
      fields['profileName'] = profile.name;
      final runtime = _runtime = _runtimeFactory();
      final epoch = ++_epoch;
      _eventSubscription = runtime.events.listen(
        (event) {
          if (epoch == _epoch) _events.dispatch(event, epoch);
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
        final counters = coreMap(
          await runtime
              .invoke('getTotalTraffic', false)
              .timeout(const Duration(seconds: 1)),
        );
        if (counters['up'] is num && counters['down'] is num) {
          baseline = TrafficAmount(
            coreInteger(counters['up']),
            coreInteger(counters['down']),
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
      await _configApplier.apply(
        home: home,
        profile: profile,
        fields: fields,
        runtime: runtime,
        isCurrent: () =>
            revision == _lifecycle.revision && identical(runtime, _runtime),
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
      await _routes.restore();
      await refreshRuntime();
      _poller.schedule(epoch);
    } catch (e) {
      final failure = await _ports.enrich(e, fields);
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
    try {
      if (plan.updateMode) {
        _messageResult(
          await runtime.invoke('updateConfig', {'mode': fields['mode']}),
        );
        // A newer request can arrive while the RPC is in flight. Record
        // accepted side effects before checking for a superseding intent.
        if (!identical(runtime, _runtime)) return;
        _appliedSnapshot = _appliedSnapshot?.withField('mode', fields['mode']);
      }
      if (revision != _lifecycle.revision || !identical(runtime, _runtime)) {
        return;
      }
      if (plan.updateSystemProxy) {
        await runtime.setSystemProxy(fields['systemProxy'] == true, fields);
      }
      if (identical(runtime, _runtime)) _appliedSnapshot = desiredSnapshot;
    } catch (e) {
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
      final accepted = await _configApplier.apply(
        home: home,
        profile: profile,
        fields: fields,
        runtime: runtime,
        isCurrent: () =>
            revision == _lifecycle.revision && identical(runtime, _runtime),
      );
      if (!accepted || !identical(runtime, _runtime)) return;
      if (_appliedSnapshot?.profileId != desiredSnapshot.profileId ||
          _appliedSnapshot?.profileRevision !=
              desiredSnapshot.profileRevision) {
        _eventBatcher.flush();
        _catalog.reset();
      }
      if (updateSystemProxy) {
        // setupConfig has succeeded, but the desktop proxy still has its
        // previous state until the separate platform call succeeds.
        final previous = _appliedSnapshot!.fields;
        _appliedSnapshot = desiredSnapshot
            .withField('systemProxy', previous['systemProxy'])
            .withField('bypassDomains', previous['bypassDomains']);
        if (revision != _lifecycle.revision) return;
        await runtime.setSystemProxy(fields['systemProxy'] == true, fields);
        if (!identical(runtime, _runtime)) return;
      }
      _appliedSnapshot = desiredSnapshot;
      if (revision != _lifecycle.revision) return;
      await refreshRuntime();
    } catch (e) {
      _recordError(e);
      rethrow;
    }
  }

  Future<void> _tearDown() async {
    _poller.cancel();
    _eventBatcher.flush();
    final closingEpoch = _epoch++;
    _catalog.reset();
    final runtime = _runtime;
    Object? failure;
    if (runtime != null) {
      if (startedAt.value != null) {
        try {
          final snapshot = coreMap(
            await runtime
                .invoke('getConnections')
                .timeout(const Duration(seconds: 1)),
          );
          _poller.publishTrafficSnapshot(snapshot, closingEpoch);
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
    _routes.reset();
    startedAt.value = null;
    upload.value = download.value = memory.value = 0;
    connections.clear();
    trafficUpdate.value = null;
    _appliedSnapshot = null;
    if (failure != null) {
      _recordError(failure);
      throw failure;
    }
  }

  int get pollIntervalSeconds =>
      !_foreground && settings.observability.reduceBackgroundRefresh
      ? settings.observability.backgroundIntervalSeconds
      : settings.observability.pollIntervalSeconds;

  @override
  void setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    if (running) _poller.schedule(_epoch);
  }

  @override
  Future<void> restart() async {
    if (!running) {
      throw const CoreException('not_running', 'Connect before restarting');
    }
    await stop();
    await start();
  }

  Future<void> _handleStartFailure(Object error) async {
    if (preview || _maintenance) return;
    await _recovery.handleFailure(_lifecycle, error, duringStart: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    setForeground(foreground);
    if (foreground) unawaited(_reconcileAfterResume());
  }

  Future<void> _reconcileAfterResume() async {
    // Android resumes when its permission dialog closes, including on denial.
    // Replacing an in-flight start here would discard its result and reopen it.
    if (preview ||
        status.value == CoreStatus.starting ||
        status.value == CoreStatus.stopping ||
        CoreRecoveryController.requiresUserAction(errorCategory.value) ||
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

  @override
  Future<void> refreshRuntime() async {
    if (_runtime == null) return;
    final epoch = _epoch;
    if (await _catalog.load() && epoch == _epoch) {
      await _poller.poll(epoch, forceDetails: true);
    }
  }

  @override
  Future<void> setMode(String mode) async {
    if (!['rule', 'global', 'direct'].contains(mode)) {
      throw const CoreException('mode', 'Invalid proxy mode');
    }
    await runtimeSettings.set('mode', mode);
  }

  @override
  Future<void> selectProxy(String group, String name) => _catalog.select(
    _appliedSnapshot?.profileId ?? profiles.active?.id,
    group,
    name,
  );

  @override
  Future<int?> testDelay(String name) => _catalog.testDelay(name);

  @override
  Future<void> testAll() => _catalog.testAll();

  @override
  Future<void> closeAll() async {
    await invoke('closeConnections');
    await _poller.poll(_epoch, forceDetails: true);
  }

  @override
  Future<void> closeConnection(String id) async {
    await invoke('closeConnection', id);
    await _poller.poll(_epoch, forceDetails: true);
  }

  @override
  Future<void> updateProvider(String name) => _catalog.updateProvider(name);

  @override
  Future<void> updateGeo(String name) => _catalog.updateGeo(name);

  @override
  Future<void> setRouteWatching(Object owner, {required bool enabled}) =>
      _routes.set(owner, enabled: enabled);

  @override
  Future<void> manageHelper({required bool uninstall}) async {
    await invoke(uninstall ? 'uninstallHelper' : 'installHelper');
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

  @override
  Future<void> setLaunchAtLogin(bool enabled) async {
    if (preview) {
      throw const CoreException('preview', 'Preview cannot change login items');
    }
    await DesktopStartup.setEnabled(enabled);
  }

  @override
  Future<void> disposeRuntime() async {
    _recovery.dispose();
    if (_initialized) {
      _initialized = false;
      WidgetsBinding.instance.removeObserver(this);
      if (_isAndroid) _tileChannel.setMethodCallHandler(null);
    }
    _settingsTimer?.cancel();
    _intervalWorker?.dispose();
    _settingsWorker?.dispose();
    _settingsWorker = null;
    _profileWorker?.dispose();
    _profileWorker = null;

    await _lifecycle.close();
    _eventBatcher.dispose();
    _routes.dispose();
  }

  @override
  void onClose() {
    unawaited(disposeRuntime().catchError(_recordError));
    super.onClose();
  }

  void _recordError(Object e) {
    errorCategory.value = classifyCoreError(e);
    error.value = coreErrorMessage(e);
    portConflict.value = e is PortConflictException ? e.conflict : null;
  }

  @override
  void recordError(Object e) => _recordError(e);

  @override
  String? get errorCategoryLabel => errorCategory.value?.labelKey;

  void _clearError() {
    error.value = null;
    errorCategory.value = null;
    portConflict.value = null;
  }

  static void _messageResult(dynamic result) {
    if (result is String && result.isNotEmpty) {
      throw CoreException('core_error', result);
    }
  }
}
