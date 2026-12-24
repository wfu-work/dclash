import 'package:get/get.dart';

import 'core_metrics_parser.dart';

/// Owners outlive a particular native runtime. Resetting a session discards
/// its in-flight replies and route stamp, while retaining active subscribers.
class CoreRouteWatcher {
  CoreRouteWatcher({required this.invoke, required this.available});
  final Future<dynamic> Function(String, [dynamic]) invoke;
  final bool Function() available;
  final state = <String, dynamic>{}.obs;
  final _owners = Set<Object>.identity();
  int _session = 0;

  Future<void> set(Object owner, {required bool enabled}) async {
    if (enabled) {
      _owners.add(owner);
      // Diagnostics request a fresh stamp both before and after each probe.
    } else {
      if (!_owners.remove(owner) || _owners.isNotEmpty) return;
    }
    if (available()) await _sync();
  }

  Future<void> restore() async {
    if (_owners.isEmpty || !available()) return;
    try {
      await _sync();
    } on Object {
      // An optional watch cannot prevent a connection. A probe retries it.
    }
  }

  Future<void> _sync() async {
    final session = _session;
    final response = await invoke('watchRoute', _owners.isNotEmpty);
    if (session == _session && available()) accept(coreMap(response));
  }

  void accept(Map<String, dynamic> data) {
    final epoch = data['core-epoch'], picks = data['picks-version'];
    if (epoch is! int || picks is! int) return;
    final previous = state['core-epoch'] as int?;
    if (previous != null &&
        (epoch < previous ||
            (epoch == previous &&
                picks <= (state['picks-version'] as int? ?? -1)))) {
      return;
    }
    state.value = Map.of(data);
  }

  void reset() {
    _session++;
    if (state.isNotEmpty) state.clear();
  }

  void dispose() {
    _owners.clear();
    reset();
  }
}
