import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domains/clash_connection.dart';
import '../domains/diagnostic_privacy.dart';
import '../domains/network_health.dart';
import '../domains/network_timeline.dart';
import '../storage/local_json_store.dart';
import 'core_service.dart';
import 'health_history_service.dart';
import 'settings_service.dart';
import 'traffic_statistics_service.dart';

/// A bounded, local-only record of state changes and actionable failures.
class NetworkTimelineService extends GetxService {
  NetworkTimelineService(
    this.core,
    this.settings,
    this.health,
    this.traffic, {
    this.memoryOnly = false,
    this.preferences,
    this.directory,
    this.store,
    DateTime Function()? clock,
    this.maxEntries = 300,
    this.retention = const Duration(days: 14),
  }) : _clock = clock ?? DateTime.now;

  static const storageKey = 'cloudrift.network-timeline.v1';
  static const storageFilename = 'network_timeline.v1.json';
  final CoreService core;
  final SettingsService settings;
  final HealthHistoryService health;
  final TrafficStatisticsService traffic;
  final bool memoryOnly;
  final SharedPreferences? preferences;
  final Directory? directory;
  final LocalJsonStore? store;
  final DateTime Function() _clock;
  final int maxEntries;
  final Duration retention;
  final entries = <NetworkTimelineEvent>[].obs;
  final _workers = <Worker>[];
  final _knownReports = <String>{};
  final _knownLogs = <String>{};
  CoreLog? _lastProcessedLog;
  LocalJsonStore? _store;
  Future<void> _writes = Future.value();
  String _status = '';
  String _error = '';
  String _settingsFingerprint = '';
  int? _routeEpoch, _routePicks;
  int? _lastRetentionDays;
  int? _cachedStoredBytes;
  bool _trafficSaveError = false;
  bool _initialized = false;
  bool _closed = false;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    _store = resolveLocalJsonStore(
      memoryOnly: memoryOnly,
      filename: storageFilename,
      legacyKey: storageKey,
      directory: directory,
      preferences: preferences,
      store: store,
    );
    if (!memoryOnly) {
      _restore(await _store!.read());
    }
    _prune();
    _status = core.status.value.name;
    _error = core.error.value ?? '';
    _settingsFingerprint = _fingerprint();
    _lastRetentionDays =
        settings.fields['historyRetentionDays'] as int? ?? retention.inDays;
    _routeEpoch = core.routeState['core-epoch'] as int?;
    _routePicks = core.routeState['picks-version'] as int?;
    _trafficSaveError = traffic.saveError.value;
    _knownReports.addAll(health.entries.map((entry) => entry.id));
    _knownLogs.addAll(core.logs.map(_logSignature));
    _lastProcessedLog = core.logs.isEmpty ? null : core.logs.last;
    _workers.add(ever(core.status, (value) => _onStatus(value.name)));
    _workers.add(ever(core.error, (value) => _onError(value?.toString())));
    _workers.add(ever(core.routeState, (_) => _onRoute()));
    _workers.add(
      ever(settings.fields, (_) {
        _onSettings();
        final days =
            settings.fields['historyRetentionDays'] as int? ?? retention.inDays;
        if (days == _lastRetentionDays) return;
        _lastRetentionDays = days;
        if (_prune()) _schedulePersist();
      }),
    );
    _workers.add(ever(health.entries, (_) => _onHealthReports()));
    _workers.add(ever(core.logs, (_) => _onLogs()));
    _workers.add(
      ever(traffic.saveError, (value) => _onTrafficSaveError(value)),
    );
  }

  void _onStatus(String value) {
    if (value == _status) return;
    _status = value;
    add(
      kind: TimelineKind.core,
      severity: value == 'failed'
          ? TimelineSeverity.error
          : TimelineSeverity.info,
      titleKey: 'timelineCoreStatus',
      params: {'status': value},
    );
  }

  void _onError(String? value) {
    final next = value ?? '';
    if (next.isEmpty || next == _error) {
      _error = next;
      return;
    }
    _error = next;
    add(
      kind: TimelineKind.error,
      severity: TimelineSeverity.error,
      titleKey: 'timelineCoreError',
      detail: DiagnosticPrivacy.sanitize(next, maxLength: 240),
    );
  }

  void _onRoute() {
    final epoch = core.routeState['core-epoch'] as int?;
    final picks = core.routeState['picks-version'] as int?;
    if (epoch == null ||
        picks == null ||
        (epoch == _routeEpoch && picks == _routePicks)) {
      return;
    }
    _routeEpoch = epoch;
    _routePicks = picks;
    add(
      kind: TimelineKind.route,
      severity: TimelineSeverity.info,
      titleKey: 'timelineRouteChanged',
    );
  }

  String _fingerprint() => jsonEncode([
    settings.fields['mode'],
    settings.fields['systemProxy'],
    settings.fields['tunEnabled'],
    settings.fields['mixedPort'],
    settings.fields['dnsOverride'].toString().isNotEmpty,
  ]);

  void _onSettings() {
    final current = _fingerprint();
    if (current == _settingsFingerprint) return;
    final previous = jsonDecode(_settingsFingerprint) as List;
    final next = jsonDecode(current) as List;
    _settingsFingerprint = current;
    if (previous[0] != next[0]) {
      add(
        kind: TimelineKind.settings,
        severity: TimelineSeverity.info,
        titleKey: 'timelineModeChanged',
        params: {'mode': '${next[0]}'},
      );
    }
    if (previous[1] != next[1]) {
      add(
        kind: TimelineKind.settings,
        severity: TimelineSeverity.info,
        titleKey: 'timelineSystemProxyChanged',
        params: {'state': next[1] == true ? 'enabled' : 'disabled'},
      );
    }
    if (previous[2] != next[2]) {
      add(
        kind: TimelineKind.settings,
        severity: TimelineSeverity.info,
        titleKey: 'timelineTunChanged',
        params: {'state': next[2] == true ? 'enabled' : 'disabled'},
      );
    }
    if (previous[3] != next[3] || previous[4] != next[4]) {
      add(
        kind: TimelineKind.settings,
        severity: TimelineSeverity.info,
        titleKey: 'timelineNetworkSettingsChanged',
      );
    }
  }

  void _onHealthReports() {
    for (final report in health.entries) {
      if (!_knownReports.add(report.id)) continue;
      final failed = report.results.values
          .where((result) => result.status == HealthStatus.failed)
          .length;
      final warning = report.results.values
          .where((result) => result.status == HealthStatus.warning)
          .length;
      add(
        kind: TimelineKind.health,
        severity: failed > 0
            ? TimelineSeverity.error
            : warning > 0
            ? TimelineSeverity.warning
            : TimelineSeverity.info,
        titleKey: failed == 0 && warning == 0
            ? 'timelineHealthPassed'
            : 'timelineHealthAttention',
        params: {'failed': '$failed', 'warnings': '$warning'},
        occurredAt: report.checkedAt,
      );
    }
  }

  void _onLogs() {
    final logs = core.logs;
    if (logs.isEmpty) {
      _knownLogs.clear();
      _lastProcessedLog = null;
      return;
    }
    var start = 0;
    final last = _lastProcessedLog;
    if (last != null) {
      final index = logs.lastIndexWhere((log) => identical(log, last));
      if (index >= 0) {
        start = index + 1;
      } else {
        // The bounded log buffer was replaced or truncated. Scan the current
        // window from the beginning while retaining signatures for entries
        // that are still present, avoiding duplicate timeline events after
        // the 1000-item buffer evicts its oldest object.
      }
    }
    for (var index = start; index < logs.length; index++) {
      final log = logs[index];
      final signature = _logSignature(log);
      if (!_knownLogs.add(signature)) continue;
      final level = log.level.toLowerCase();
      if (level != 'error' && level != 'warn' && level != 'warning') continue;
      add(
        kind: TimelineKind.error,
        severity: level == 'error'
            ? TimelineSeverity.error
            : TimelineSeverity.warning,
        titleKey: 'timelineLogIssue',
        detail: DiagnosticPrivacy.sanitize(log.message, maxLength: 240),
        occurredAt: log.time,
      );
    }
    _lastProcessedLog = logs.isEmpty ? null : logs.last;
    while (_knownLogs.length > 1200) {
      _knownLogs.remove(_knownLogs.first);
    }
  }

  static String _logSignature(dynamic log) =>
      '${log.time.toUtc().microsecondsSinceEpoch}:${log.level}:${log.message.hashCode}';

  void _onTrafficSaveError(bool value) {
    if (value == _trafficSaveError) return;
    _trafficSaveError = value;
    if (value) {
      add(
        kind: TimelineKind.traffic,
        severity: TimelineSeverity.warning,
        titleKey: 'timelineTrafficSaveFailed',
      );
    }
  }

  void add({
    required TimelineKind kind,
    required TimelineSeverity severity,
    required String titleKey,
    Map<String, String> params = const {},
    String detail = '',
    DateTime? occurredAt,
  }) {
    if (settings.fields['recordTimeline'] == false) return;
    final event = NetworkTimelineEvent.create(
      kind: kind,
      severity: severity,
      titleKey: titleKey,
      params: {
        for (final entry in params.entries.take(8))
          DiagnosticPrivacy.sanitize(entry.key, maxLength: 64):
              DiagnosticPrivacy.sanitize(entry.value, maxLength: 256),
      },
      detail: DiagnosticPrivacy.sanitize(detail, maxLength: 512),
      occurredAt: occurredAt ?? _clock(),
    );
    entries.insert(0, event);
    _prune();
    _cachedStoredBytes = null;
    _schedulePersist();
  }

  int get storedBytes => _cachedStoredBytes ??= utf8
      .encode(jsonEncode(entries.map((e) => e.toMap()).toList()))
      .length;

  Future<void> clear() async {
    entries.clear();
    _cachedStoredBytes = null;
    await _persist();
  }

  bool _prune() {
    final before = entries.length;
    final cutoff = _clock().toUtc().subtract(
      Duration(
        days:
            settings.fields['historyRetentionDays'] as int? ?? retention.inDays,
      ),
    );
    entries.removeWhere((entry) => entry.occurredAt.isBefore(cutoff));
    entries.sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    if (entries.length > maxEntries) {
      entries.removeRange(maxEntries, entries.length);
    }
    final changed = entries.length != before;
    if (changed) _cachedStoredBytes = null;
    return changed;
  }

  void _restore(String? raw) {
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final ids = <String>{};
      for (final value in decoded) {
        try {
          final event = NetworkTimelineEvent.fromMap(value);
          if (ids.add(event.id)) entries.add(event);
        } on Object {
          // One corrupt historical event must not block the timeline.
        }
      }
      _cachedStoredBytes = null;
    } on FormatException {
      // Keep a malformed payload untouched until the next valid write.
    }
  }

  Timer? _saveTimer;
  void _schedulePersist() {
    if (_closed) return;
    _saveTimer ??= Timer(const Duration(seconds: 2), () {
      _saveTimer = null;
      unawaited(_persist().catchError((Object _) {}));
    });
  }

  Future<void> _persist() {
    final write = _writes.then((_) async {
      final encoded = jsonEncode(
        entries.map((event) => event.toMap()).toList(),
      );
      if (!memoryOnly) {
        await _store!.write(encoded);
      }
      _cachedStoredBytes = utf8.encode(encoded).length;
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    await _persist();
  }

  @override
  void onClose() {
    if (_closed) return;
    _closed = true;
    _saveTimer?.cancel();
    _saveTimer = null;
    for (final worker in _workers) {
      worker.dispose();
    }
    unawaited(flush().catchError((Object _) {}));
    super.onClose();
  }
}
