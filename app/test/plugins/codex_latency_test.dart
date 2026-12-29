import 'dart:async';

import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/plugins/codex_extensions_page.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart';
import 'support/fake_plugin_host.dart';

void main() {
  testWidgets('signed-in empty directory explains the state and searches real online entries', (tester) async {
    usePhoneView(tester);
    final carrier = FakePluginCarrier();
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    var searches = 0;
    carrier.handlers[agentBackendsCallEndpoint] = (args) async {
      final req = args['request'] as Map;
      if (req['action'] == 'searchMarket') {
        searches++;
        expect(req['query'], 'extra');
        return {
          'ok': true,
          'result': {
            'plugins': [
              {
                'name': 'Extra online',
                'id': 'extra@openai-curated-remote',
                'remotePluginId': 'plugins~Plugin_extra',
                'market': 'openai-curated-remote',
                'localMarket': false,
              },
            ],
          },
        };
      }
      final section = req['section'] as String;
      return {
        'ok': true,
        'result': {
          'section': section,
          'target': 'phone',
          'plugins': [],
          'skills': [],
          'sources': [],
          if (section == 'market') ...{'marketStatus': 'online-empty', 'accountType': 'chatgpt'},
        },
      };
    };
    await tester.pumpWidget(
      testApp(
        const CodexExtensionsPage(),
        overrides: [
          ...pluginOverrides(fakeHost(client, kind: HostKind.local)),
          agentBackendsConnectionProvider.overrideWithValue(fakeHost(client, kind: HostKind.local)),
          activeAgentBackendProvider.overrideWithValue(null),
          agentNewChatCwdProvider.overrideWithValue(null),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('在线目录未返回插件'), findsOneWidget);
    await tester.tap(find.text('在线搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'extra');
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(find.text('Extra online'), findsOneWidget);
    expect(searches, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  for (final mode in Brightness.values) {
    testWidgets('slow market, tab switching, search, timeout and recovery in $mode', (tester) async {
      usePhoneView(tester);
      final carrier = FakePluginCarrier();
      final client = DshClient.withCarrier(carrier);
      addTearDown(client.close);
      final slow = Completer<void>();
      var attempts = 0;
      final calls = <String>[];
      carrier.handlers[agentBackendsCallEndpoint] = (args) async {
        final req = args['request'] as Map;
        final section = req['section'] as String;
        calls.add(section);
        if (section == 'market' && ++attempts == 1) await slow.future;
        return {
          'ok': true,
          'result': {
            'section': section,
            'target': 'phone',
            'version': 'codex/0.177.4',
            'sources': ['demo'],
            'plugins': [
              if (section == 'installed' || section == 'localMarket')
                {'id': 'tools@demo', 'name': 'tools', 'market': 'demo', 'installed': true, 'enabled': true},
              if (section == 'market')
                {'id': 'restored@demo', 'name': 'restored', 'market': 'demo', 'installed': false},
            ],
            'skills': [
              if (section == 'skills')
                for (var i = 0; i < 350; i++)
                  {'name': 'entry-$i', 'enabled': true, 'scope': 'user', 'path': '/demo/$i/SKILL.md'},
            ],
          },
        };
      };
      await tester.pumpWidget(
        testApp(
          const CodexExtensionsPage(),
          brightness: mode,
          overrides: [
            ...pluginOverrides(fakeHost(client, kind: HostKind.local)),
            agentBackendsConnectionProvider.overrideWithValue(fakeHost(client, kind: HostKind.local)),
            activeAgentBackendProvider.overrideWithValue(null),
            agentNewChatCwdProvider.overrideWithValue(null),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('tools'), findsWidgets);
      Future<void> tab(int index) async {
        await tester.tap(find.byType(Tab).at(index));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pump();
      }

      await tab(1);
      expect(find.text('tools'), findsWidgets);
      await tab(2);
      expect(find.text('entry-0'), findsWidgets);
      await tester.enterText(find.byType(TextField).first, 'entry-349');
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('entry-349'), findsWidgets);
      expect(find.text('entry-0'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pump(const Duration(milliseconds: 150));
      expect(calls.length, 5);
      await tester.pump(const Duration(seconds: 19));
      await tester.pump();
      await tab(0);
      expect(find.textContaining('原生清单未刷新'), findsNothing);
      expect(find.text('tools'), findsWidgets);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.widget<RefreshIndicator>(find.byType(RefreshIndicator).first).onRefresh();
      expect(calls.length, 5);
      await tab(2);
      await tester.pump(const Duration(seconds: 70));
      await tester.pump();
      expect(find.text('entry-0'), findsWidgets);
      await tab(0);
      expect(find.textContaining('原生清单未刷新'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.refresh).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('restored'), findsWidgets);
      expect(find.text('tools'), findsWidgets);
      slow.complete();
      await tester.pump();
      expect(find.text('restored'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
}
