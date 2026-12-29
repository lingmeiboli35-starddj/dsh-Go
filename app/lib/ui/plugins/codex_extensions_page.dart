import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../../state/agent_settings_state.dart';
import '../../state/hosts_state.dart';
import '../remote/agent_inventory_pages.dart';
import '../remote/agent_settings_page.dart';
import '../remote/host_switcher.dart';
import '../remote/remote_screen.dart';
import '../theme/app_icons.dart';
import 'codex_editor.dart';
import 'codex_public_index.dart';

typedef RowData = Map<String, dynamic>;

bool _official(Object? name) => name == 'openai-curated' || name == 'openai-curated-remote';

List<RowData> codexRows(RowData data, int tab, String query) {
  final list =
      (data[tab == 2
                      ? 'skills'
                      : tab == 1 && data.containsKey('installedRows')
                      ? 'installedRows'
                      : 'plugins']
                  as List? ??
              const [])
          .whereType<RowData>();
  final search = query.trim().toLowerCase();
  return list
      .where(
        (p) =>
            (tab != 1 || p['installed'] == true) &&
            (search.isEmpty ||
                [
                  p['name'],
                  p['market'],
                  p['description'],
                  p['pluginId'],
                  p['keywords'],
                  p['interface']?['displayName'],
                  p['interface']?['shortDescription'],
                  p['interface']?['category'],
                ].join(' ').toLowerCase().contains(search)),
      )
      .toList();
}

// A delayed result may only replace its own section. Installed state comes
// from the local RPC even when a remote marketplace omits a cached plugin.
RowData mergeCodexSections(RowData pages) {
  final snapshot = pages['snapshot'] as RowData?;
  final localMarket = pages['localMarket'] as RowData?;
  final market = pages['market'] as RowData? ?? localMarket;
  final installed = pages['installed'] as RowData?;
  final skills = pages['skills'] as RowData?;
  // The signed-in global list omits the on-device curated marketplace.
  // Keep both, collapsing only identical plugin IDs, regardless of reply order.
  final catalogs = [if (localMarket != null && localMarket != market) localMarket, ?market];
  final byId = {
    for (final page in catalogs)
      for (final p in (page['plugins'] as List? ?? []).whereType<RowData>()) p['id']: p,
  };
  final rows = byId.values;
  final local = <dynamic, RowData>{
    for (final p in rows)
      if (p['installed'] == true) p['id']: p,
  };
  for (final p in ((installed ?? (market == null ? snapshot : null))?['plugins'] as List? ?? []).whereType<RowData>()) {
    if (p['installed'] != true) continue;
    final matched = byId[p['id']];
    local[p['id']] = {...?matched, ...p, if (matched?['version'] != null) 'version': matched!['version']};
  }
  final catalog = <RowData>[for (final row in rows) local[row['id']] ?? row];
  if (!catalog.any((p) => _official(p['market']))) {
    catalog.addAll([
      for (final e in codexPublicIndex.entries)
        if (!local.containsKey('${e.key}@openai-curated'))
          {
            'name': e.key,
            'market': 'OpenAI · GitHub',
            'preview': true,
            'interface': {'category': e.value},
          },
    ]);
  }
  return {
    'target': (skills ?? installed ?? market ?? snapshot)?['target'],
    'version': (skills ?? installed ?? market)?['version'],
    'accountType': market?['accountType'],
    'marketStatus': market?['marketStatus'],
    'plugins': catalog,
    'installedRows': local.values.toList(),
    'skills': (skills ?? snapshot)?['skills'] ?? const [],
    'sources': catalogs.isEmpty
        ? (installed?['sources'] ?? const [])
        : <String>{for (final page in catalogs) ...(page['sources'] as List? ?? []).whereType<String>()}.toList(),
    'errors': {for (final page in catalogs) ...(page['errors'] as List? ?? []).whereType<String>()}.toList(),
  };
}

List<RowData> codexUpdateCandidates(RowData data) => codexRows(data, 1, '')
    .where(
      (row) =>
          row['enabled'] == true &&
          row['version'] != null &&
          row['localVersion'] != null &&
          row['version'] != row['localVersion'] &&
          row['availability'] == 'AVAILABLE' &&
          row['installPolicy'] != 'NOT_AVAILABLE',
    )
    .toList();

List<String> codexComponents(Map plugin) => [
  for (final k in ['skills', 'mcpServers', 'apps', 'hooks', 'scheduledTasks'])
    for (final value in plugin[k] as List? ?? []) '$k · ${value is Map ? value['name'] ?? value['id'] ?? k : value}',
];

Future<void> showCodexExtensions(BuildContext context, {int tab = 0, String? cwd}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => CodexExtensionsPage(tab: tab, cwd: cwd),
  ),
);

class CodexExtensionsButton extends StatelessWidget {
  const CodexExtensionsButton({super.key});
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Codex · ${context.l10n.pluginsTitle}',
    icon: const Icon(AppIcons.plugin),
    onPressed: () => showCodexExtensions(context),
  );
}

void _pickHost(BuildContext context) {
  final nav = Navigator.of(context);
  showHostSheet(
    context,
    onManage: () {
      if (nav.mounted) nav.push(MaterialPageRoute<void>(builder: (_) => const RemoteScreen()));
    },
  );
}

class CodexExtensionsPage extends ConsumerStatefulWidget {
  const CodexExtensionsPage({super.key, this.tab = 0, this.cwd});
  final int tab;
  final String? cwd;
  @override
  ConsumerState<CodexExtensionsPage> createState() => _ExtensionsState();
}

class _ExtensionsState extends ConsumerState<CodexExtensionsPage> {
  late final initialHost = ref.read(activeHostProvider);

  @override
  Widget build(BuildContext context) {
    final original = ref.watch(activeHostProvider) == initialHost;
    final host = ref.watch(agentBackendsConnectionProvider);
    if (host == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Codex')),
        body: Center(
          child: FilledButton.icon(
            icon: const Icon(Icons.dns_outlined),
            onPressed: () => _pickHost(context),
            label: Text(context.l10n.remoteSwitchHost),
          ),
        ),
      );
    }
    final backend = ref
        .watch(agentBackendsScanProvider.select((v) => v.snapshot))
        ?.backends
        .where((b) => b.id == 'codex')
        .firstOrNull;
    if (backend != null && !backend.installed && !backend.isChecking) {
      final l = context.l10n;
      return Scaffold(
        appBar: AppBar(title: const Text('Codex')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                onPressed: () => _pickHost(context),
                icon: const Icon(Icons.dns_outlined),
                label: Text(host.label),
              ),
              Text(l.agentBackendNotInstalled),
              FilledButton(
                onPressed: () => Navigator.push(context, AgentSettingsPage.route('codex')),
                child: Text(l.agentSettingsInstall),
              ),
            ],
          ),
        ),
      );
    }
    final project = original ? widget.cwd ?? ref.watch(agentNewChatCwdProvider) : null;
    return _Center(
      key: ValueKey((host.client, project)),
      client: host.client,
      label: host.label,
      tab: widget.tab,
      cwd: project,
    );
  }
}

class _Center extends ConsumerStatefulWidget {
  const _Center({super.key, required this.client, required this.label, required this.tab, this.cwd});
  final DshClient client;
  final String label;
  final int tab;
  final String? cwd;
  @override
  ConsumerState<_Center> createState() => _CenterState();
}

class _CenterState extends ConsumerState<_Center> {
  late final AgentChannel channel = widget.client.openAgentChannel();
  late String? cwd = widget.cwd;
  final pages = <String, dynamic>{};
  RowData data = mergeCodexSections({});
  int generation = 0;
  final loading = <String>{};
  final failures = <String, String>{};
  Timer? debounce;
  final installedNames = <String, List<String>>{};
  Set<String> categories = {};
  List<RowData> candidates = [];
  void indexRows() {
    data = mergeCodexSections(pages);
    categories = codexRows(data, 0, '').map((p) => p['interface']?['category']).whereType<String>().toSet();
    candidates = codexUpdateCandidates(data);
    installedNames.clear();
    for (final p in codexRows(data, 1, '')) {
      (installedNames[p['market']] ??= []).add(p['name']);
    }
  }

  bool busy = false, onlineSearching = false;
  String? error, progress;
  String query = '';
  String? market, category;
  DateTime? refreshed;
  bool get zh => context.l10n.localeName.startsWith('zh');
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  @override
  void dispose() {
    debounce?.cancel();
    unawaited(channel.dispose());
    super.dispose();
  }

  bool get current => mounted && identical(widget.client, ref.read(agentBackendsConnectionProvider)?.client);
  Future<RowData> call(String action, [RowData args = const {}]) {
    if (!current) throw StateError('Host changed');
    return channel.codexExtensions(action, {'cwd': ?cwd, 'target': ?data['target'], ...args});
  }

  String reason(Object e) => agentOpUnsupported(e) ? context.l10n.agentSettingsUpdateHint : e.toString();
  Future<void> load({bool refresh = false}) async {
    if (busy || !current || (refresh && loading.isNotEmpty)) return;
    final request = ++generation;
    bool valid() => current && request == generation;
    setState(() {
      error = null;
      failures.clear();
      loading
        ..clear()
        ..addAll(['skills', 'installed', 'localMarket', 'market']);
    });
    bool legacy = false;
    Future<void> fetch(String section) async {
      try {
        final value = await call('list', {'section': section, 'refresh': refresh}).timeout(
          Duration(
            seconds: switch (section) {
              'snapshot' => 4,
              // Allow for server startup, the 68s global RPC and transport within the 90s channel deadline.
              'market' => 86,
              _ => 18,
            },
          ),
        );
        if (!valid()) return;
        setState(() {
          if (value['section'] == null) {
            // Older hosts return the combined payload. Do not start three duplicate scans.
            legacy = true;
            for (final k in ['skills', 'installed', 'market']) {
              pages[k] = value;
            }
            loading.clear();
          } else {
            if (data['target'] != null && data['target'] != value['target']) {
              pages.clear();
            }
            pages[section] = value;
          }
          if (section != 'snapshot') refreshed = DateTime.now();
          indexRows();
          loading.remove(section);
          if (!loading.contains('market') && !loading.contains('localMarket')) {
            if (!(data['sources'] as List? ?? []).contains(market)) market = null;
            if (!categories.contains(category)) category = null;
          }
        });
      } catch (e) {
        if (!valid()) return;
        setState(() {
          loading.remove(section);
          if (section != 'snapshot') {
            final timeout =
                e is TimeoutException || (e is DshRemoteException && e.code == 'agent-backends/codex-timeout');
            failures[section] = section == 'market' && timeout
                ? (zh ? '在线市场响应超时，可检查网络后重试' : 'Online catalog timed out. Check your connection and retry.')
                : reason(e);
            if (e is DshRemoteException && e.code == 'agent-backends/codex-missing') {
              ref.read(agentBackendsScanProvider.notifier).ensureActivated();
            }
          }
        });
      }
    }

    if (pages.isEmpty) await fetch('snapshot');
    if (!valid() || legacy) return;
    await Future.wait([fetch('skills'), fetch('installed'), fetch('localMarket'), fetch('market')]);
  }

  Future<bool> confirm(String title, String text) async {
    final l = context.l10n;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: SingleChildScrollView(child: SelectableText(text)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.commonCancel)),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l.commonConfirm)),
            ],
          ),
        ) ??
        false;
  }

  Future<void> change(String action, RowData args, String title, String body) async {
    if (!current || busy) return;
    final l = context.l10n;
    final warning = zh
        ? '只安装可信来源。扩展可能运行脚本、访问文件或连接外部服务。'
        : 'Only install trusted extensions. They may run scripts, access files or connect to services.';
    final write = ['compose', 'importSkill', 'install', 'addSource', 'refreshSource'].contains(action);
    if (!await confirm(title, '${widget.label}\n$body${write ? '\n\n$warning' : ''}') || !current || busy) return;
    final chat = ref.read(agentChatProvider);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await call(action, args);
      if (!mounted || !current) return;
      final installed = action == 'install' || action == 'importSkill';
      final same =
          chat.backendId == 'codex' &&
          chat.session != null &&
          chat.cwd == cwd &&
          ref.read(agentNewChatCwdProvider) == cwd &&
          chat.session?.key == ref.read(agentChatProvider).session?.key;
      final auth = result['appsNeedingAuth'] as List? ?? [];
      final text = action == 'compose'
          ? '${result['plugin']} · ${l.pluginsMarketTitle} → ${l.commonInstall}'
          : auth.isNotEmpty
          ? (zh ? '请在 Codex 完成授权' : 'Complete authorization in Codex')
          : installed && same
          ? (zh ? '已安装，新会话生效' : 'Installed. Opens in a new chat.')
          : l.commonDone;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
          persist: false,
          action: installed && same
              ? SnackBarAction(
                  label: l.commonNewChat,
                  onPressed: () {
                    if (!current ||
                        ref.read(agentNewChatCwdProvider) != cwd ||
                        ref.read(agentChatProvider).session?.key != chat.session?.key) {
                      return;
                    }
                    unawaited(ref.read(agentChatProvider.notifier).newChat());
                    Navigator.pop(context);
                  },
                )
              : null,
        ),
      );
    } catch (e) {
      if (current) setState(() => error = reason(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (current && error == null) {
      ref.invalidate(agentInventoryProvider('codex'));
      await load();
    }
  }

  Future<RowData> read(String path) async =>
      RowData.from((await call('readSkill', {'path': path, 'bundle': true}))['files'] as Map);
  Future<void> skillImport(RowData files, {String origin = ''}) async {
    final l = context.l10n;
    var scope = 'user';
    if (cwd != null) {
      final picked = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(l.commonInstall),
          children: [
            for (final item in {'user': l.agentScopeUser, 'project': '${l.agentScopeProject} · $cwd'}.entries)
              SimpleDialogOption(onPressed: () => Navigator.pop(ctx, item.key), child: Text(item.value)),
          ],
        ),
      );
      if (picked == null || !current) return;
      scope = picked;
    }
    await change(
      'importSkill',
      {'files': files, 'scope': scope},
      l.commonInstall,
      '$origin\n$scope · .agents/skills\n${files.keys.join('\n')}\n${files['SKILL.md']}',
    );
  }

  Future<void> github(bool official) async {
    final repo = official
        ? 'openai/skills'
        : (await codexText(
            context,
            'GitHub · owner/repository',
          ))?.trim().replaceFirst(RegExp(r'^https://github\.com/'), '').replaceFirst(RegExp(r'/$'), '');
    if (repo == null || repo.isEmpty || !current) return;
    RowData? files;
    String origin = '';
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final catalog = await call('githubSkills', {'repo': repo});
      if (!mounted || !current) return;
      final paths = (catalog['paths'] as List).cast<String>();
      if (paths.isEmpty) throw FormatException(zh ? '未找到可导入的 SKILL.md' : 'No supported SKILL.md found');
      final folder = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(repo),
          children: [
            for (final path in paths)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, path),
                child: Text(official ? path.split('/').last : path),
              ),
          ],
        ),
      );
      if (folder == null || !current) return;
      final result = await call('githubSkills', {'repo': repo, 'folder': folder, 'revision': catalog['revision']});
      files = RowData.from(result['files'] as Map);
      origin = "$repo/$folder · ${result['revision']}";
    } finally {
      if (mounted) setState(() => busy = false);
    }
    if (current) await skillImport(files, origin: origin);
  }

  Future<void> updates(List<RowData> items) async {
    final l = context.l10n;
    final warning = zh ? '将从来源重新安装。请核对组件，授权可能变化。' : 'Reinstall from source. Review components and access changes.';
    final targets = [
      for (final p in items)
        "${p['id']} · ${p['localVersion'] ?? '?'} → ${p['version'] ?? (zh ? '来源当前版本' : 'current source')}",
    ];
    if (busy || !await confirm(l.commonUpdate, "${widget.label}\n$warning\n${targets.join('\n')}") || !current) return;
    final report = <String>[];
    setState(() {
      busy = true;
      error = null;
    });
    try {
      for (final (index, p) in items.indexed) {
        if (!current) return;
        setState(() => progress = "${index + 1}/${items.length} · ${p['name']}");
        final args = {
          'plugin': p['id'],
          'localMarket': p['localMarket'] == true,
          'remotePluginId': ?p['remotePluginId'],
        };
        try {
          final detail = (await call('details', args))['plugin'] as Map;
          final components = codexComponents(detail);
          final existing = codexRows(
            data,
            2,
            '',
          ).where((s) => s['pluginId'] == p['id']).map((s) => "skills · ${s['name']}").toSet();
          final review = components.where((v) => !existing.contains(v)).join('\n');
          if (!current) return;
          if (review.isNotEmpty || components.isEmpty) {
            final msg = zh ? '新增或无法比对的组件，请确认来源可信。' : 'New or unverified components. Confirm you trust this source.';
            if (!await confirm(targets[index], '$msg\n$review')) {
              report.add("${p['name']} · ${l.commonCancel}");
              continue;
            }
          }
          if (!current) return;
          final result = await call('update', args);
          final auth = (result['appsNeedingAuth'] as List? ?? []).isNotEmpty;
          report.add("${p['name']} · ${auth ? (zh ? '请在 Codex 完成授权' : 'Authorize in Codex') : l.commonDone}");
        } catch (e) {
          if (!current) return;
          report.add("${p['name']} · ${reason(e)}");
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          progress = null;
        });
      }
    }
    if (!mounted || !current) return;
    await load();
    if (!mounted || !current) return;
    if (report.length == 1) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(report.single, maxLines: 3), behavior: SnackBarBehavior.floating));
    } else {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l.commonUpdate),
          content: SingleChildScrollView(child: Text(report.join('\n'))),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.commonDone))],
        ),
      );
    }
  }

  Future<void> searchOnline({String? name, String? cursor}) async {
    if (!current || busy || onlineSearching || data['target'] == null) return;
    final term = (name ?? await codexText(context, zh ? '搜索官方在线市场' : 'Search online marketplace', initial: query))
        ?.trim();
    if (!mounted || term == null || term.isEmpty || term.length > 200 || !current || busy || onlineSearching) return;
    final started = generation;
    setState(() => onlineSearching = true);
    RowData? response;
    try {
      response = await call('searchMarket', {'query': term, 'cursor': ?cursor});
    } catch (e) {
      if (mounted && current && generation == started) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(reason(e), maxLines: 3)));
      }
    } finally {
      if (mounted) setState(() => onlineSearching = false);
    }
    if (!mounted || !current || generation != started || response == null) return;
    final items = (response['plugins'] as List? ?? []).whereType<RowData>().toList();
    final next = response['nextCursor'] as String?;
    final selected = await showDialog<RowData>(
      context: context,
      builder: (ctx) => Dialog(
        child: SizedBox(
          width: 560,
          height: 480,
          child: Column(
            children: [
              ListTile(
                title: Text(zh ? '官方在线搜索' : 'Online marketplace'),
                subtitle: Text(term),
                trailing: const CloseButton(),
              ),
              Expanded(
                child: items.isEmpty
                    ? Center(child: Text(zh ? '当前账号未返回匹配项' : 'No matches returned for this account'))
                    : ListView.builder(
                        itemCount: items.length,
                        itemBuilder: (_, i) {
                          final row = items[i];
                          return ListTile(
                            title: Text(row['interface']?['displayName'] ?? row['name']),
                            subtitle: Text(row['interface']?['shortDescription'] ?? row['market'] ?? ''),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => Navigator.pop(ctx, row),
                          );
                        },
                      ),
              ),
              if (next != null)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, <String, dynamic>{'next': next}),
                  child: Text(zh ? '下一页' : 'Next page'),
                ),
            ],
          ),
        ),
      ),
    );
    if (selected == null || !current || generation != started) return;
    if (selected['next'] != null) return searchOnline(name: term, cursor: selected['next'] as String);
    await detail(selected, false);
  }

  Future<void> browseOfficial([RowData? entry]) async {
    if (!current || busy) return;
    final l = context.l10n;
    final note = zh
        ? '公开目录仅供浏览。登录 Codex 并刷新市场后，可安装当前账号获准使用的插件。'
        : 'Public preview only. Sign in to Codex and refresh the marketplace to install eligible plugins.';
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final RowData listing = entry != null
          ? {'revision': codexPublicRevision, 'plugins': []}
          : await call('officialCatalog')
                .timeout(const Duration(seconds: 6))
                .catchError(
                  (Object _) => <String, dynamic>{
                    'revision': codexPublicRevision,
                    'plugins': [
                      for (final e in codexPublicIndex.entries) {'name': e.key, 'category': e.value},
                    ],
                  },
                );
      if (!mounted || !current) return;
      final plugins = (listing['plugins'] as List).whereType<RowData>().toList();
      var filter = '';
      final selected =
          entry ??
          await showDialog<RowData>(
            context: context,
            builder: (ctx) => Dialog(
              child: SizedBox(
                width: 600,
                height: 620,
                child: StatefulBuilder(
                  builder: (ctx, redraw) {
                    final shown = plugins
                        .where((p) => "${p['name']} ${p['category']}".toLowerCase().contains(filter))
                        .toList();
                    return Column(
                      children: [
                        ListTile(
                          title: const Text('Codex official · GitHub'),
                          subtitle: Text(note),
                          trailing: CloseButton(onPressed: () => Navigator.pop(ctx)),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: TextField(
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: l.activityVerbSearch,
                            ),
                            onChanged: (v) => redraw(() => filter = v.trim().toLowerCase()),
                          ),
                        ),
                        Expanded(
                          child: ListView.builder(
                            itemCount: shown.length,
                            itemBuilder: (ctx, i) => ListTile(
                              title: Text(shown[i]['name']),
                              subtitle: Text(shown[i]['category'] ?? ''),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => Navigator.pop(ctx, shown[i]),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          );
      if (selected == null || !current) return;
      final meta = await call('officialCatalog', {'name': selected['name'], 'revision': listing['revision']})
          .timeout(const Duration(seconds: 6))
          .catchError((Object _) => <String, dynamic>{'description': zh ? '当前显示离线索引。' : 'Offline index.'});
      if (!mounted || !current) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(meta['displayName'] ?? selected['name']),
          content: SingleChildScrollView(
            child: SelectableText(
              [
                meta['description'],
                meta['developer'],
                meta['version'],
                selected['category'],
                "github.com/openai/plugins · ${listing['revision']}",
                note,
              ].whereType<String>().join('\n\n'),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.commonDone))],
        ),
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> add(String kind) async {
    final l = context.l10n;
    try {
      if (kind == 'official' || kind == 'github') return await github(kind == 'official');
      if (kind == 'host') {
        _pickHost(context);
        return;
      }
      if (kind == 'settings') {
        await Navigator.push(context, AgentSettingsPage.route('codex'));
        if (current) {
          // Codex sign-in may have changed while settings were open.
          pages.clear();
          indexRows();
          await load();
        }
        return;
      }
      if (kind == 'project') {
        final value = await codexText(context, l.agentScopeProject, initial: cwd ?? '');
        if (value == null || !current || busy) return;
        setState(() {
          cwd = value.trim().isEmpty ? null : value.trim();
          pages.clear();
          indexRows();
          market = null;
          category = null;
          refreshed = null;
        });
        return await load();
      }
      if (kind == 'openai') {
        return await browseOfficial();
      }
      if (kind == 'source') {
        final value = await codexText(context, 'GitHub · HTTPS · ${l.chatFolder}', initial: '');
        if (value == null || value.trim().isEmpty) return;
        return await change('addSource', {'source': value.trim()}, l.commonAdd, value);
      }
      if (kind == 'compose') {
        final value = await Navigator.push<RowData>(
          context,
          MaterialPageRoute(
            builder: (_) => CodexEditor(skills: codexRows(data, 2, ''), read: read),
          ),
        );
        if (value != null && current) {
          await change(
            'compose',
            value,
            l.commonCreate,
            "${value['name']}\n${(value['files'] as Map).keys.join('\n')}\n${value['files']['.mcp.json'] ?? ''}",
          );
        }
        return;
      }
      final files = await pickCodexFiles(kind == 'zip');
      if (files == null || !current) return;
      if (files.containsKey('SKILL.md')) return await skillImport(files);
      final manifest = jsonDecode(files['.codex-plugin/plugin.json'] ?? files['plugin.json']!);
      await change(
        'compose',
        {'files': files, 'name': manifest['name']},
        l.commonAdd,
        "${manifest['name']}\n${files.keys.join('\n')}",
      );
    } catch (e) {
      if (current) setState(() => error = reason(e));
    }
  }

  Future<void> detail(RowData row, bool skill) async {
    final l = context.l10n;
    try {
      final name = row['name'] as String;
      if (skill) {
        final original = await read(row['path']);
        if (!mounted || !current) return;
        final text = await codexText(
          context,
          '$name · ${l.commonCopy}',
          initial: original['SKILL.md'],
          multiline: true,
        );
        if (text == null || !mounted || !current) return;
        final copy = await codexText(context, l.agentEndpointName, initial: '${name.split(':').last}-copy');
        if (copy == null || !current) return;
        if (!RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(copy)) throw FormatException(l.agentEndpointName);
        return await skillImport({
          ...original,
          'SKILL.md': text.replaceFirst(RegExp(r'^name:.*$', multiLine: true), 'name: $copy'),
        }, origin: name);
      }
      final d =
          (await call('details', {
                'plugin': row['id'],
                'localMarket': row['localMarket'] == true,
                'remotePluginId': ?row['remotePluginId'],
              }))['plugin']
              as Map;
      if (!mounted || !current) return;
      final components = codexComponents(d);
      final desc = [
        row['interface']?['displayName'],
        d['description'] ?? row['interface']?['longDescription'] ?? row['interface']?['shortDescription'],
        row['interface']?['developerName'],
        row['interface']?['category'],
        row['market'],
        row['source']?['path'],
        row['availability'],
        row['version'] ?? row['localVersion'],
        row['installPolicy'],
        row['authPolicy'],
        row['disabledReason'],
        ...components,
      ].whereType<String>().join('\n');
      final authoritative = d['summary'] is Map ? d['summary'] as Map : row;
      final installed = authoritative['installed'] == true;
      final title = installed ? l.hubPluginUninstall : l.commonInstall;
      if (authoritative['installPolicy'] == 'NOT_AVAILABLE' ||
          (!installed && authoritative['availability'] != 'AVAILABLE')) {
        await confirm(name, desc);
        return;
      }
      await change(
        installed ? 'uninstall' : 'install',
        {'plugin': row['id'], 'localMarket': row['localMarket'] == true, 'remotePluginId': ?row['remotePluginId']},
        '$title · $name',
        desc,
      );
    } catch (e) {
      if (current) setState(() => error = reason(e));
    }
  }

  Widget tile(RowData row, bool skill) {
    final l = context.l10n;
    final installed = skill || row['installed'] == true;
    final name = row['name'] as String;
    final origin = skill ? row['pluginId'] ?? row['scope'] : row['market'];
    final description = skill ? row['description'] : row['interface']?['shortDescription'];
    final system = skill && row['scope'] == 'system';
    final preview = row['preview'] == true;
    final snapshot = row['snapshot'] == true;
    return ListTile(
      leading: CircleAvatar(child: Icon(skill ? Icons.auto_awesome_outlined : AppIcons.plugin)),
      title: Text(skill ? name : row['interface']?['displayName'] ?? name),
      subtitle: Text(
        [
          origin,
          if (!skill) row['interface']?['category'],
          row['localVersion'] ?? row['version'],
          if (preview) zh ? '公开预览' : 'Public preview',
          if (snapshot) zh ? '本地记录，待核对' : 'Local record, unverified',
          if (installed && row['enabled'] == false) l.pluginsOffValue,
          description,
        ].whereType<String>().join(' · '),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: busy || snapshot
          ? null
          : preview
          ? () => browseOfficial({...row, 'category': row['interface']['category']})
          : () => detail(row, skill),
      trailing: preview
          ? (data['accountType'] == 'chatgpt'
                ? IconButton(
                    tooltip: zh ? '查询在线插件' : 'Find online',
                    icon: const Icon(Icons.manage_search),
                    onPressed: busy || onlineSearching ? null : () => searchOnline(name: name),
                  )
                : const Icon(Icons.info_outline))
          : snapshot
          ? const Icon(Icons.storage_outlined)
          : system
          ? const Icon(Icons.lock_outline)
          : !installed
          ? IconButton(
              tooltip: l.commonInstall,
              icon: const Icon(Icons.add_circle_outline),
              onPressed: busy ? null : () => detail(row, false),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Switch.adaptive(
                  value: row['enabled'] == true,
                  onChanged: busy
                      ? null
                      : (value) => change(
                          skill ? 'skill' : 'toggle',
                          {if (skill) 'path': row['path'] else 'plugin': row['id'], 'enabled': value},
                          name,
                          value ? l.pluginsOnValue : l.pluginsOffValue,
                        ),
                ),
                if (!skill &&
                    row['enabled'] == true &&
                    row['availability'] == 'AVAILABLE' &&
                    row['installPolicy'] != 'NOT_AVAILABLE')
                  IconButton(
                    icon: const Icon(Icons.system_update_alt),
                    tooltip: l.commonUpdate,
                    onPressed: busy ? null : () => updates([row]),
                  ),
                if (skill &&
                    row['pluginId'] == null &&
                    row['path'].toString().replaceAll('\\', '/').contains('/.agents/skills/'))
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline),
                    tooltip: l.commonDelete,
                    onPressed: busy
                        ? null
                        : () => change(
                            'deleteSkill',
                            {'path': row['path'], 'confirmed': true},
                            l.commonDelete,
                            "${row['path']}\n${zh ? '其他 Agent 也可能使用这个技能。' : 'Other agents may use this skill.'}",
                          ),
                  ),
              ],
            ),
    );
  }

  Widget results(int tab) {
    final l = context.l10n;
    final items = codexRows(data, tab, query)
        .where(
          (p) =>
              tab == 2 ||
              ((market == null || p['market'] == market) &&
                  (category == null || p['interface']?['category'] == category)),
        )
        .toList();
    final section = ['market', 'installed', 'skills'][tab];
    final failed = failures[section];
    final showOnline = tab == 0 && (data['marketStatus'] != null || failed != null);
    return RefreshIndicator(
      onRefresh: () async {
        // The pull indicator should not cover results throughout a slow network read.
        unawaited(load(refresh: true));
      },
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: (items.isEmpty ? 1 : items.length) + (failed == null ? 0 : 1) + (showOnline ? 1 : 0),
        itemBuilder: (_, i) {
          if (showOnline) {
            if (i == 0) {
              final status = data['marketStatus'];
              final caption = switch (status) {
                'online-empty' =>
                  zh
                      ? '已登录，但 Codex 在线目录未返回插件。可尝试在线搜索。'
                      : 'Signed in, but the online catalog returned no plugins. Try online search.',
                'login-required' => zh ? '使用 ChatGPT 账号登录后可查询在线市场' : 'Sign in with ChatGPT to browse online plugins',
                'unknown' => zh ? '未能确认在线目录和登录状态' : 'Could not confirm online catalog or sign-in',
                _ => null,
              };
              return ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: Text(zh ? '官方在线市场' : 'Online marketplace'),
                subtitle: caption == null ? null : Text(caption),
                trailing: TextButton(
                  onPressed: busy || onlineSearching || data['target'] == null ? null : () => searchOnline(),
                  child: Text(onlineSearching ? (zh ? '搜索中' : 'Searching') : (zh ? '在线搜索' : 'Search')),
                ),
              );
            }
            i--;
          }
          if (failed != null && i == 0) {
            return ListTile(
              title: Text(zh ? '原生清单未刷新，保留可用内容' : 'Showing available entries', maxLines: 2),
              subtitle: Text(failed, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: TextButton(onPressed: busy ? null : () => load(refresh: true), child: Text(l.commonRetry)),
            );
          }
          if (failed != null) i--;
          return items.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(32),
                  child: Center(
                    child: loading.contains(section)
                        ? const CircularProgressIndicator()
                        : Text(failed == null ? l.pluginsNoSearchResults(query) : ''),
                  ),
                )
              : tile(items[i], tab == 2);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;

    final active = ref.watch(
      agentChatProvider.select((v) => v.backendId == 'codex' && v.session != null && v.cwd == cwd),
    );

    final sources = (data['sources'] as List? ?? []).whereType<String>().toSet();
    return DefaultTabController(
      length: 4,
      initialIndex: widget.tab,
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Codex'),
              Text(
                [widget.label, ?cwd].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
          actions: [
            if (candidates.isNotEmpty)
              IconButton(
                icon: Badge.count(count: candidates.length, child: const Icon(Icons.system_update_alt)),
                tooltip: l.commonUpdate,
                onPressed: busy ? null : () => updates(candidates),
              ),
            IconButton(
              icon: Icon(loading.contains('market') ? Icons.cloud_download_outlined : Icons.refresh),
              tooltip: loading.contains('market') ? (zh ? '正在加载在线市场' : 'Loading online catalog') : l.pluginsRefresh,
              onPressed: busy || loading.isNotEmpty ? null : () => load(refresh: true),
            ),
            PopupMenuButton<String>(
              enabled: !busy,
              onSelected: add,
              icon: const Icon(Icons.add),
              itemBuilder: (_) => [
                for (final e in {
                  'host': l.remoteSwitchHost,
                  'settings': 'Codex · ${l.commonSettings}',
                  if (!sources.any(_official)) 'openai': 'Codex official · ${l.pluginsMarketTitle}',
                  'official': 'OpenAI · Skills',
                  'github': 'GitHub · Skills',
                  'source': 'GitHub · ${l.pluginsSource}',
                  'project': l.agentScopeProject,
                  'folder': l.chatFolder,
                  'zip': 'ZIP',
                  'compose': l.commonCreate,
                }.entries)
                  PopupMenuItem(value: e.key, child: Text(e.value)),
              ],
            ),
          ],
          bottom: TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              for (final title in [l.pluginsMarketTitle, l.commonInstalled, l.agentContextSkills, l.pluginsSource])
                Tab(text: title),
            ],
          ),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Column(
              children: [
                if (busy || loading.any((key) => key != 'market')) const LinearProgressIndicator(),
                if (progress != null) Text(progress!),
                if (error != null)
                  ListTile(
                    title: Text(error!, maxLines: 3),
                    trailing: TextButton(onPressed: load, child: Text(l.commonRetry)),
                  ),
                if ((data['errors'] as List? ?? []).isNotEmpty)
                  Text((data['errors'] as List).join('\n'), maxLines: 2, overflow: TextOverflow.ellipsis),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    onChanged: (v) {
                      debounce?.cancel();
                      debounce = Timer(const Duration(milliseconds: 110), () {
                        if (mounted) setState(() => query = v);
                      });
                    },
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: [l.activityVerbSearch, ?market, ?category].join(' · '),
                      suffixIcon: PopupMenuButton<String>(
                        icon: const Icon(Icons.filter_list),
                        onSelected: (v) => setState(() {
                          if (v.isEmpty) {
                            market = null;
                            category = null;
                          } else if (v.startsWith('c:')) {
                            category = category == v.substring(2) ? null : v.substring(2);
                          } else {
                            market = market == v.substring(2) ? null : v.substring(2);
                          }
                        }),
                        itemBuilder: (_) => [
                          PopupMenuItem(value: '', child: Text(l.pluginsMarketTitle)),
                          for (final s in sources)
                            CheckedPopupMenuItem(value: 's:$s', checked: s == market, child: Text(s)),
                          if (categories.isNotEmpty) const PopupMenuDivider(),
                          for (final c in categories)
                            CheckedPopupMenuItem(value: 'c:$c', checked: c == category, child: Text(c)),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      for (int i = 0; i < 3; i++) results(i),
                      ListView(
                        children: [
                          if (!sources.any(_official))
                            ListTile(
                              leading: const Icon(Icons.visibility_outlined),
                              title: const Text('Codex official'),
                              subtitle: const Text('github.com/openai/plugins'),
                              onTap: busy ? null : () => add('openai'),
                            ),
                          for (final s in sources)
                            ListTile(
                              title: Text(s),
                              subtitle: Text((installedNames[s] ?? []).join(', ')),
                              trailing: _official(s)
                                  ? const Icon(Icons.verified_outlined)
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          icon: const Icon(Icons.sync),
                                          tooltip: l.commonUpdate,
                                          onPressed: busy
                                              ? null
                                              : () => change('refreshSource', {'name': s}, l.commonUpdate, s),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.remove_circle_outline),
                                          tooltip: l.commonDelete,
                                          onPressed: busy
                                              ? null
                                              : () => change(
                                                  'removeSource',
                                                  {'name': s},
                                                  l.commonDelete,
                                                  "$s\n${l.commonInstalled} · ${(installedNames[s] ?? []).join(', ')}",
                                                ),
                                        ),
                                      ],
                                    ),
                            ),
                          ListTile(
                            leading: const Icon(Icons.add),
                            title: Text(l.commonAdd),
                            onTap: busy ? null : () => add('source'),
                          ),
                          if (active) const AgentInventoryCard(backendId: 'codex'),
                          if (data['version'] != null)
                            ListTile(
                              title: Text(data['version']),
                              subtitle: refreshed == null
                                  ? null
                                  : Text('${l.pluginsRefresh} · ${TimeOfDay.fromDateTime(refreshed!).format(context)}'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
