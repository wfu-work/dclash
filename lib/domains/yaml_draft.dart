import 'dart:convert';

import 'package:yaml/yaml.dart';

import '../utils/yaml_config.dart';

/// Unified YAML mapping draft and path-editing engine shared by both the
/// structured settings override editor and the visual profile builder.
class YamlDocumentDraft {
  YamlDocumentDraft(this.values);

  factory YamlDocumentDraft.parseMapping(
    String source, {
    String label = 'Override',
    int maxBytes = 16 * 1024 * 1024,
  }) {
    if (source.trim().isEmpty) return YamlDocumentDraft(<String, dynamic>{});
    if (utf8.encode(source).length > maxBytes) {
      throw FormatException(
        '$label exceeds the ${maxBytes ~/ (1024 * 1024)} MiB limit.',
      );
    }
    final parsed = loadYaml(source);
    if (parsed is YamlMap && parsed.isEmpty) {
      return YamlDocumentDraft(<String, dynamic>{});
    }
    return YamlDocumentDraft(parseMapping(source, label));
  }

  final Map<String, dynamic> values;

  static Map<String, dynamic> deepCopyMap(Map<String, dynamic> value) => {
    for (final entry in value.entries) entry.key: _deepCopyValue(entry.value),
  };

  static dynamic _deepCopyValue(dynamic value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          '${entry.key}': _deepCopyValue(entry.value),
      };
    }
    if (value is List) {
      return <dynamic>[for (final item in value) _deepCopyValue(item)];
    }
    return value;
  }

  static dynamic readPath(Map<String, dynamic> root, List<String> path) {
    dynamic current = root;
    for (final key in path) {
      if (current is! Map || !current.containsKey(key)) return null;
      current = current[key];
    }
    return current;
  }

  static dynamic readDotPath(Map<String, dynamic> root, String dotPath) =>
      readPath(root, dotPath.split('.'));

  static bool containsPath(Map<String, dynamic> root, List<String> path) {
    if (path.isEmpty) return false;
    dynamic current = root;
    for (var index = 0; index < path.length; index++) {
      if (current is! Map || !current.containsKey(path[index])) return false;
      if (index == path.length - 1) return true;
      current = current[path[index]];
    }
    return false;
  }

  static void writePath(
    Map<String, dynamic> root,
    List<String> path,
    dynamic value, {
    bool strictParent = true,
  }) {
    if (path.isEmpty) {
      throw const FormatException('Path must not be empty.');
    }
    var current = root;
    for (final key in path.take(path.length - 1)) {
      final existing = current[key];
      if (existing != null && existing is! Map) {
        if (strictParent) {
          throw FormatException(
            '"$key" must be a mapping. Edit the YAML to change its structure.',
          );
        }
        final replacement = <String, dynamic>{};
        current[key] = replacement;
        current = replacement;
        continue;
      }
      final child = existing == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(existing as Map);
      current[key] = child;
      current = child;
    }
    current[path.last] = value;
  }

  static void removePath(
    Map<String, dynamic> root,
    List<String> path, {
    bool pruneEmptyParents = true,
  }) {
    if (path.isEmpty) return;
    void walk(Map<String, dynamic> current, int index) {
      final key = path[index];
      if (index == path.length - 1) {
        current.remove(key);
        return;
      }
      final next = current[key];
      if (next is! Map<String, dynamic>) {
        if (next is Map) {
          final copy = Map<String, dynamic>.from(next);
          walk(copy, index + 1);
          if (pruneEmptyParents && copy.isEmpty) {
            current.remove(key);
          } else {
            current[key] = copy;
          }
        }
        return;
      }
      walk(next, index + 1);
      if (pruneEmptyParents && next.isEmpty) {
        current.remove(key);
      }
    }

    walk(root, 0);
  }

  /// Applies dot-delimited leaf edits onto a deep copy of [original].
  /// Null values remove the addressed leaf while leaving unrelated keys intact.
  static Map<String, dynamic> applyDotPathEdits(
    Map<String, dynamic> original,
    Map<String, dynamic> edits, {
    bool pruneEmptyParents = false,
  }) {
    final result = deepCopyMap(original);
    for (final entry in edits.entries) {
      final segments = entry.key.split('.');
      if (entry.value == null) {
        if (pruneEmptyParents) {
          removePath(result, segments, pruneEmptyParents: true);
        } else {
          // Ensure parent mappings exist for consistency with builder drafts
          // that materialize intermediate sections before removing a leaf.
          var current = result;
          for (final segment in segments.take(segments.length - 1)) {
            final value = current[segment];
            current[segment] = value is Map
                ? Map<String, dynamic>.from(value)
                : <String, dynamic>{};
            current = current[segment] as Map<String, dynamic>;
          }
          current.remove(segments.last);
        }
      } else {
        writePath(result, segments, entry.value, strictParent: false);
      }
    }
    return result;
  }

  dynamic read(List<String> path) => readPath(values, path);

  bool contains(List<String> path) => containsPath(values, path);

  void write(List<String> path, dynamic value, {bool strictParent = true}) =>
      writePath(values, path, value, strictParent: strictParent);

  void remove(List<String> path, {bool pruneEmptyParents = true}) =>
      removePath(values, path, pruneEmptyParents: pruneEmptyParents);

  String encode() => values.isEmpty ? '' : encodeYaml(values);
}
