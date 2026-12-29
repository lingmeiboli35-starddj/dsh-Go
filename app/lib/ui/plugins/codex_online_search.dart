import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'codex_filter.dart';

Future<RowData?> pickCodexPlugin(
  BuildContext context, {
  String initial = '',
  List<RowData>? preview,
  String? note,
  Future<RowData> Function(String, String?)? fetch,
  required String Function(Object) describe,
}) {
  final l = context.l10n;
  final zh = l.localeName.startsWith('zh');
  final online = fetch != null;
  final ids = <String>{}, cursors = <String>{};
  final rows = <RowData>[];
  var term = initial.trim();
  String? next, error;
  bool canSearch() => term.isNotEmpty && term.length <= 200;

  Future<void> load(String? cursor) async {
    if (cursor == null) {
      ids.clear();
      cursors.clear();
      rows.clear();
      next = null;
    }
    final page = await fetch!(term, cursor);
    for (final row in (page['plugins'] as List? ?? const []).whereType<RowData>()) {
      final id = row['remotePluginId'] ?? row['id'];
      if (id is String && ids.add(id)) rows.add(row);
    }
    // Consume cursors on success only. A failed page must remain retryable.
    if (cursor != null) cursors.add(cursor);
    final token = page['nextCursor'];
    next = token is String && token.isNotEmpty && !cursors.contains(token) ? token : null;
  }

  bool loading = false, ready = false, autoSearch = online && canSearch();
  Widget body(BuildContext ctx, StateSetter redraw) {
    Future<void> submit([String? cursor]) async {
      if (!ctx.mounted || !canSearch() || loading) return;
      FocusScope.of(ctx).unfocus();
      redraw(() => loading = true);
      try {
        error = null;
        await load(cursor);
      } catch (e) {
        if (ctx.mounted) error = describe(e);
      }
      if (!ctx.mounted) return;
      redraw(() {
        loading = false;
        ready = true;
      });
    }

    if (autoSearch) {
      autoSearch = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => submit());
    }
    final filter = term.toLowerCase();
    final shown =
        preview?.where((r) => "${r['name']} ${r['category']}".toLowerCase().contains(filter)).toList() ?? rows;
    final field = TextFormField(
      initialValue: initial,
      readOnly: loading,
      autofocus: online && initial.isEmpty,
      textInputAction: TextInputAction.search,
      onFieldSubmitted: online ? (_) => submit() : null,
      onChanged: (v) => redraw(() {
        term = v.trim();
        ready = false;
        rows.clear();
      }),
      decoration: InputDecoration(
        labelText: online ? (zh ? '官方在线搜索' : 'Online marketplace') : l.activityVerbSearch,
        errorText: online && term.length > 200 ? (zh ? '最多 200 个字符' : 'Limit 200 characters') : null,
      ),
    );
    final header = Row(
      children: [
        Expanded(child: field),
        if (online) FilledButton(onPressed: loading || !canSearch() ? null : submit, child: Text(zh ? '搜索' : 'Search')),
        const CloseButton(),
      ],
    );
    Widget result(BuildContext ctx, int i) {
      if (i == shown.length) {
        if (error != null) {
          final retry = TextButton(onPressed: () => submit(next), child: Text(l.commonRetry));
          return ListTile(
            title: Text(error!, maxLines: 3, overflow: TextOverflow.ellipsis),
            trailing: retry,
          );
        }
        if (next != null) return TextButton(onPressed: () => submit(next), child: Text(zh ? '加载更多' : 'Load more'));
        return Center(child: Text(zh ? '当前账号未返回匹配项' : 'No matches returned for this account'));
      }
      final row = shown[i], info = row['interface'];
      final summary = info?['shortDescription'] ?? row['category'] ?? row['market'] ?? '';
      return ListTile(
        title: Text(info?['displayName'] ?? row['name']),
        subtitle: Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.pop(ctx, row),
      );
    }

    final footer = ready && !loading && (error != null || next != null || shown.isEmpty);
    final list = ListView.builder(
      itemCount: shown.length + (footer ? 1 : 0),
      itemBuilder: result,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
    );
    return Column(
      children: [
        if (note != null) ListTile(title: const Text('Codex official · GitHub'), subtitle: Text(note)),
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 4, 4), child: header),
        if (loading) const LinearProgressIndicator(),
        Expanded(child: list),
      ],
    );
  }

  final child = SizedBox(width: 560, height: 530, child: StatefulBuilder(builder: body));
  return showDialog(
    context: context,
    builder: (_) => Dialog(insetPadding: const EdgeInsets.all(12), child: child),
  );
}
