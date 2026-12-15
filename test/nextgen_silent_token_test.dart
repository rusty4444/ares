import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/l10n/app_localizations.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_l10n.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

SavedConnection _connection() => SavedConnection(
  id: 'c1',
  label: 'Home',
  host: '10.0.0.5',
  port: 9119,
  apiKey: '',
  desktopGatewayUrl: 'http://10.0.0.5:9119',
  singleLogin: true,
  signInMethod: 'none',
);

Future<void> _pumpChat(
  WidgetTester tester, {
  required SharedPreferences prefs,
  required SavedConnection conn,
  required NextGenGateway gateway,
  required NgChatController chat,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: nextGenTheme(Brightness.light, NextGenLook.instance),
      builder: (_, child) => NgLocalizationScope(child: child!),
      home: NgScope(
        connManager: ConnectionManager(prefs),
        gateway: gateway,
        connections: [conn],
        switchTo: (_) async {},
        addGateway: () async {},
        signOut: (_) async {},
        reload: () async {},
        signInAgain: () async {},
        child: Scaffold(
          body: NgChatView(
            chat: chat,
            onOpenSidebar: () {},
            onNewChat: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HermesSignInVault.resetForTesting(MemorySignInSecretStore());
  });

  group('NgAssistantItem.isSilent', () {
    test('matches exact literal [SILENT] with optional outer whitespace', () {
      for (final value in const [
        '[SILENT]',
        '[SILENT]\n',
        '\n[SILENT]\r\n',
        '  \t[SILENT]  \n',
      ]) {
        final item = NgAssistantItem('a')..text = value;
        expect(item.isSilent, isTrue, reason: 'should match ${jsonEncode(value)}');
      }
    });

    test('rejects wrong case, partial tokens, and combined content', () {
      for (final value in const [
        '',
        '   ',
        '[silent]',
        '[Silent]',
        'SILENT',
        '[SILENT] nothing new',
        'Checked status.\n\n[SILENT]',
        'Prefix [SILENT] suffix',
        '[SILENT]\n[SILENT]',
        'The token is "[SILENT]".',
      ]) {
        final item = NgAssistantItem('a')..text = value;
        expect(
          item.isSilent,
          isFalse,
          reason: 'should not match ${jsonEncode(value)}',
        );
      }
    });
  });

  group('NgChatView silent turn suppression', () {
    testWidgets('exact [SILENT] and padded [SILENT] collapse into event cards', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final conn = _connection();
      final gateway = NextGenGateway(conn);
      final chat = NgChatController(gateway, sessionId: 'stored');
      chat.debugApplyHistory([
        {'role': 'user', 'content': 'Check status'},
        {'role': 'assistant', 'content': '[SILENT]'},
        {'role': 'user', 'content': 'Check again'},
        {'role': 'assistant', 'content': '  [SILENT]\r\n\n'},
      ]);

      await _pumpChat(
        tester,
        prefs: prefs,
        conn: conn,
        gateway: gateway,
        chat: chat,
      );

      expect(find.byKey(const ValueKey('ng-silent-turn-card')), findsNWidgets(2));
      expect(find.text('No update'), findsNWidgets(2));
      expect(find.textContaining('[SILENT]'), findsNothing);
      expect(find.byTooltip('Copy'), findsNothing);
      expect(find.byTooltip('Read aloud'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      chat.dispose();
      gateway.dispose();
    });

    testWidgets('case mismatch and combined content stay normal assistant bubbles', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final conn = _connection();
      final gateway = NextGenGateway(conn);
      final chat = NgChatController(gateway, sessionId: 'stored');
      chat.debugApplyHistory([
        {'role': 'user', 'content': 'Lowercase'},
        {'role': 'assistant', 'content': '[silent]'},
        {'role': 'user', 'content': 'Combined'},
        {'role': 'assistant', 'content': 'All clear [SILENT]'},
      ]);

      await _pumpChat(
        tester,
        prefs: prefs,
        conn: conn,
        gateway: gateway,
        chat: chat,
      );

      expect(find.byKey(const ValueKey('ng-silent-turn-card')), findsNothing);
      expect(find.text('No update'), findsNothing);
      expect(find.text('[silent]'), findsOneWidget);
      expect(find.text('All clear [SILENT]'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      chat.dispose();
      gateway.dispose();
    });

    testWidgets('silent turn with tools/reasoning collapses and expands cleanly', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final conn = _connection();
      final gateway = NextGenGateway(conn);
      final chat = NgChatController(gateway, sessionId: 'stored');
      chat.debugApplyHistory([
        {
          'role': 'assistant',
          'reasoning': 'Checked feed and saw no new items.',
          'content': '',
          'tool_calls': [
            {
              'id': 'call_1',
              'function': {
                'name': 'check_monitor',
                'arguments': '{"target":"inbox"}',
              },
            },
          ],
        },
        {
          'role': 'tool',
          'tool_call_id': 'call_1',
          'content': '0 new items',
        },
        {'role': 'assistant', 'content': '[SILENT]\n'},
      ]);

      await _pumpChat(
        tester,
        prefs: prefs,
        conn: conn,
        gateway: gateway,
        chat: chat,
      );

      final card = find.byKey(const ValueKey('ng-silent-turn-card'));
      expect(card, findsOneWidget);
      expect(find.text('No update'), findsOneWidget);
      expect(find.textContaining('[SILENT]'), findsNothing);
      expect(find.text('Checked feed and saw no new items.'), findsNothing);
      expect(find.text('check_monitor'), findsNothing);

      await tester.tap(card);
      await tester.pump();

      expect(find.text('Checked feed and saw no new items.'), findsOneWidget);
      expect(find.text('check_monitor'), findsOneWidget);
      expect(find.textContaining('[SILENT]'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      chat.dispose();
      gateway.dispose();
    });

    testWidgets('live streaming collapses [SILENT] and restores if more text arrives', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final conn = _connection();
      final gateway = NextGenGateway(conn);
      final chat = NgChatController(gateway, sessionId: 'stored')
        ..runtimeId = 'rt';

      await _pumpChat(
        tester,
        prefs: prefs,
        conn: conn,
        gateway: gateway,
        chat: chat,
      );

      gateway.debugEmit(
        StreamEvent(
          type: 'message.delta',
          data: const {'text': '[SILENT]'},
          sessionId: 'rt',
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey('ng-silent-turn-card')), findsOneWidget);
      expect(find.text('No update'), findsOneWidget);
      expect(find.textContaining('[SILENT]'), findsNothing);

      gateway.debugEmit(
        StreamEvent(
          type: 'message.delta',
          data: const {'text': ' is a control token.'},
          sessionId: 'rt',
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey('ng-silent-turn-card')), findsNothing);
      expect(find.text('[SILENT] is a control token.'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      chat.dispose();
      gateway.dispose();
    });
  });

  test('ng_silent_no_update is present in every ARB file', () {
    final arbs = Directory('lib/l10n')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.arb'))
        .toList();
    expect(arbs, isNotEmpty);
    for (final file in arbs) {
      final map = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final value = map['ng_silent_no_update'];
      expect(
        value,
        isA<String>().having((s) => s.trim(), 'non-empty', isNotEmpty),
        reason: '${file.path} missing ng_silent_no_update',
      );
    }
  });
}
