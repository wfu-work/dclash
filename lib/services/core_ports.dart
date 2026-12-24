import 'package:get/get.dart';

import '../domains/clash_connection.dart';
import '../domains/core_status.dart';
import '../domains/proxy_group.dart';
import '../domains/traffic_statistics.dart';
import '../platform/port_conflict.dart';
import 'core/core_diagnostics.dart';
import 'core/runtime_settings.dart';
import 'profile_service.dart';
import 'settings_service.dart';

/// The runtime activity surface used by connections, requests, DNS and logs.
///
/// Keeping this port separate from the core implementation lets these feature modules
/// evolve without depending on the core's lifecycle, profile and platform
/// implementation details.
abstract interface class CoreActivityPort {
  bool get running;
  RxList<ClashConnection> get connections;
  RxList<CoreLog> get logs;
  RxList<Map<String, dynamic>> get requests;
  RxList<Map<String, dynamic>> get dnsQueries;
  Future<void> closeConnection(String id);
  Future<void> closeAll();
}

/// Lifecycle and recovery controls exposed to feature modules.
abstract interface class CoreLifecyclePort {
  bool get running;
  Rx<CoreStatus> get status;
  Future<void> start();
  Future<void> stop();
  Future<void> toggle();
  Future<void> reload();
  Future<void> restart();
  Future<T> withStoppedCore<T>(Future<T> Function() action);
}

/// Profile-facing core surface. Profile actions only need lifecycle controls,
/// the current profile repository and settings used to render effective YAML.
abstract interface class CoreProfilePort implements CoreLifecyclePort {
  Future<void> reconcileProfile();
  ProfileService get profiles;
  SettingsService get settings;
}

/// Proxy-facing core surface. Runtime groups and proxy operations are kept
/// separate from the core's process, diagnostics and platform internals.
abstract interface class CoreProxyPort implements CoreLifecyclePort {
  ProfileService get profiles;
  SettingsService get settings;
  RxList<ProxyGroup> get groups;
  RxMap<String, int> get delays;
  Future<void> refreshRuntime();
  Future<void> setMode(String mode);
  Future<void> selectProxy(String group, String name);
  Future<int?> testDelay(String name);
  Future<void> testAll();
}

/// Read-only context and explicit, route-aware diagnostics. No generic invoke
/// method or lifecycle controls are exposed to diagnostic tools.
abstract interface class CoreDiagnosticsPort {
  bool get running;
  bool get preview;
  Rx<CoreStatus> get status;
  RxnString get error;
  RxList<ProxyGroup> get groups;
  RxList<Map<String, dynamic>> get providers;
  RxMap<String, dynamic> get routeState;
  ProfileService get profiles;
  SettingsService get settings;
  CoreDiagnostics get diagnostics;
  Future<void> setRouteWatching(Object owner, {required bool enabled});
}

/// Status and recovery indicators shared by the shell and settings screens.
abstract interface class CoreHealthPort {
  bool get running;
  Rx<CoreStatus> get status;
  RxnString get error;
  String? get errorCategoryLabel;
  RxString get version;
  RxBool get recovering;
  RxBool get recoveryExhausted;
  RxInt get recoveryAttempt;
}

abstract interface class CoreDashboardPort implements CoreHealthPort {
  bool get preview;
  RuntimeSettings get runtimeSettings;
  CoreDiagnostics get diagnostics;
  RxList<ProxyGroup> get groups;
  RxList<ClashConnection> get connections;
  RxInt get upload;
  RxInt get download;
  RxInt get totalUpload;
  RxInt get totalDownload;
  RxInt get memory;
  Rxn<DateTime> get startedAt;
  Rxn<PortConflictInfo> get portConflict;
  Future<void> start();
  Future<void> toggle();
  Future<void> switchPortAndReconnect(PortConflictInfo conflict, int newPort);
  Future<void> setMode(String mode);
}

abstract interface class CoreProviderPort {
  RxList<Map<String, dynamic>> get providers;
  Future<void> updateProvider(String name);
  Future<void> updateGeo(String name);
}

abstract interface class CoreSettingsPort
    implements CoreHealthPort, CoreProviderPort {
  RuntimeSettings get runtimeSettings;
  ProfileService get profiles;
  RxList<CoreLog> get logs;
  RxList<Map<String, dynamic>> get dnsQueries;
  Future<void> reload();
  Future<void> restart();
  Future<T> withStoppedCore<T>(Future<T> Function() action);
  Future<void> manageHelper({required bool uninstall});
  Future<void> setLaunchAtLogin(bool enabled);
}

abstract interface class CoreToolsPort
    implements CoreActivityPort, CoreDiagnosticsPort, CoreProviderPort {}

/// Read-only source for local statistics, the timeline and support reports.
abstract interface class CoreTelemetryPort {
  bool get running;
  bool get preview;
  SettingsService get settings;
  Rx<CoreStatus> get status;
  RxnString get error;
  RxString get version;
  RxList<ClashConnection> get connections;
  RxList<CoreLog> get logs;
  RxMap<String, dynamic> get routeState;
  Rxn<CoreTrafficUpdate> get trafficUpdate;
}

abstract interface class CoreShortcutPort {
  Future<void> toggle();
  Future<void> setMode(String mode);
}

abstract interface class CoreDesktopPort implements CoreShortcutPort {
  bool get running;
  Rx<CoreStatus> get status;
  RxList<CoreLog> get logs;
  RxList<ProxyGroup> get groups;
  RuntimeSettings get runtimeSettings;
  void recordError(Object error);
  Future<void> selectProxy(String group, String name);
  void setForeground(bool value);
  Future<void> setLaunchAtLogin(bool enabled);
  Future<void> stop();
  Future<void> disposeRuntime();
}
