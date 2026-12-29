import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

typedef RowData = Map<String, dynamic>;

final _space = RegExp(r'\s+');
String _searchText(RowData r) {
  final info = r['interface'];
  return [
    ?r['name'],
    ?r['market'],
    ?r['description'],
    ?r['pluginId'],
    ?r['scope'],
    ?r['keywords'],
    ?info?['displayName'],
    ?info?['shortDescription'],
    ?info?['category'],
  ].join(' ').toLowerCase();
}

Object? _source(RowData data, int tab) => switch (tab) {
  2 => data['skills'],
  1 => data['installedRows'] ?? data['plugins'],
  _ => data['plugins'],
};

List<RowData> codexRows(
  RowData data,
  int tab,
  String query, {
  Map<RowData, String>? index,
  String? market,
  String? category,
}) {
  final term = query.trim().toLowerCase();
  final words = term.isEmpty ? const <String>[] : term.split(_space);
  final rows = _source(data, tab) as List? ?? const [];
  if (words.isEmpty && market == null && category == null && tab != 1 && rows is List<RowData>) return rows;
  final matches = <RowData>[];
  for (final row in rows) {
    if (row is! RowData || (tab == 1 && row['installed'] != true)) continue;
    if (market != null && row['market'] != market) continue;
    if (category != null && row['interface']?['category'] != category) continue;
    if (words.isNotEmpty) {
      final text = index == null ? _searchText(row) : index[row] ??= _searchText(row);
      if (!words.every(text.contains)) continue;
    }
    matches.add(row);
  }
  return matches;
}

class CodexFilter extends StatefulWidget {
  const CodexFilter({super.key, required this.tab, required this.data, required this.builder});
  final int tab;
  final RowData data;
  final Widget Function(List<RowData>, String, TextEditingController) builder;
  @override
  State<CodexFilter> createState() => _CodexFilterState();
}

class _CodexFilterState extends State<CodexFilter> with AutomaticKeepAliveClientMixin {
  final input = TextEditingController();
  final index = Map<RowData, String>.identity();
  String? market, category;
  Timer? debounce;
  String query = '';
  List<RowData>? items;
  Object? source;
  Set<String> sources = {}, categories = {};

  bool get filtered => market != null || category != null;
  void updateCatalog() {
    index.clear();
    items = null;
    final all = codexRows(widget.data, widget.tab, '');
    if (widget.tab != 2) {
      sources = all.map((r) => r['market']).whereType<String>().toSet();
      categories = all.map((r) => r['interface']?['category']).whereType<String>().toSet();
      if (!sources.contains(market)) market = null;
      if (!categories.contains(category)) category = null;
    }
    if (query.isEmpty && !filtered) items = all;
  }

  @override
  bool get wantKeepAlive => true;
  @override
  void dispose() {
    debounce?.cancel();
    input.dispose();
    super.dispose();
  }

  void refresh() => setState(() {
    query = input.text;
    items = null;
  });

  void clear() {
    debounce?.cancel();
    input.clear();
    market = category = null;
    refresh();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l = context.l10n;
    final current = _source(widget.data, widget.tab);
    if (!identical(source, current)) {
      source = current;
      updateCatalog();
    }
    final active = query.isNotEmpty || filtered;
    final shown = items ??= codexRows(widget.data, widget.tab, query, index: index, market: market, category: category);
    final zh = l.localeName.startsWith('zh');
    CheckedPopupMenuItem<(bool, String)> option(bool group, String v) =>
        CheckedPopupMenuItem(value: (group, v), checked: (group ? category : market) == v, child: Text(v));
    final actions = [
      if (active) IconButton(icon: const Icon(Icons.clear), tooltip: l.commonClear, onPressed: clear),
      if (sources.isNotEmpty || categories.isNotEmpty)
        PopupMenuButton<(bool, String)>(
          icon: const Icon(Icons.filter_list),
          tooltip: zh ? '筛选' : 'Filter',
          onSelected: (v) {
            if (v.$1) {
              category = category == v.$2 ? null : v.$2;
            } else {
              market = market == v.$2 ? null : v.$2;
            }
            refresh();
          },
          itemBuilder: (_) => [
            for (final s in sources) option(false, s),
            if (categories.isNotEmpty && sources.isNotEmpty) const PopupMenuDivider(),
            for (final c in categories) option(true, c),
          ],
        ),
    ];
    final field = TextField(
      controller: input,
      onChanged: (_) {
        debounce?.cancel();
        debounce = Timer(const Duration(milliseconds: 110), refresh);
      },
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.search),
        hintText: context.l10n.activityVerbSearch,
        labelText: filtered ? [?market, ?category].join(' · ') : null,
        suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: actions),
      ),
    );
    final list = KeyedSubtree(key: ValueKey((query, market, category)), child: widget.builder(shown, query, input));
    return Column(
      children: [
        Padding(padding: const EdgeInsets.all(12), child: field),
        Expanded(child: list),
      ],
    );
  }
}
