import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';

const _limit = 2 * 1024 * 1024;

Map<String, String> codexFiles(Map<String, String> files) {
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

Future<Map<String, String>?> pickCodexFiles(bool zip) async {
  final result = <String, String>{};
  var size = 0;
  void put(String name, List<int> bytes) {
    size += bytes.length;
    if (size > _limit || result.length >= 256 || result.containsKey(name)) throw const FormatException();
    result[name] = utf8.decode(bytes);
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

class CodexEditor extends StatefulWidget {
  const CodexEditor({super.key, required this.skills, required this.read});
  final List<Map<String, dynamic>> skills;
  final Future<String> Function(String) read;
  @override
  State<CodexEditor> createState() => _Editor();
}

class _Editor extends State<CodexEditor> {
  final selected = <String>{};
  String name = '', description = '';
  bool busy = false;
  String? error;
  Future<void> save() async {
    setState(() => busy = true);
    try {
      final files = <String, String>{};
      for (final item in widget.skills.where((e) => selected.contains(e['path']))) {
        final key = 'skills/${item['name'].toString().split(':').last}/SKILL.md';
        if (files.containsKey(key)) throw FormatException(key);
        files[key] = await widget.read(item['path']);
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
          if (error != null) Text(error!),
          if (busy) const LinearProgressIndicator(),
          for (final s in widget.skills)
            CheckboxListTile(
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
            onPressed: busy || selected.isEmpty || !RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(name) ? null : save,
            child: Text(l.commonCreate),
          ),
        ),
      ),
    );
  }
}
