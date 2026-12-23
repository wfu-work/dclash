import '../../../../domains/yaml_draft.dart';

/// A complete override document. Field edits change only the addressed leaf.
class ConfigDraft {
  ConfigDraft(Map<String, dynamic> values) : _draft = YamlDocumentDraft(values);

  ConfigDraft._(this._draft);

  factory ConfigDraft.parse(String source) =>
      ConfigDraft._(YamlDocumentDraft.parseMapping(source, label: 'Override'));

  final YamlDocumentDraft _draft;

  Map<String, dynamic> get values => _draft.values;

  dynamic read(List<String> path) => _draft.read(path);

  bool contains(List<String> path) => _draft.contains(path);

  void write(List<String> path, dynamic value) => _draft.write(path, value);

  void remove(List<String> path) => _draft.remove(path);

  String encode() => _draft.encode();
}
