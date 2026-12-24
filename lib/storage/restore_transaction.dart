import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'atomic_file.dart';

/// Only these documents can participate in a restore. The journal contains
/// enum names and existence flags, never paths supplied by an archive.
enum RestoreDocument {
  scripts('settings/blobs/scripts.v1.txt'),
  resources('settings/blobs/resources.v1.txt'),
  proxySelections('settings/blobs/proxySelections.v1.txt'),
  preferences('settings/preferences.v1.json'),
  profiles('profiles/index.json');

  const RestoreDocument(this.path);
  final String path;

  File file(Directory root) => File(p.joinAll([root.path, ...path.split('/')]));
}

/// Undo journal for multi-file writes. The settings queue serializes writers;
/// a profile restore also holds the profile mutation queue. Profile YAML and
/// scripts are immutable staged files, so only their index needs journaling.
class RestoreTransaction {
  RestoreTransaction(this.root);
  final Directory root;

  Directory get _directory => Directory(p.join(root.path, '.restore-v1'));
  File get _marker => File(p.join(_directory.path, 'pending.json'));
  File _old(RestoreDocument key) => File(p.join(_directory.path, key.name));

  Future<void> commit(Map<RestoreDocument, String> documents) async {
    await recover();
    final existed = <String, bool>{};
    try {
      for (final key in documents.keys) {
        final file = key.file(root);
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type != FileSystemEntityType.file &&
            type != FileSystemEntityType.notFound) {
          throw FileSystemException('Invalid restore destination', file.path);
        }
        existed[key.name] = type == FileSystemEntityType.file;
        if (existed[key.name]!) {
          await writePrivateAtomic(_old(key), await file.readAsBytes());
        }
      }
      await writePrivateText(_marker, jsonEncode(existed));
      for (final entry in documents.entries) {
        await writePrivateText(entry.key.file(root), entry.value);
      }
      // Removing this marker commits the entire set. Until then startup can
      // repeat rollback even if the previous rollback itself was interrupted.
      await _marker.delete();
    } catch (error) {
      try {
        await recover();
      } catch (rollback) {
        throw StateError('Restore failed: $error. Rollback pending: $rollback');
      }
      rethrow;
    }
    await _cleanup();
  }

  Future<void> recover() async {
    final type = await FileSystemEntity.type(
      _directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.directory) {
      throw FileSystemException('Invalid restore journal', _directory.path);
    }
    if (await _marker.exists()) {
      final raw = jsonDecode(await _marker.readAsString()) as Map;
      final previous = {
        for (final entry in raw.entries)
          RestoreDocument.values.byName(entry.key as String):
              entry.value as bool,
      };
      for (final entry in previous.entries) {
        final file = entry.key.file(root);
        if (entry.value) {
          await writePrivateAtomic(file, await _old(entry.key).readAsBytes());
        } else if (await file.exists()) {
          await file.delete();
        }
      }
      await _marker.delete();
    }
    await _cleanup();
  }

  Future<void> _cleanup() async {
    try {
      for (final key in RestoreDocument.values) {
        final file = _old(key);
        if (await file.exists()) await file.delete();
      }
      await _directory.delete();
    } on FileSystemException {
      // A committed transaction must not be reported as failed if cleanup
      // was interrupted. Retry on the next open.
    }
  }
}
