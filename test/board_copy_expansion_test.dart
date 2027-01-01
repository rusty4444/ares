import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/l10n/l10n.dart';
import 'package:hermes_android/core/presentation/presentation_scope.dart';
import 'package:hermes_android/core/render/board_copy_expansion.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/hermes_sign_in.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/nextgen_preferences.dart';
import 'package:hermes_android/nextgen/theme/nextgen_theme.dart';
import 'package:hermes_android/nextgen/ui/chat_view.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('expandBoardTags', () {
    test(
      'passes through text without placeholders without calling fetch',
      () async {
        var calls = 0;
        const input = 'Plain markdown reply\n\n- item 1\n- item 2';

        final result = await expandBoardTags(input, (id) async {
          calls++;
          return '# Unexpected $id';
        });

        expect(result, input);
        expect(calls, 0);
      },
    );

    test('expands a single board placeholder in place', () async {
      final fetchedIds = <String>[];
      const input = 'Before\n\n::blocks{id="a1b2c3d4"}\n\nAfter';

      final result = await expandBoardTags(input, (id) async {
        fetchedIds.add(id);
        return '## Summary\n- Kyoto\n- Nara';
      });

      expect(fetchedIds, ['a1b2c3d4']);
      expect(result, 'Before\n\n## Summary\n- Kyoto\n- Nara\n\nAfter');
    });

    test('fetches repeated id once and replaces every occurrence', () async {
      var calls = 0;
      const input =
          'First:\n::blocks{id="deadbeef"}\nAgain:\n  ::blocks{id="deadbeef"}  ';

      final result = await expandBoardTags(input, (id) async {
        calls++;
        expect(id, 'deadbeef');
        return 'Board text';
      });

      expect(calls, 1);
      expect(result, 'First:\nBoard text\nAgain:\nBoard text');
    });

    test(
      'fetches distinct ids concurrently and waits for both before resolving',
      () async {
        final first = Completer<String>();
        final second = Completer<String>();
        final requested = <String>[];

        final pending = expandBoardTags(
          '::blocks{id="11111111"}\n\n::blocks{id="22222222"}',
          (id) {
            requested.add(id);
            if (id == '11111111') return first.future;
            if (id == '22222222') return second.future;
            throw StateError('Unexpected id $id');
          },
        );

        var done = false;
        unawaited(pending.then((_) => done = true));

        // Let microtasks run: both fetches must have started concurrently.
        await Future<void>.delayed(Duration.zero);
        expect(requested, ['11111111', '22222222']);
        expect(done, isFalse);

        // Completing only the first must not resolve expansion yet.
        first.complete('# First board');
        await Future<void>.delayed(Duration.zero);
        expect(done, isFalse);

        second.complete('# Second board');
        final result = await pending;
        expect(done, isTrue);
        expect(result, '# First board\n\n# Second board');
      },
    );

    test(
      'keeps raw tag when fetch throws asynchronously or synchronously',
      () async {
        const input =
            'A:\n::blocks{id="aaaaaaaa"}\nB:\n::blocks{id="bbbbbbbb"}\nC:\n::blocks{id="cccccccc"}';

        final result = await expandBoardTags(input, (id) {
          if (id == 'aaaaaaaa') {
            return Future<String>.error(StateError('Chat changed'));
          }
          if (id == 'bbbbbbbb') {
            throw Exception('sync boom');
          }
          return Future<String>.value('Expanded C');
        });

        expect(
          result,
          'A:\n::blocks{id="aaaaaaaa"}\nB:\n::blocks{id="bbbbbbbb"}\nC:\nExpanded C',
        );
      },
    );

    test('keeps raw tag when fetch times out', () async {
      final stuck = Completer<String>();
      const input =
          'Slow:\n::blocks{id="01234567"}\nFast:\n::blocks{id="89abcdef"}';

      final result = await expandBoardTags(
        input,
        (id) {
          if (id == '01234567') return stuck.future;
          return Future<String>.value('Fast board');
        },
        timeout: const Duration(milliseconds: 20),
      );

      expect(result, 'Slow:\n::blocks{id="01234567"}\nFast:\nFast board');
    });

    test('leaves malformed ids and fenced examples untouched', () async {
      var calls = 0;
      const input = '''
::blocks{id="1234567"}
::blocks{id="123456789"}
::blocks{id="ABCDEF12"}
::blocks{id="1234567g"}
::blocks{id=12345678}
Inline ::blocks{id="12345678"} text
    ::blocks{id="12345678"}
```markdown
::blocks{id="12345678"}
```
~~~
::blocks{id="12345678"}
~~~
''';

      final result = await expandBoardTags(input, (id) async {
        calls++;
        return 'Should not be used';
      });

      expect(result, input);
      expect(calls, 0);
    });

    test('keeps raw tag when fetch returns empty or whitespace string', () async {
      const input =
          'Empty:\n::blocks{id="1234abcd"}\nBlank:\n::blocks{id="5678ef01"}';

      final result = await expandBoardTags(input, (id) async {
        return id == '1234abcd' ? '' : '   \n\t  ';
      });

      expect(result, input);
    });

    test('preserves CRLF on a single-line replacement in a CRLF document', () async {
      const input = 'Before\r\n::blocks{id="a1b2c3d4"}\r\nAfter\r\n';

      final result = await expandBoardTags(
        input,
        (_) async => 'Board summary',
      );

      expect(result, 'Before\r\nBoard summary\r\nAfter\r\n');
    });

    test(
      'normalizes multi-line fetched markdown to CRLF in a CRLF document',
      () async {
        const input =
            'Top\r\n::blocks{id="11111111"}\r\nMid\r\n::blocks{id="22222222"}\r\nEnd\r\n';

        final result = await expandBoardTags(input, (id) async {
          if (id == '11111111') return '## Title\n- item 1\n- item 2';
          return '## Already\r\n- crlf';
        });

        expect(
          result,
          'Top\r\n## Title\r\n- item 1\r\n- item 2\r\nMid\r\n## Already\r\n- crlf\r\nEnd\r\n',
        );
      },
    );
  });

  group('CopyGate', () {
    test('supersedes earlier sequence tokens when a newer copy begins', () {
      final gate = CopyGate();
      final first = gate.begin();
      expect(gate.isCurrent(first), isTrue);

      final second = gate.begin();
      expect(second, greaterThan(first));
      expect(gate.isCurrent(first), isFalse);
      expect(gate.isCurrent(second), isTrue);
    });
  });

  group('NgChatView assistant copy race', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      HermesSignInVault.resetForTesting(MemorySignInSecretStore());
    });

    testWidgets(
      'disables in-flight copy icon and ignores superseded copy resolving last',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 1200));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final copied = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );

        final firstMarkdown = Completer<String>();
        final secondMarkdown = Completer<String>();
        final firstRequested = Completer<void>();
        final secondRequested = Completer<void>();

        final connection = SavedConnection(
          id: 'c1',
          label: 'Home',
          host: '127.0.0.1',
          port: 9,
          apiKey: '',
          desktopGatewayUrl: 'http://127.0.0.1:9',
          singleLogin: true,
          signInMethod: 'none',
        );
        final dashboard = DashboardClient(
          host: '127.0.0.1',
          port: 9,
          proxied: true,
          httpClient: MockClient((request) async {
            final path = request.url.path;
            if (path == '/api/plugins/hermes-genui/blocks/11111111') {
              return http.Response(
                '{"blocks":[{"type":"heading","text":"Board One"}]}',
                200,
              );
            }
            if (path == '/api/plugins/hermes-genui/blocks/22222222') {
              return http.Response(
                '{"blocks":[{"type":"heading","text":"Board Two"}]}',
                200,
              );
            }
            if (path == '/api/plugins/hermes-genui/blocks/11111111/markdown') {
              if (!firstRequested.isCompleted) firstRequested.complete();
              final md = await firstMarkdown.future;
              return http.Response(jsonEncode({'markdown': md}), 200);
            }
            if (path == '/api/plugins/hermes-genui/blocks/22222222/markdown') {
              if (!secondRequested.isCompleted) secondRequested.complete();
              final md = await secondMarkdown.future;
              return http.Response(jsonEncode({'markdown': md}), 200);
            }
            return http.Response('{}', 404);
          }),
        );

        final prefs = await SharedPreferences.getInstance();
        final gateway = NextGenGateway(connection, dashboard: dashboard);
        final chat = NgChatController(gateway, sessionId: 's1')
          ..runtimeId = 'rt-s1'
          ..debugApplyHistory([
            {'role': 'user', 'content': 'Show board one'},
            {
              'role': 'assistant',
              'content': 'First:\n::blocks{id="11111111"}',
              'id': 'a1',
            },
            {'role': 'user', 'content': 'Show board two'},
            {
              'role': 'assistant',
              'content': 'Second:\n::blocks{id="22222222"}',
              'id': 'a2',
            },
          ]);
        addTearDown(() {
          chat.dispose();
          gateway.dispose();
        });

        final scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
        await tester.pumpWidget(
          MaterialApp(
            scaffoldMessengerKey: scaffoldMessengerKey,
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: nextGenTheme(Brightness.light, NextGenLook.instance),
            builder: (context, child) =>
                PresentationRoot(preferences: prefs, child: child!),
            home: NgScope(
              connManager: ConnectionManager(prefs),
              gateway: gateway,
              connections: [connection],
              switchTo: (_) async {},
              addGateway: () async {},
              signOut: (_) async {},
              reload: () async {},
              signInAgain: () async {},
              child: Scaffold(
                body: NgChatView(
                  key: ObjectKey(chat),
                  chat: chat,
                  onOpenSidebar: () {},
                  onNewChat: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        final copyButtons = find.widgetWithIcon(IconButton, Icons.copy_rounded);
        expect(copyButtons, findsNWidgets(2));
        final firstIsTop =
            tester.getTopLeft(copyButtons.at(0)).dy <
            tester.getTopLeft(copyButtons.at(1)).dy;
        final firstCopy = copyButtons.at(firstIsTop ? 0 : 1);
        final secondCopy = copyButtons.at(firstIsTop ? 1 : 0);

        // 1. Tap the first assistant message's Copy button.
        await tester.ensureVisible(firstCopy);
        await tester.pump();
        await tester.tap(firstCopy);
        await tester.pump();
        await tester.pump();

        expect(firstRequested.isCompleted, isTrue);
        // The first Copy icon is disabled while its fetch is in flight.
        expect(tester.widget<IconButton>(firstCopy).onPressed, isNull);
        expect(tester.widget<IconButton>(secondCopy).onPressed, isNotNull);

        // 2. While the first copy is still pending, tap the second Copy button.
        await tester.ensureVisible(secondCopy);
        await tester.pump();
        await tester.tap(secondCopy);
        await tester.pump();
        await tester.pump();

        expect(secondRequested.isCompleted, isTrue);
        expect(tester.widget<IconButton>(secondCopy).onPressed, isNull);

        // 3. Second fetch resolves FIRST -> writes clipboard and fires toast.
        secondMarkdown.complete('# Second expanded');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(copied, ['Second:\n# Second expanded']);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text('Copied with boards'), findsOneWidget);
        expect(tester.widget<IconButton>(secondCopy).onPressed, isNotNull);

        // Clear the first toast so we can verify no second toast fires.
        scaffoldMessengerKey.currentState!.clearSnackBars();
        await tester.pump();
        expect(find.byType(SnackBar), findsNothing);

        // 4. First (superseded) fetch resolves LAST -> writes nothing, no toast.
        firstMarkdown.complete('# First expanded (stale)');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(copied, ['Second:\n# Second expanded']);
        expect(find.byType(SnackBar), findsNothing);
        // The first button re-enables cleanly once its in-flight call settles.
        expect(tester.widget<IconButton>(firstCopy).onPressed, isNotNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      },
    );
  });
}
