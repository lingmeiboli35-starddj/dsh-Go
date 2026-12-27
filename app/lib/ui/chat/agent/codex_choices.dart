import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../state/agent_backend_state.dart';
import '../../../state/agent_settings_state.dart';
import '../mention/mention_text_controller.dart';

Set<String> enabledCodexSkills(List entries) {
  final counts = <String, int>{};
  for (final row in entries.whereType<Map>()) {
    final name = row['name'];
    if (row['enabled'] == true && name is String) counts.update(name, (n) => n + 1, ifAbsent: () => 1);
  }
  return counts.entries.where((e) => e.value == 1).map((e) => e.key).toSet();
}

final _enabledSkills = FutureProvider.autoDispose.family<Set<String>, String?>((ref, cwd) async {
  final host = ref.watch(agentBackendsConnectionProvider);
  if (host == null) return <String>{};
  final channel = host.client.openAgentChannel();
  try {
    final response = await channel.codexExtensions('list', {'cwd': ?cwd, 'section': 'skills'});
    return enabledCodexSkills(response['skills'] as List? ?? []);
  } finally {
    await channel.dispose();
  }
}, retry: (_, _) => null);

/// Only offer skills the active Codex thread reports. A plugin mention
/// selects its concrete skill instead of sending an unresolved @name.
class CodexChoices extends ConsumerWidget {
  const CodexChoices({super.key, required this.input});
  final MentionTextController input;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = input.value;
    if (!value.selection.isValid || !value.selection.isCollapsed || !value.composing.isCollapsed) {
      return const SizedBox.shrink();
    }
    final end = value.selection.end;
    final match = RegExp(r'(?:^|\s)([\$@])([\w:.-]*)$').firstMatch(value.text.substring(0, end));
    if (match == null) return const SizedBox.shrink();
    final inventory = ref.watch(agentInventoryProvider('codex')).value;
    if (inventory == null) return const SizedBox.shrink();
    final cwd = ref.watch(agentChatProvider.select((view) => view.cwd));
    final enabled = ref.watch(_enabledSkills(cwd)).asData?.value;
    if (enabled == null) return const SizedBox.shrink();
    final query = match[2]!.toLowerCase();
    final items = inventory.skills
        .where(
          (s) =>
              enabled.contains(s.name) &&
              (match[1] != '@' || s.name.contains(':')) &&
              s.name.toLowerCase().contains(query),
        )
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return TextFieldTapRegion(
      child: SizedBox(
        height: 52,
        child: ListView.separated(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 6),
          itemBuilder: (_, i) {
            final skill = items[i];
            final token = '\$${skill.name}';
            return Tooltip(
              message: skill.description ?? skill.scope ?? skill.name,
              child: ActionChip(
                label: Text(token),
                onPressed: () {
                  if (input.value != value) return;
                  input.insertMention(token, start: end - match[2]!.length - 1, end: end, skill: true);
                },
              ),
            );
          },
        ),
      ),
    );
  }
}
