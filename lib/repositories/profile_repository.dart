import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../domains/clash_profile.dart';
import '../storage/atomic_file.dart';
import '../storage/restore_transaction.dart';

typedef CommitProfileIndex = Future<void> Function(String encoded);

typedef _ScriptRef = ({String name, int size});

class ProfileRepository {
  ProfileRepository(Directory directory)
    : directory = Directory(p.join(directory.path, 'profiles'));
  static const maxIndexBytes = 4 * 1024 * 1024;
  static const maxScriptBytes = 1024 * 1024;
  // Version 1 (including portable ZIPs) limited Dart string length, not
  // encoded bytes. One UTF-16 code unit takes at most three bytes in UTF-8.
  static const _maxLegacyScriptUnits = 1024 * 1024;
  static const _maxStoredScriptBytes = 3 * _maxLegacyScriptUnits;
  static const _maxScriptTotalBytes = 64 * 1024 * 1024;
  static const _maxLegacyBytes = 64 * 1024 * 1024;
  static final _scriptName = RegExp(r'^[a-f0-9]{64}\.js$');
  final Directory directory;
  Directory get _scripts => Directory(p.join(directory.path, 'scripts'));
  File _script(String name) => File(p.join(_scripts.path, name));
  // Reuse the same immutable string held by the profile. Switching profiles
  // or renaming one must not encode and hash every script again.
  var _knownScripts = <String, _ScriptRef>{};
  final _scriptModified = <String, DateTime>{};
  Directory get dataDirectory => Directory(p.join(directory.path, 'data'));
  File get _index => File(p.join(directory.path, 'index.json'));
  static bool validId(String id) =>
      RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(id);

  Future<({List<ClashProfile> profiles, String? activeId})> read() async {
    await RestoreTransaction(directory.parent).recover();
    await dataDirectory.create(recursive: true);
    _scriptModified.clear();
    if (!await _index.exists()) {
      _knownScripts.clear();
      return (profiles: <ClashProfile>[], activeId: null);
    }
    final length = await _index.length();
    if (length > _maxLegacyBytes) {
      throw const FormatException('Profile index is too large.');
    }
    final decoded = jsonDecode(await _index.readAsString());
    if (decoded is! Map ||
        !const [1, 2].contains(decoded['version']) ||
        decoded['profiles'] is! List) {
      throw const FormatException('The profile index is invalid.');
    }
    final legacy = decoded['version'] == 1;
    if (!legacy && length > maxIndexBytes) {
      throw const FormatException('Profile index is too large.');
    }
    final profiles = <ClashProfile>[];
    final loaded = <String, String>{};
    final refs = <String, _ScriptRef>{};
    var totalScriptBytes = 0;
    final ids = <String>{};
    for (final entry in decoded['profiles'] as List) {
      if (entry is! Map) throw const FormatException('Invalid profile record.');
      final record = Map<String, dynamic>.from(entry);
      final id = record['id'];
      if (id is! String || !validId(id) || !ids.add(id)) {
        throw const FormatException('Invalid or duplicate profile ID.');
      }
      final filename = record['path'];
      if (filename is! String ||
          p.basename(filename) != filename ||
          !RegExp(
            '^${RegExp.escape(id)}-[a-f0-9]{32}\\.yaml\$',
          ).hasMatch(filename)) {
        throw const FormatException('Unsafe profile content path.');
      }
      final file = File(p.join(dataDirectory.path, filename));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw FileSystemException(
          'Profile content is missing or unsafe',
          file.path,
        );
      }
      final scriptName = record['scriptFile'];
      if (!legacy && record['script'] != null && record['script'] != '') {
        throw const FormatException('Unexpected inline profile script.');
      }
      if (!legacy && scriptName != null) {
        if (scriptName is! String || !_scriptName.hasMatch(scriptName)) {
          throw const FormatException('Invalid profile script reference.');
        }
        if (!loaded.containsKey(scriptName)) {
          final script = _script(scriptName);
          if (await FileSystemEntity.type(script.path, followLinks: false) !=
                  FileSystemEntityType.file ||
              await script.length() > _maxStoredScriptBytes) {
            throw const FormatException('Missing or oversized profile script.');
          }
          _scriptModified[scriptName] = await script.lastModified();
          final bytes = await script.readAsBytes();
          totalScriptBytes += bytes.length;
          if (totalScriptBytes > _maxScriptTotalBytes ||
              '${sha256.convert(bytes)}.js' != scriptName) {
            throw const FormatException('Invalid profile script data.');
          }
          // Utf8Decoder strips a leading BOM. Preserve it as part of the
          // original string, so its digest remains stable across restarts.
          final content =
              bytes.length >= 3 &&
                  bytes[0] == 0xef &&
                  bytes[1] == 0xbb &&
                  bytes[2] == 0xbf
              ? '\ufeff${utf8.decode(bytes)}'
              : utf8.decode(bytes);
          validateStoredScript(content);
          loaded[scriptName] = content;
          refs[content] = (name: scriptName, size: bytes.length);
        }
        record['script'] = loaded[scriptName];
      }
      if (legacy && record['script'] is String) {
        validateStoredScript(record['script'] as String);
      }
      record['path'] = file.path;
      profiles.add(ClashProfile.fromJson(record));
    }
    final active = decoded['activeId'];
    if (active != null && (active is! String || !ids.contains(active))) {
      throw const FormatException('The active profile does not exist.');
    }
    _knownScripts = refs;
    if (legacy && length > maxIndexBytes) {
      // Migrate recoverable oversized inline-script indexes before returning.
      await commit(profiles, active as String?);
    }
    return (profiles: profiles, activeId: active as String?);
  }

  static void validateStoredScript(String script) {
    if (script.length > _maxLegacyScriptUnits) {
      throw const FormatException('Oversized profile script.');
    }
  }

  static void validateEditedScript(String script) {
    // Short strings always fit, even if every character needs three bytes.
    if (script.length > maxScriptBytes ||
        (script.length > maxScriptBytes ~/ 3 &&
            utf8.encode(script).length > maxScriptBytes)) {
      throw const FormatException('Profile script exceeds 1 MiB.');
    }
  }

  Future<String> stage(String id, String content) async {
    if (!validId(id)) throw const FormatException('Invalid profile ID.');
    final file = File(
      p.join(dataDirectory.path, '$id-${randomIdentifier()}.yaml'),
    );
    await writePrivateText(file, content);
    return file.path;
  }

  Future<void> commit(
    List<ClashProfile> profiles,
    String? activeId, {
    CommitProfileIndex? commitIndex,
  }) async {
    final scripts = <String, _ScriptRef>{};
    final pending = <String, List<int>>{};
    var total = 0;
    final ids = <String>{};
    final records = profiles.map((profile) {
      if (!validId(profile.id) ||
          !ids.add(profile.id) ||
          !p.isWithin(dataDirectory.path, profile.path)) {
        throw const FormatException('Invalid profile record.');
      }
      final record = {...profile.toJson(), 'path': p.basename(profile.path)};
      if (profile.script.isNotEmpty) {
        final ref = scripts.putIfAbsent(profile.script, () {
          final cached = _knownScripts[profile.script];
          if (cached != null) {
            total += cached.size;
            return cached;
          }
          validateStoredScript(profile.script);
          final bytes = utf8.encode(profile.script);
          final name = '${sha256.convert(bytes)}.js';
          pending[name] = bytes;
          total += bytes.length;
          return (name: name, size: bytes.length);
        });
        if (total > _maxScriptTotalBytes) {
          throw const FormatException('Profile scripts exceed 64 MiB.');
        }
        record.remove('script');
        record['scriptFile'] = ref.name;
      }
      return record;
    }).toList();
    if (activeId != null && !ids.contains(activeId)) {
      throw const FormatException('Invalid active profile.');
    }
    final encoded = jsonEncode({
      'version': scripts.isEmpty ? 1 : 2,
      'profiles': records,
      'activeId': activeId,
    });
    if (utf8.encode(encoded).length > maxIndexBytes) {
      throw const FormatException('Profile index is too large.');
    }
    final staged = <String>{};
    try {
      for (final entry in scripts.entries) {
        final ref = entry.value;
        final file = _script(ref.name);
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type != FileSystemEntityType.file &&
            type != FileSystemEntityType.notFound) {
          throw FileSystemException('Unsafe profile script path', file.path);
        }
        final bytes = pending[ref.name];
        if (bytes == null && type == FileSystemEntityType.file) {
          final stat = await file.stat();
          if (stat.size == ref.size &&
              stat.modified == _scriptModified[ref.name]) {
            continue;
          }
        }
        // Repair missing or externally changed files from the committed
        // in-memory content. A failed index write must keep those repairs.
        await writePrivateAtomic(file, bytes ?? utf8.encode(entry.key));
        if (bytes != null && type == FileSystemEntityType.notFound) {
          staged.add(ref.name);
        }
        _scriptModified[ref.name] = await file.lastModified();
      }
      if (commitIndex == null) {
        await writePrivateText(_index, encoded);
      } else {
        await commitIndex(encoded);
      }
    } catch (_) {
      await _discardScripts(staged);
      rethrow;
    }
    final unused = {
      for (final entry in _knownScripts.entries)
        if (!scripts.containsKey(entry.key)) entry.value.name,
    };
    _knownScripts = scripts;
    await _discardScripts(unused);
  }

  Future<void> _discardScripts(Set<String> names) async {
    for (final name in names) {
      _scriptModified.remove(name);
      try {
        await _script(name).delete();
      } on FileSystemException {
        // The index is authoritative, and has already been committed.
      }
    }
  }

  Future<void> discard(String path) async {
    if (p.isWithin(dataDirectory.path, path)) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
  }
}
