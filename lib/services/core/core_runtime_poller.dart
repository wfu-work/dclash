import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:get/get.dart';

import '../../domains/clash_connection.dart';
import '../../domains/traffic_statistics.dart';
import 'core_metrics_parser.dart';

/// Polls are owned by a runtime epoch. A late response from a stopped
/// session must neither publish data nor block the next session's first poll.
class CoreRuntimePoller {
  CoreRuntimePoller({
    required this.invoke,
    required this.isCurrent,
    required this.interval,
    required this.onError,
  });
  final Future<dynamic> Function(String, [dynamic]) invoke;
  final bool Function(int) isCurrent;
  final int Function() interval;
  final void Function(Object) onError;

  final connections = <ClashConnection>[].obs;
  final trafficUpdate = Rxn<CoreTrafficUpdate>();
  final upload = 0.obs,
      download = 0.obs,
      totalUpload = 0.obs,
      totalDownload = 0.obs,
      memory = 0.obs;

  final _parser = ConnectionSnapshotParser();
  Timer? _pollTimer;
  int? _pollingEpoch;
  int? scheduledInterval;
  DateTime? _lastDetailPollAt;

  void cancel() {
    _parser.clear();
    _pollTimer?.cancel();
    _pollTimer = null;
    _lastDetailPollAt = null;
    scheduledInterval = null;
  }

  void schedule(int epoch) {
    scheduledInterval = interval();
    _pollTimer?.cancel();
    _pollTimer = Timer(Duration(seconds: interval()), () async {
      if (!isCurrent(epoch)) return;
      try {
        await poll(epoch);
      } catch (e) {
        if (isCurrent(epoch)) onError(e);
      }
      if (isCurrent(epoch)) schedule(epoch);
    });
  }

  Future<void> poll(int epoch, {bool forceDetails = false}) async {
    if (_pollingEpoch == epoch || !isCurrent(epoch)) return;
    _pollingEpoch = epoch;
    try {
      final detailInterval = Duration(seconds: interval() < 5 ? 5 : interval());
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
      if (!isCurrent(epoch)) return;
      final traffic = coreMap(results[0]);
      final total = coreMap(results[1]);
      upload.value = coreInteger(traffic['up']);
      download.value = coreInteger(traffic['down']);
      totalUpload.value = coreInteger(total['up']);
      totalDownload.value = coreInteger(total['down']);
      var snapshot = <String, dynamic>{};
      List<ClashConnection>? parsedConnections;
      if (includeDetails) {
        snapshot = coreMap(results[2]);
        final stats = coreMap(results[3]);
        memory.value = memoryBytes(stats);
        parsedConnections = _parser.parse(snapshot);
        _lastDetailPollAt = DateTime.now();
        final visible = parsedConnections.length > 5000
            ? parsedConnections.take(5000).toList()
            : parsedConnections;
        if (!listEquals(connections, visible)) {
          connections.value = List.of(visible);
        }
      }
      publishTrafficSnapshot(
        snapshot,
        epoch,
        total: total,
        parsedConnections: parsedConnections,
      );
    } finally {
      if (_pollingEpoch == epoch) _pollingEpoch = null;
    }
  }

  void publishTrafficSnapshot(
    Map<String, dynamic> snapshot,
    int session, {
    Map<String, dynamic>? total,
    List<ClashConnection>? parsedConnections,
  }) {
    final up = snapshot['uploadTotal'] ?? total?['up'];
    final down = snapshot['downloadTotal'] ?? total?['down'];
    final previous = trafficUpdate.value;
    final totalsOnly =
        parsedConnections == null && !snapshot.containsKey('connections');
    if (totalsOnly &&
        previous?.session == session &&
        previous?.totals != null &&
        previous!.totals!.upload == up &&
        previous.totals!.download == down) {
      return;
    }
    final connections =
        parsedConnections ??
        (!totalsOnly
            // Final, post-cancel samples never populate the next session's cache.
            ? ConnectionSnapshotParser().parse(snapshot)
            : previous?.session == session
            ? previous!.connections
            : const <ClashConnection>[]);
    trafficUpdate.value = CoreTrafficUpdate(
      session: session,
      totalsOnly: totalsOnly,
      totals: up is num && down is num
          ? TrafficAmount(coreInteger(up), coreInteger(down))
          : null,
      connections: connections,
    );
  }
}
