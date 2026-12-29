import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'codex_filter.dart';

class CodexOnlineSearch extends StatefulWidget {
  const CodexOnlineSearch({super.key, required this.initial, required this.fetch, required this.describe});
  final String initial;
  final Future<RowData> Function(String query, String? cursor) fetch;
  final String Function(Object error) describe;

  @override
  State<CodexOnlineSearch> createState() => _CodexOnlineSearchState();
}

class _CodexOnlineSearchState extends State<CodexOnlineSearch> {
  late final input = TextEditingController(text: widget.initial);
  final rows = <RowData>[];
  final ids = <String>{};
  final cursors = <String>{};
  String? next, error;
  bool loading = false, searched = false;

  @override
  void initState() {
    super.initState();
    if (widget.initial.isNotEmpty && widget.initial.length <= 200) unawaited(search());
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> search({bool more = false}) async {
    final term = input.text.trim();
    if (loading || term.isEmpty || term.length > 200) return;
    final cursor = more ? next : null;
    setState(() {
      loading = true;
      error = null;
      if (!more) {
        rows.clear();
        ids.clear();
        cursors.clear();
        next = null;
      }
    });
    try {
      final page = await widget.fetch(term, cursor);
      if (!mounted) return;
      for (final row in (page['plugins'] as List? ?? []).whereType<RowData>()) {
        final id = row['remotePluginId'] ?? row['id'];
        if (id is String && ids.add(id)) rows.add(row);
      }
      // Record only successful pages so a failed request can retry the same cursor.
      if (cursor != null) cursors.add(cursor);
      final token = page['nextCursor'];
      next = token is String && token.isNotEmpty && !cursors.contains(token) ? token : null;
    } catch (e) {
      if (mounted) error = widget.describe(e);
    } finally {
      if (mounted) {
        setState(() {
          loading = false;
          searched = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final zh = l.localeName.startsWith('zh');
    final term = input.text.trim();
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: SizedBox(
        width: 560,
        height: 530,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: input,
                      readOnly: loading,
                      autofocus: term.isEmpty,
                      textInputAction: TextInputAction.search,
                      onFieldSubmitted: (_) => search(),
                      onChanged: (_) => setState(() {
                        searched = false;
                        error = next = null;
                        rows.clear();
                      }),
                      decoration: InputDecoration(
                        labelText: zh ? '官方在线搜索' : 'Online marketplace',
                        errorText: term.length > 200 ? (zh ? '最多 200 个字符' : 'Limit 200 characters') : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: loading || term.isEmpty || term.length > 200
                        ? null
                        : () {
                            FocusScope.of(context).unfocus();
                            search();
                          },
                    child: Text(zh ? '搜索' : 'Search'),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            if (loading) const LinearProgressIndicator(),
            Expanded(
              child: ListView.builder(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                itemCount: rows.length + 1,
                itemBuilder: (_, i) {
                  if (i == rows.length) {
                    if (loading || !searched) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        children: [
                          if (error != null) ...[
                            Text(error!, maxLines: 3, overflow: TextOverflow.ellipsis),
                            TextButton(
                              onPressed: () => search(more: next != null),
                              child: Text(l.commonRetry),
                            ),
                          ] else if (next != null)
                            TextButton(onPressed: () => search(more: true), child: Text(zh ? '加载更多' : 'Load more'))
                          else if (rows.isEmpty)
                            Text(zh ? '当前账号未返回匹配项' : 'No matches returned for this account'),
                        ],
                      ),
                    );
                  }
                  final row = rows[i];
                  return ListTile(
                    title: Text(row['interface']?['displayName'] ?? row['name']),
                    subtitle: Text(
                      row['interface']?['shortDescription'] ?? row['market'] ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(context, row),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
