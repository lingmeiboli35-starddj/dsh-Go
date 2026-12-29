import 'package:dsh_app/ui/chat/agent/codex_choices.dart';
import 'package:dsh_app/ui/plugins/codex_extensions_page.dart';
import 'package:dsh_app/ui/plugins/codex_editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('search combines words from different fields without indexing missing values', () {
    final data = {
      'plugins': [
        {
          'name': 'Board',
          'market': 'demo',
          'interface': {'category': 'Planning'},
        },
        {'name': 'Other', 'market': 'demo'},
      ],
    };
    expect(codexRows(data, 0, '  PLANNING  board ').single['name'], 'Board');
    expect(codexRows(data, 0, 'null'), isEmpty);
  });
  test('local installation and skills remain visible during marketplace failure', () {
    final pages = <String, dynamic>{
      'snapshot': {
        'target': 'abc',
        'plugins': [
          {'id': 'demo@local', 'name': 'demo', 'installed': true, 'snapshot': true},
        ],
        'skills': [
          {'name': 'quick', 'snapshot': true},
        ],
      },
    };
    final snapshot = mergeCodexSections(pages);
    expect(codexRows(snapshot, 1, '').single['snapshot'], true);
    expect(codexRows(snapshot, 2, '').single['name'], 'quick');
    expect(codexRows(snapshot, 0, 'linear').first['preview'], true);
    pages['installed'] = {
      'plugins': [
        {'id': 'demo@local', 'name': 'demo', 'enabled': true, 'installed': true},
      ],
    };
    pages['skills'] = {
      'skills': [
        {'name': 'native'},
      ],
    };
    pages['market'] = {
      'plugins': [
        {'id': 'other@local', 'name': 'other', 'market': 'local'},
      ],
    };
    final ready = mergeCodexSections(pages);
    expect(codexRows(ready, 1, '').single['enabled'], true);
    expect(codexRows(ready, 2, '').single['name'], 'native');
    expect(codexRows(ready, 0, 'other').single['name'], 'other');
  });

  test('selects installed plugins without mixing market or skill rows', () {
    const data = {
      'plugins': [
        {'name': 'a', 'installed': true},
        {'name': 'b', 'installed': false},
      ],
      'skills': [
        {'name': 'c'},
      ],
    };
    expect(codexRows(data, 1, '').single['name'], 'a');
    expect(codexRows(data, 0, 'B').single['name'], 'b');
    expect(codexRows(data, 2, 'c').single['name'], 'c');
  });
  test('folder imports keep a single unambiguous root and reject traversal', () {
    expect(codexFiles({'root/SKILL.md': 'text'}), {'SKILL.md': 'text'});
    expect(() => codexFiles({'../SKILL.md': 'bad'}), throwsFormatException);
    expect(() => codexFiles({'a/SKILL.md': 'a', 'b/SKILL.md': 'b'}), throwsFormatException);
  });

  test('batch updates exclude disabled, unknown and unavailable plugins', () {
    const current = {
      'installed': true,
      'enabled': true,
      'availability': 'AVAILABLE',
      'version': '2',
      'localVersion': '1',
    };
    final rows = codexUpdateCandidates({
      'plugins': [
        current,
        {...current, 'enabled': false},
        {...current, 'localVersion': '2'},
        {...current, 'availability': 'BLOCKED'},
        {...current, 'version': null},
        {...current, 'installed': false},
        {...current, 'installPolicy': 'NOT_AVAILABLE'},
      ],
    });
    expect(rows, [current]);
  });
  test('chat hides ambiguous and disabled names', () {
    expect(
      enabledCodexSkills([
        {'name': 'greet', 'enabled': true},
        {'name': 'greet', 'enabled': true},
        {'name': 'ignore', 'enabled': false},
        {'name': 'demo:go', 'enabled': true},
      ]),
      {'demo:go'},
    );
  });
  test('MCP form accepts HTTPS but rejects embedded credentials and query strings', () {
    expect(codexMcpConfig('demo', 'https://example.org/mcp'), contains('mcpServers'));
    for (final bad in [
      'http://example.org',
      'https://user:p@example.org',
      'https://example.org/?key=x',
      'https://example.org/#secret',
    ]) {
      expect(() => codexMcpConfig('demo', bad), throwsFormatException);
    }
  });
  test('plugin review includes hooks and apps with skill names', () {
    expect(
      codexComponents({
        'skills': [
          {'name': 'a'},
        ],
        'hooks': ['start'],
        'apps': [
          {'id': 'docs'},
        ],
      }),
      ['skills · a', 'apps · docs', 'hooks · start'],
    );
  });
}
