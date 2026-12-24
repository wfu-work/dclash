import 'dart:async';
import 'dart:collection';

import 'package:get/get.dart';

import '../../domains/clash_connection.dart';

/// Coalesces high-frequency core IPC events into bounded UI updates so bursty
/// log, request, DNS, traffic-delta, and delay streams do not trigger O(N) list
/// shifts or hundreds of rebuild notifications per second.
class CoreEventBatcher {
  CoreEventBatcher({
    required this.logs,
    required this.requests,
    required this.dnsQueries,
    required this.delays,
    this.batchWindow = Duration.zero,
    this.limit = 1000,
  }) : assert(limit > 0);

  final RxList<CoreLog> logs;
  final RxList<Map<String, dynamic>> requests;
  final RxList<Map<String, dynamic>> dnsQueries;
  final RxMap<String, int> delays;
  final Duration batchWindow;
  final int limit;

  final ListQueue<CoreLog> _pendingLogs = ListQueue<CoreLog>();
  final ListQueue<Map<String, dynamic>> _pendingRequests =
      ListQueue<Map<String, dynamic>>();
  final ListQueue<Map<String, dynamic>> _pendingDns =
      ListQueue<Map<String, dynamic>>();
  final Map<String, ({Object? upload, Object? download})> _pendingTrafficById =
      <String, ({Object? upload, Object? download})>{};
  final Map<String, int> _pendingDelays = <String, int>{};

  Timer? _timer;
  bool _flushScheduled = false;
  bool _disposed = false;
  int _scheduleToken = 0;

  void enqueueLog(CoreLog entry) {
    if (_disposed) return;
    _pushBounded(_pendingLogs, entry);
    _scheduleFlush();
  }

  void enqueueRequest(Map<String, dynamic> entry) {
    if (_disposed) return;
    _pushBounded(_pendingRequests, entry);
    _scheduleFlush();
  }

  void enqueueDns(Map<String, dynamic> entry) {
    if (_disposed) return;
    _pushBounded(_pendingDns, entry);
    _scheduleFlush();
  }

  void enqueueDelay(String name, int value) {
    if (_disposed) return;
    if (_pendingDelays.length >= limit && !_pendingDelays.containsKey(name)) {
      _flushDelays();
    }
    _pendingDelays[name] = value;
    _scheduleFlush();
  }

  void enqueueRequestTraffic(Iterable<Map> updates) {
    if (_disposed) return;
    var added = false;
    Set<String>? visible;
    for (final raw in updates) {
      final id = '${raw['id']}';
      // Statistics receive the entire stream separately. Under pressure
      // retain only counters that can still be displayed after this flush.
      if (visible == null &&
          _pendingTrafficById.length >= limit &&
          !_pendingTrafficById.containsKey(id)) {
        final overflow = requests.length + _pendingRequests.length - limit;
        final retained = {
          for (final request in requests.skip(overflow > 0 ? overflow : 0))
            '${request['id']}',
          for (final request in _pendingRequests) '${request['id']}',
        };
        _pendingTrafficById.removeWhere((key, _) => !retained.contains(key));
        visible = retained;
      }
      if (visible != null && !visible.contains(id)) continue;
      _pendingTrafficById[id] = (
        upload: raw['upload'],
        download: raw['download'],
      );
      added = true;
    }
    if (added) _scheduleFlush();
  }

  void flush() {
    _flushScheduled = false;
    _timer?.cancel();
    _timer = null;

    _flushList(logs, _pendingLogs);
    _flushRequestsAndTraffic();
    _flushList(dnsQueries, _pendingDns);
    _flushDelays();
  }

  void clearPending() {
    _scheduleToken++;
    _flushScheduled = false;
    _timer?.cancel();
    _timer = null;
    _pendingLogs.clear();
    _pendingRequests.clear();
    _pendingDns.clear();
    _pendingTrafficById.clear();
    _pendingDelays.clear();
  }

  void dispose() {
    _disposed = true;
    clearPending();
  }

  void _pushBounded<T>(ListQueue<T> queue, T entry) {
    queue.addLast(entry);
    while (queue.length > limit) {
      queue.removeFirst();
    }
  }

  void _scheduleFlush() {
    if (_disposed || _flushScheduled) return;
    _flushScheduled = true;
    final token = _scheduleToken;
    if (batchWindow <= Duration.zero) {
      scheduleMicrotask(() {
        if (!_disposed && token == _scheduleToken && _flushScheduled) {
          flush();
        }
      });
    } else {
      _timer = Timer(batchWindow, () {
        if (!_disposed && token == _scheduleToken && _flushScheduled) {
          flush();
        }
      });
    }
  }

  void _flushList<T>(RxList<T> target, ListQueue<T> pending) {
    if (pending.isEmpty) return;
    // ignore: invalid_use_of_protected_member
    final backing = target.value;
    if (pending.length >= limit) {
      backing
        ..clear()
        ..addAll(pending);
    } else {
      final overflow = backing.length + pending.length - limit;
      if (overflow > 0) {
        backing.removeRange(0, overflow);
      }
      backing.addAll(pending);
    }
    pending.clear();
    target.refresh();
  }

  void _flushRequestsAndTraffic() {
    final hasRequests = _pendingRequests.isNotEmpty;
    final hasTraffic = _pendingTrafficById.isNotEmpty;
    if (!hasRequests && !hasTraffic) return;

    // ignore: invalid_use_of_protected_member
    final backing = requests.value;
    var mutated = false;

    if (hasRequests) {
      if (_pendingRequests.length >= limit) {
        backing
          ..clear()
          ..addAll(_pendingRequests);
      } else {
        final overflow = backing.length + _pendingRequests.length - limit;
        if (overflow > 0) {
          backing.removeRange(0, overflow);
        }
        backing.addAll(_pendingRequests);
      }
      _pendingRequests.clear();
      mutated = true;
    }

    if (hasTraffic) {
      for (var i = 0; i < backing.length; i++) {
        final request = backing[i];
        final delta = _pendingTrafficById['${request['id']}'];
        if (delta == null ||
            (request['upload'] == delta.upload &&
                request['download'] == delta.download)) {
          continue;
        }
        backing[i] = {
          ...request,
          'upload': delta.upload,
          'download': delta.download,
        };
        mutated = true;
      }
      _pendingTrafficById.clear();
    }

    if (mutated) {
      requests.refresh();
    }
  }

  void _flushDelays() {
    if (_pendingDelays.isEmpty) return;
    // ignore: invalid_use_of_protected_member
    final backing = delays.value;
    var mutated = false;
    for (final entry in _pendingDelays.entries) {
      if (backing[entry.key] != entry.value) {
        backing[entry.key] = entry.value;
        mutated = true;
      }
    }
    _pendingDelays.clear();
    if (mutated) {
      delays.refresh();
    }
  }
}
