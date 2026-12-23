import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'atomic_file.dart';

/// Persistence backend for local JSON documents and telemetry histories.
abstract interface class LocalJsonStore {
  Future<String?> read();
  Future<void> write(String payload);
  Future<void> delete();
}

/// In-memory store for read-only previews and isolated tests.
class MemoryJsonStore implements LocalJsonStore {
  String? _payload;

  @override
  Future<String?> read() async => _payload;

  @override
  Future<void> write(String payload) async {
    _payload = payload;
  }

  @override
  Future<void> delete() async {
    _payload = null;
  }
}

/// Legacy [SharedPreferences] adapter retained for existing preference-mocked
/// tests and callers that do not pass a private storage directory.
class PreferencesJsonStore implements LocalJsonStore {
  PreferencesJsonStore({
    required this.key,
    this.preferences,
    Future<SharedPreferences> Function()? preferencesProvider,
  }) : _preferencesProvider =
           preferencesProvider ?? SharedPreferences.getInstance;

  final String key;
  final SharedPreferences? preferences;
  SharedPreferences? _resolved;
  final Future<SharedPreferences> Function() _preferencesProvider;

  Future<SharedPreferences> _resolve() async =>
      _resolved ??= preferences ?? await _preferencesProvider();

  @override
  Future<String?> read() async => (await _resolve()).getString(key);

  @override
  Future<void> write(String payload) async {
    final saved = await (await _resolve()).setString(key, payload);
    if (!saved) throw StateError('Could not save $key');
  }

  @override
  Future<void> delete() async {
    await (await _resolve()).remove(key);
  }
}

/// Atomic, owner-private (`0600`) file-backed JSON store with one-time
/// migration from a legacy [SharedPreferences] key.
class PrivateFileJsonStore implements LocalJsonStore {
  PrivateFileJsonStore({
    required this.directory,
    required this.filename,
    this.legacyPreferences,
    this.legacyKey,
    this.maxBytes = 64 * 1024 * 1024,
  });

  final Directory directory;
  final String filename;
  final Future<SharedPreferences> Function()? legacyPreferences;
  final String? legacyKey;
  final int maxBytes;

  File get file => File(p.join(directory.path, filename));

  @override
  Future<String?> read() async {
    final target = file;
    final type = await FileSystemEntity.type(target.path, followLinks: false);
    if (type == FileSystemEntityType.file) {
      final length = await target.length();
      if (length > maxBytes) {
        throw FormatException('$filename exceeds the maximum storage size');
      }
      return target.readAsString();
    }
    final key = legacyKey;
    final provider = legacyPreferences;
    if (key == null || provider == null) return null;
    try {
      final preferences = await provider();
      final legacy = preferences.getString(key);
      if (legacy == null || legacy.isEmpty) return null;
      await write(legacy);
      try {
        await preferences.remove(key);
      } on Object {
        // The private file is already committed; best-effort cleanup only.
      }
      return legacy;
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String payload) async {
    await directory.create(recursive: true);
    await writePrivateText(file, payload);
  }

  @override
  Future<void> delete() async {
    final target = file;
    if (await FileSystemEntity.type(target.path, followLinks: false) ==
        FileSystemEntityType.file) {
      await target.delete();
    }
  }
}

/// Resolves the storage backend for a service, preferring an explicit [store],
/// then a private file under [directory]/[subdirectory], then legacy
/// [SharedPreferences] when neither is supplied.
LocalJsonStore resolveLocalJsonStore({
  required bool memoryOnly,
  required String filename,
  required String legacyKey,
  Directory? directory,
  String subdirectory = 'telemetry',
  SharedPreferences? preferences,
  LocalJsonStore? store,
}) {
  if (memoryOnly) return MemoryJsonStore();
  if (store != null) return store;
  if (directory != null) {
    return PrivateFileJsonStore(
      directory: subdirectory.isEmpty
          ? directory
          : Directory(p.join(directory.path, subdirectory)),
      filename: filename,
      legacyPreferences: preferences != null
          ? () async => preferences
          : SharedPreferences.getInstance,
      legacyKey: legacyKey,
    );
  }
  return PreferencesJsonStore(key: legacyKey, preferences: preferences);
}
