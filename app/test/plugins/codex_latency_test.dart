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
    final pending = Completer<void>();
    carrier.handlers[agentBackendsCallEndpoint] = (args) async {
      final req = args['request'] as Map;
      if (req['action'] == 'searchMarket') {
        searches++;
        expect(req['query'], 'extra');
        if (searches == 1 || searches == 4) {
          if (searches == 4) await pending.future;
          expect(req['cursor'], isNull);
        } else {
          expect(req['cursor'], 'page-two');
          if (searches == 2) throw DshRemoteException('agent-backends/codex-timeout', 'timeout');
        }
        return {
          'ok': true,
          'result': {
            'nextCursor': 'page-two',
            'plugins': [
              if (searches == 3)
                {'name': 'More online', 'id': 'more@demo', 'remotePluginId': 'plugins~Plugin_more', 'market': 'demo'},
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
    await tester.pump();
    expect(searches, 0);
    expect(tester.widget<FilledButton>(find.byType(FilledButton).last).onPressed, isNotNull);
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(find.text('Extra online'), findsOneWidget);
    expect(searches, 1);
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(find.text('Extra online'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(searches, 3);
    expect(find.text('Extra online'), findsOneWidget);
    expect(find.text('More online'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'extra');
    await tester.pump(const Duration(milliseconds: 150));
    expect(searches, 3);
    await tester.tap(find.text('在线搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(searches, 4);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('Extra online'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets('a local catalog error retries alone while online discovery is pending', (tester) async {
    usePhoneView(tester);
    final carrier = FakePluginCarrier();
    final client = DshClient.withCarrier(carrier);
    addTearDown(client.close);
    final slow = Completer<void>();
    final calls = <String>[];
    final offline = <String?>[];
    carrier.handlers[agentBackendsCallEndpoint] = (args) async {
      final req = args['request'] as Map;
      if (req['action'] == 'officialCatalog') {
        offline.add(req['name'] as String?);
        throw DshRemoteException('agent-backends/codex-timeout', 'offline');
      }
      final section = req['section'] as String;
      calls.add(section);
      if (section == 'market') await slow.future;
      if (section == 'localMarket' && req['refresh'] == false) {
        throw DshRemoteException('agent-backends/codex-timeout', 'timeout');
      }
      return {
        'ok': true,
        'result': {
          'section': section,
          'target': 'phone',
          'sources': ['demo'],
          'plugins': [
            if (section == 'market' || section == 'localMarket')
              {'id': '$section@demo', 'name': section, 'market': 'demo'},
          ],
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
    expect(find.text('在线搜索'), findsOneWidget);
    expect(calls.length, 5);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls.skip(5), ['localMarket']);
    expect(find.text('localMarket'), findsOneWidget);
    slow.complete();
    await tester.pumpAndSettle();
    expect(find.text('market'), findsOneWidget);
    expect(find.text('localMarket'), findsOneWidget);
    await tester.tap(find.byType(Tab).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Codex official'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.enterText(find.byType(TextFormField), 'LiNeAr');
    await tester.pump();
    expect(find.text('gmail'), findsNothing);
    await tester.tap(find.text('linear'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(offline, [null, 'linear']);
    expect(find.textContaining('当前显示离线索引。'), findsOneWidget);
    expect(find.text('安装'), findsNothing);
    expect(calls.length, 6);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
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

      await tester.tap(find.byIcon(Icons.filter_list));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<(bool, String)>, 'demo'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.clear), findsOneWidget);
      await tab(1);
      expect(find.byIcon(Icons.clear), findsNothing);
      expect(find.text('tools'), findsWidgets);
      await tab(2);
      expect(find.text('entry-0'), findsWidgets);
      await tester.enterText(find.byType(TextField).first, 'entry-349');
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('entry-349'), findsWidgets);
      expect(find.text('entry-0'), findsNothing);
      await tab(1);
      expect(find.text('tools'), findsWidgets);
      await tab(2);
      expect(find.text('entry-349'), findsWidgets);
      expect(find.text('entry-0'), findsNothing);
      await tester.tap(find.byIcon(Icons.clear).first);
      await tester.pump(const Duration(milliseconds: 150));
      expect(calls.length, 5);
      await tester.pump(const Duration(seconds: 19));
      await tester.pump();
      await tab(0);
      expect(find.byIcon(Icons.clear), findsOneWidget);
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
