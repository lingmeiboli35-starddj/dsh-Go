import 'dart:async';
import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../../state/agent_settings_state.dart';
import '../theme/app_icons.dart';
import 'codex_editor.dart';

typedef RowData = Map<String, dynamic>;

List<RowData> codexRows(RowData data, int tab, String query) {
  final list = (data[tab == 2 ? 'skills' : 'plugins'] as List? ?? const []).whereType<RowData>();
  final search = query.trim().toLowerCase();
  return list
      .where(
        (p) =>
            (tab != 1 || p['installed'] == true) &&
            [
              p['name'],
              p['market'],
              p['description'],
              p['pluginId'],
              p['keywords'],
              p['interface'],
            ].join(' ').toLowerCase().contains(search),
      )
      .toList();
}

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

class CodexExtensionsPage extends ConsumerWidget {
  const CodexExtensionsPage({super.key, this.tab = 0, this.cwd});
  final int tab;
  final String? cwd;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final host = ref.watch(agentBackendsConnectionProvider);
    if (host == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Codex')),
        body: Center(child: Text(context.l10n.pluginsOperationHostChanged)),
      );
    }
    final project = cwd ?? ref.watch(agentNewChatCwdProvider);
    return _Center(
      key: ValueKey((host.client, project)),
      client: host.client,
      label: host.label,
      tab: tab,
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
  RowData data = {};
  bool busy = false;
  String? error;
  String query = '';
  String? market;
  bool get zh => context.l10n.localeName.startsWith('zh');
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  @override
  void dispose() {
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
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final value = await call('list', {'refresh': refresh});
      if (current) setState(() => data = value);
    } catch (e) {
      if (current) setState(() => error = reason(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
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
      final installed = action == 'install';
      final same =
          chat.backendId == 'codex' &&
          chat.session != null &&
          chat.cwd == cwd &&
          ref.read(agentNewChatCwdProvider) == cwd &&
          chat.session?.key == ref.read(agentChatProvider).session?.key;
      final auth = result['appsNeedingAuth'] as List? ?? [];
      final text = auth.isNotEmpty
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
                        ref.read(agentChatProvider).session?.key != chat.session?.key)
                      return;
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
    if (current && error == null) await load();
  }

  Future<String> read(String path) async => (await call('readSkill', {'path': path}))['text'] as String;
  Future<void> skillImport(RowData files) async {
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
      '$scope · .agents/skills\n${files.keys.join('\n')}\n${files['SKILL.md']}',
    );
  }

  Future<void> add(String kind) async {
    final l = context.l10n;
    try {
      if (kind == 'project') {
        final value = await codexText(context, l.agentScopeProject, initial: cwd ?? '');
        if (value == null || !current || busy) return;
        setState(() {
          cwd = value.trim().isEmpty ? null : value.trim();
          data = {};
          market = null;
        });
        return await load();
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
        if (value != null) {
          await change(
            'compose',
            value,
            l.commonCreate,
            "${value['name']}\n${(value['files'] as Map).keys.join('\n')}",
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
        final text = await codexText(context, '$name · ${l.commonCopy}', initial: original, multiline: true);
        if (text == null || !mounted || !current) return;
        final copy = await codexText(context, l.agentEndpointName, initial: '${name.split(':').last}-copy');
        if (copy == null || !current) return;
        return await skillImport({'SKILL.md': text.replaceFirst(RegExp(r'^name:.*$', multiLine: true), 'name: $copy')});
      }
      final d = (await call('details', {'plugin': row['id']}))['plugin'] as Map;
      if (!mounted || !current) return;
      final components = [
        for (final k in ['skills', 'mcpServers', 'apps', 'hooks'])
          for (final value in d[k] as List? ?? []) '$k · ${value is Map ? value['name'] ?? value['id'] ?? k : value}',
      ];
      final desc = [
        d['description'],
        row['market'],
        row['version'] ?? row['localVersion'],
        row['installPolicy'],
        row['authPolicy'],
        row['disabledReason'],
        ...components,
      ].whereType<String>().join('\n');
      final installed = row['installed'] == true;
      final title = installed ? l.hubPluginUninstall : l.commonInstall;
      if (row['installPolicy'] == 'NOT_AVAILABLE' || (!installed && row['availability'] != 'AVAILABLE')) {
        await confirm(name, desc);
        return;
      }
      await change(installed ? 'uninstall' : 'install', {'plugin': row['id']}, '$title · $name', desc);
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
    return ListTile(
      leading: CircleAvatar(child: Icon(skill ? Icons.auto_awesome_outlined : AppIcons.plugin)),
      title: Text(name),
      subtitle: Text(
        [origin, row['localVersion'] ?? row['version'], description].whereType<String>().join(' · '),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: busy ? null : () => detail(row, skill),
      trailing: system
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
    final items = codexRows(
      data,
      tab,
      query,
    ).where((p) => tab == 2 || market == null || p['market'] == market).toList();
    return RefreshIndicator(
      onRefresh: () => load(refresh: true),
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: items.isEmpty ? 1 : items.length,
        itemBuilder: (_, i) => items.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(32),
                child: Center(child: Text(busy ? '…' : l.pluginsNoSearchResults(query))),
              )
            : tile(items[i], tab == 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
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
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: l.pluginsRefresh,
              onPressed: busy ? null : () => load(refresh: true),
            ),
            PopupMenuButton<String>(
              enabled: !busy,
              onSelected: add,
              icon: const Icon(Icons.add),
              itemBuilder: (_) => [
                for (final e in {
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
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  ListTile(
                    title: Text(error!, maxLines: 3),
                    trailing: TextButton(onPressed: load, child: Text(l.commonRetry)),
                  ),
                for (final e in data['errors'] as List? ?? []) Text('$e', maxLines: 2),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    onChanged: (v) => setState(() => query = v),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: l.activityVerbSearch,
                      suffixIcon: PopupMenuButton<String>(
                        icon: const Icon(Icons.filter_list),
                        onSelected: (v) => setState(() => market = v.isEmpty ? null : v),
                        itemBuilder: (_) => [
                          PopupMenuItem(value: '', child: Text(l.pluginsMarketTitle)),
                          for (final s in sources) PopupMenuItem(value: s, child: Text(s)),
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
                          for (final s in sources)
                            ListTile(
                              title: Text(s),
                              subtitle: Text(
                                codexRows(data, 1, '').where((p) => p['market'] == s).map((p) => p['name']).join(', '),
                              ),
                              trailing: Row(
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
                                        : () => change('removeSource', {'name': s}, l.commonDelete, s),
                                  ),
                                ],
                              ),
                            ),
                          ListTile(
                            leading: const Icon(Icons.add),
                            title: Text(l.commonAdd),
                            onTap: busy ? null : () => add('source'),
                          ),
                          if (data['version'] != null) ListTile(title: Text(data['version'])),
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
