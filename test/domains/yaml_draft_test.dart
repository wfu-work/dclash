import 'package:dclash_flutter/domains/yaml_draft.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('YamlDocumentDraft', () {
    test('parses, reads, writes, removes, and prunes empty parents', () {
      final draft = YamlDocumentDraft.parseMapping('''
dns:
  enable: true
  fallback:
    - 1.1.1.1
''');
      expect(draft.read(['dns', 'enable']), isTrue);
      expect(draft.contains(['dns', 'fallback']), isTrue);
      expect(draft.contains(['dns', 'missing']), isFalse);

      draft.write(['dns', 'nameserver'], ['8.8.8.8']);
      expect(draft.read(['dns', 'nameserver']), ['8.8.8.8']);

      draft.remove(['dns', 'fallback']);
      expect(draft.contains(['dns', 'fallback']), isFalse);
      draft.remove(['dns', 'enable']);
      draft.remove(['dns', 'nameserver']);
      expect(draft.values, isEmpty);
      expect(draft.encode(), isEmpty);
    });

    test('rejects non-mapping intermediate segments in strict mode', () {
      final draft = YamlDocumentDraft({'dns': 'scalar'});
      expect(() => draft.write(['dns', 'enable'], true), throwsFormatException);
    });

    test(
      'applyDotPathEdits preserves unrelated keys and isolates original',
      () {
        final original = <String, dynamic>{
          'name': 'node-1',
          'ws-opts': {
            'path': '/old',
            'headers': {'Host': 'a.com'},
          },
          'extra': ['keep'],
        };
        final edited = YamlDocumentDraft.applyDotPathEdits(original, {
          'ws-opts.path': '/new',
          'ws-opts.headers.Host': null,
          'tls': true,
        });

        expect(YamlDocumentDraft.readDotPath(original, 'ws-opts.path'), '/old');
        expect(YamlDocumentDraft.readDotPath(edited, 'ws-opts.path'), '/new');
        expect(
          YamlDocumentDraft.readDotPath(edited, 'ws-opts.headers.Host'),
          isNull,
        );
        expect(edited['tls'], isTrue);
        expect(edited['extra'], ['keep']);
      },
    );
  });
}
