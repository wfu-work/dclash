import 'dart:convert';

import '../settings_service.dart';

/// Serialized persistence store for explicit per-profile proxy group choices.
class CoreProxySelectionStore {
  CoreProxySelectionStore(this._settings, {this.onError});

  final SettingsService _settings;
  final void Function(Object error)? onError;
  Future<void> _writes = Future.value();

  Map<String, String> forProfile(String profileId) {
    final all = _readAll();
    final selected = all[profileId];
    return selected == null
        ? <String, String>{}
        : Map<String, String>.from(selected);
  }

  Future<void> remember(String? profileId, String group, String name) {
    if (profileId == null || group.isEmpty || name.isEmpty) {
      return Future.value();
    }
    return _enqueue(() async {
      final all = _readAll();
      final selected = Map<String, String>.from(
        all[profileId] ?? const <String, String>{},
      );
      selected[group] = name;
      all[profileId] = selected;
      await _writeAll(all);
    });
  }

  Future<void> removeProfiles(Set<String> removedProfileIds) {
    if (removedProfileIds.isEmpty) return Future.value();
    return _enqueue(() async {
      final all = _readAll();
      var removed = false;
      for (final id in removedProfileIds) {
        if (all.remove(id) != null) removed = true;
      }
      if (!removed) return;
      await _writeAll(all);
    });
  }

  Future<void> prune(Set<String> validProfileIds) => _enqueue(() async {
    final all = _readAll();
    final before = all.length;
    all.removeWhere((id, _) => !validProfileIds.contains(id));
    if (all.length == before) return;
    await _writeAll(all);
  });

  Map<String, Map<String, String>> _readAll() {
    final raw = _settings.rawFields['proxySelections'];
    final all = <String, Map<String, String>>{};
    if (raw is! String || raw.trim().isEmpty) return all;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          if (entry.key is String && entry.value is Map) {
            all[entry.key as String] = {
              for (final item in (entry.value as Map).entries)
                if (item.key is String && item.value is String)
                  item.key as String: item.value as String,
            };
          }
        }
      }
    } on Object {
      // Malformed legacy data is ignored and replaced on the next valid write.
    }
    return all;
  }

  Future<void> _writeAll(Map<String, Map<String, String>> all) async {
    try {
      await _settings.set('proxySelections', jsonEncode(all));
    } catch (error) {
      onError?.call(error);
    }
  }

  Future<void> _enqueue(Future<void> Function() task) {
    final result = _writes.then((_) => task());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}
