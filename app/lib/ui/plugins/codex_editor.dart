import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

const _limit = 2 * 1024 * 1024;

Map<String, dynamic> codexFiles(Map<String, dynamic> files) {
  if (files.isEmpty || files.length > 256) throw const FormatException();
  for (final key in files.keys) {
    if (key.contains('\\') || key.contains(':') || key.split('/').any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const FormatException();
    }
  }
  var data = files;
  while (!data.containsKey('SKILL.md') &&
      !data.containsKey('plugin.json') &&
      !data.containsKey('.codex-plugin/plugin.json')) {
    final roots = data.keys.map((k) => k.split('/').first).toSet();
    if (roots.length != 1 || data.keys.any((k) => !k.contains('/'))) throw const FormatException();
    data = {for (final e in data.entries) e.key.substring(roots.single.length + 1): e.value};
  }
  return data;
}

Future<Map<String, dynamic>?> pickCodexFiles(bool zip) async {
  final result = <String, dynamic>{};
  var size = 0;
  void put(String name, List<int> bytes) {
    size += bytes.length;
    if (size > _limit || result.length >= 256 || result.containsKey(name)) throw const FormatException();
    result[name] = RegExp(r'\.(png|jpeg|jpg|webp|gif|ico)$', caseSensitive: false).hasMatch(name)
        ? {'base64': base64Encode(bytes)}
        : utf8.decode(bytes);
  }

  if (zip) {
    final path = (await FilePicker.pickFiles()).firstOrNull?.path;
    if (path == null) return null;
    final file = File(path);
    if (await file.length() > _limit) throw const FormatException();
    final archive = ZipDecoder().decodeBytes(await file.readAsBytes());
    for (final e in archive) {
      if (e.isSymbolicLink || e.size + size > _limit) throw const FormatException();
      if (e.isFile) put(e.name, e.content);
    }
  } else {
    final root = await FilePicker.getDirectoryPath();
    if (root == null) return null;
    await for (final item in Directory(root).list(recursive: true, followLinks: false)) {
      if (item is Link) throw const FormatException();
      if (item is File) {
        if (await item.length() + size > _limit) throw const FormatException();
        put(item.path.substring(root.length + 1).replaceAll(Platform.pathSeparator, '/'), await item.readAsBytes());
      }
    }
  }
  return codexFiles(result);
}

Future<String?> codexText(BuildContext context, String title, {String initial = '', bool multiline = false}) async {
  var value = initial;
  final l = context.l10n;
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 520,
        child: TextFormField(
          initialValue: initial,
          autofocus: true,
          minLines: multiline ? 8 : 1,
          maxLines: multiline ? 16 : 1,
          onChanged: (text) => value = text,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.commonCancel)),
        FilledButton(onPressed: () => Navigator.pop(ctx, value), child: Text(l.commonConfirm)),
      ],
    ),
  );
}

String codexMcpConfig(String name, String address) {
  final uri = Uri.tryParse(address);
  if (!RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(name) ||
      uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const FormatException('MCP · name / HTTPS URL');
  }
  return jsonEncode({
    'mcpServers': {
      name: {'url': uri.toString()},
    },
  });
}

class CodexEditor extends StatefulWidget {
  const CodexEditor({super.key, required this.skills, required this.read});
  final List<Map<String, dynamic>> skills;
  final Future<Map<String, dynamic>> Function(String) read;
  @override
  State<CodexEditor> createState() => _Editor();
}

class _Editor extends State<CodexEditor> {
  final selected = <String>{};
  final edited = <String, Map<String, dynamic>>{};
  String mcpName = '', mcpUrl = '';
  Future<void> edit(String path) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final original = edited[path] ?? await widget.read(path);
      if (!mounted) return;
      final choices = original.keys
          .where(
            (k) =>
                original[k] is String &&
                (k == 'SKILL.md' || k.startsWith('scripts/') || k.startsWith('references/') || k.startsWith('agents/')),
          )
          .toList();
      final file = choices.length == 1
          ? choices.single
          : await showDialog<String>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: Text(context.l10n.commonCopy),
                children: [
                  for (final key in choices)
                    SimpleDialogOption(onPressed: () => Navigator.pop(ctx, key), child: Text(key)),
                ],
              ),
            );
      if (file == null || !mounted) return;
      final value = await codexText(
        context,
        '$file · ${context.l10n.commonCopy}',
        initial: original[file],
        multiline: true,
      );
      if (value != null && mounted) {
        setState(() {
          edited[path] = {...original, file: value};
          selected.add(path);
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String name = '', description = '';
  bool busy = false;
  String? error;
  Future<void> save() async {
    setState(() => busy = true);
    try {
      final files = <String, dynamic>{};
      for (final item in widget.skills.where((e) => selected.contains(e['path']))) {
        final folder = 'skills/${item['name'].toString().split(':').last}';
        if (files.containsKey('$folder/SKILL.md')) throw FormatException(folder);
        final copy = edited[item['path']] ?? await widget.read(item['path']);
        for (final entry in copy.entries) {
          files['$folder/${entry.key}'] = entry.value;
        }
      }
      if (mcpName.isNotEmpty || mcpUrl.isNotEmpty) {
        files['.mcp.json'] = codexMcpConfig(mcpName, mcpUrl);
        files['.codex-plugin/plugin.json'] = jsonEncode({'mcpServers': './.mcp.json'});
      }
      if (mounted) Navigator.pop(context, {'name': name, 'description': description, 'files': files});
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text('Codex · ${l.commonCreate}')),
      body: ListView(
        padding: const EdgeInsets.all(18),
        children: [
          TextField(
            decoration: InputDecoration(labelText: l.agentEndpointName, hintText: 'my-tools'),
            onChanged: (v) => setState(() => name = v.trim()),
          ),
          TextField(
            decoration: InputDecoration(labelText: l.featuresPresetDescription),
            onChanged: (v) => description = v,
          ),
          ExpansionTile(
            title: const Text('MCP · HTTPS'),
            children: [
              TextField(
                enabled: !busy,
                decoration: InputDecoration(labelText: l.agentEndpointName, hintText: 'my-server'),
                onChanged: (v) => setState(() => mcpName = v.trim()),
              ),
              TextField(
                enabled: !busy,
                decoration: const InputDecoration(labelText: 'URL', hintText: 'https://example.com/mcp'),
                onChanged: (v) => setState(() => mcpUrl = v.trim()),
              ),
            ],
          ),
          if (error != null) Text(error!),
          if (busy) const LinearProgressIndicator(),
          for (final s in widget.skills)
            CheckboxListTile(
              secondary: IconButton(
                tooltip: l.commonCopy,
                icon: Icon(edited.containsKey(s['path']) ? Icons.edit : Icons.edit_outlined),
                onPressed: busy ? null : () => edit(s['path']),
              ),
              title: Text(s['name']),
              subtitle: Text(s['pluginId'] ?? s['scope'] ?? ''),
              value: selected.contains(s['path']),
              onChanged: busy
                  ? null
                  : (v) => setState(() {
                      if (v == true) {
                        selected.add(s['path']);
                      } else {
                        selected.remove(s['path']);
                      }
                    }),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(
            onPressed:
                busy || (selected.isEmpty && mcpUrl.isEmpty) || !RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(name)
                ? null
                : save,
            child: Text(l.commonCreate),
          ),
        ),
      ),
    );
  }
}
