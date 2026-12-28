// Disposable Android emulator only. No user login, model calls or test keys.
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../runtime/runtime_bridge.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('Codex integration probe'))),
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_run()));
}

Future<void> _run() async {
  final timer = Stopwatch()..start();
  void log(String message) => debugPrint('[codex-check] ${timer.elapsedMilliseconds}ms $message');
  var step = 'engine';
  try {
    final runtime = RuntimeBridge();
    var status = await runtime.status();
    if (status.installedVersion != status.bundledVersion) await runtime.install();
    await runtime.start();
    do {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      status = await runtime.status();
      if (status.phase == RuntimePhase.error || timer.elapsed.inMinutes >= 4) throw StateError('engine');
    } while (!status.isRunning);
    log('engine running');
    final client = await DshClient.connect(baseUri: Uri.parse(status.baseUrl!), token: status.token);
    final channel = client.openAgentChannel();
    try {
      step = 'install CLI';
      final install = await channel.installBackend('codex');
      if (!install.ok) throw StateError('CLI installation');
      log('CLI installed');
      step = 'snapshot';
      Future<Map<String, dynamic>> section(String name) async {
        final watch = Stopwatch()..start();
        final response = await channel.codexExtensions('list', {'section': name}).timeout(const Duration(seconds: 20));
        if (response['section'] != name || response['target'] == null) throw StateError('section');
        log('$name ${watch.elapsedMilliseconds}ms');
        return response;
      }

      final target = (await section('snapshot'))['target'];
      step = 'catalog';
      await Future.wait(['skills', 'installed', 'localMarket', 'market'].map(section));
      step = 'compose';
      final result = await channel.codexExtensions('compose', {
        'target': target,
        'name': 'codex-probe',
        'files': {'skills/hello/SKILL.md': '---\nname: hello\ndescription: Test entry\n---\nHello'},
      });
      final plugin = result['plugin'];
      final args = {'target': target, 'plugin': plugin, 'localMarket': true};
      step = 'install plugin';
      await channel.codexExtensions('install', args);
      step = 'discovery';
      final rows = await Future.wait(['installed', 'skills', 'localMarket', 'market'].map(section));
      if (!(rows[0]['plugins'] as List).any((p) => p['id'] == plugin && p['enabled'] == true) ||
          !(rows[1]['skills'] as List).any((s) => s['name'] == 'codex-probe:hello')) {
        throw StateError('discovery');
      }
      step = 'uninstall';
      await channel.codexExtensions('uninstall', args);
      if (((await section('installed'))['plugins'] as List).any((p) => p['id'] == plugin)) throw StateError('remove');
      log('PASS');
    } finally {
      await channel.dispose();
      await client.close();
    }
  } catch (e) {
    final code = e is DshRemoteException ? e.code : e.runtimeType.toString();
    log('FAIL $step $code');
  }
}
