import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

typedef RowData = Map<String, dynamic>;

String _searchText(RowData row) => [
  row['name'],
  row['market'],
  row['description'],
  row['pluginId'],
  row['scope'],
  row['keywords'],
  row['interface']?['displayName'],
  row['interface']?['shortDescription'],
  row['interface']?['category'],
].where((value) => value != null).join(' ').toLowerCase();

List<RowData> codexRows(
  RowData data,
  int tab,
  String query, {
  Map<RowData, String>? index,
  String? market,
  String? category,
}) {
  final key = tab == 2
      ? 'skills'
      : tab == 1 && data.containsKey('installedRows')
      ? 'installedRows'
      : 'plugins';
  final rows = (data[key] as List? ?? const []).whereType<RowData>();
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
  return rows.where((row) {
    if (tab == 1 && row['installed'] != true) return false;
    if (market != null && row['market'] != market) return false;
    if (category != null && row['interface']?['category'] != category) return false;
    if (words.isEmpty) return true;
    final text = index?.putIfAbsent(row, () => _searchText(row)) ?? _searchText(row);
    return words.every(text.contains);
  }).toList();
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
  Timer? debounce;
  String query = '';
  String? market, category;
  late List<RowData> items;
  Set<String> sources = {}, categories = {};

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    updateCatalog();
  }

  @override
  void didUpdateWidget(CodexFilter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data == widget.data) return;
    if (widget.tab == 2 && identical(oldWidget.data['skills'], widget.data['skills'])) return;
    updateCatalog();
  }

  void updateCatalog() {
    index.clear();
    if (widget.tab != 2) {
      final rows = codexRows(widget.data, widget.tab, '');
      sources = rows.map((row) => row['market']).whereType<String>().toSet();
      categories = rows.map((row) => row['interface']?['category']).whereType<String>().toSet();
      if (!sources.contains(market)) market = null;
      if (!categories.contains(category)) category = null;
      if (query.isEmpty && market == null && category == null) {
        items = rows;
        return;
      }
    }
    filter();
  }

  void filter() {
    items = codexRows(widget.data, widget.tab, query, index: index, market: market, category: category);
  }

  @override
  void dispose() {
    debounce?.cancel();
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final zh = context.l10n.localeName.startsWith('zh');
    final filtered = market != null || category != null;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: input,
            onChanged: (v) {
              debounce?.cancel();
              debounce = Timer(
                const Duration(milliseconds: 110),
                () => setState(() {
                  query = v;
                  filter();
                }),
              );
            },
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: context.l10n.activityVerbSearch,
              labelText: filtered ? [?market, ?category].join(' · ') : null,
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (query.isNotEmpty || filtered)
                    IconButton(
                      icon: const Icon(Icons.clear),
                      tooltip: zh ? '清空搜索和筛选' : 'Clear search and filters',
                      onPressed: () => setState(() {
                        debounce?.cancel();
                        input.clear();
                        query = '';
                        market = category = null;
                        filter();
                      }),
                    ),
                  if (sources.isNotEmpty || categories.isNotEmpty)
                    PopupMenuButton<(bool, String)>(
                      icon: const Icon(Icons.filter_list),
                      tooltip: zh ? '筛选' : 'Filter',
                      onSelected: (v) => setState(() {
                        if (v.$1) {
                          category = category == v.$2 ? null : v.$2;
                        } else {
                          market = market == v.$2 ? null : v.$2;
                        }
                        filter();
                      }),
                      itemBuilder: (_) => [
                        for (final s in sources)
                          CheckedPopupMenuItem(value: (false, s), checked: s == market, child: Text(s)),
                        if (categories.isNotEmpty && sources.isNotEmpty) const PopupMenuDivider(),
                        for (final c in categories)
                          CheckedPopupMenuItem(value: (true, c), checked: c == category, child: Text(c)),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: KeyedSubtree(key: ValueKey((query, market, category)), child: widget.builder(items, query, input)),
        ),
      ],
    );
  }
}
