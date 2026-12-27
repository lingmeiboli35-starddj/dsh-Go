import 'package:dsh_app/ui/plugins/codex_extensions_page.dart';
import 'package:dsh_app/ui/plugins/codex_editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
