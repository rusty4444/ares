import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/render/board_copy_expansion.dart';

void main() {
  group('expandBoardTags', () {
    test('passes through text without placeholders without calling fetch', () async {
      var calls = 0;
      const input = 'Plain markdown reply\n\n- item 1\n- item 2';

      final result = await expandBoardTags(input, (id) async {
        calls++;
        return '# Unexpected $id';
      });

      expect(result, input);
      expect(calls, 0);
    });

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

    test('keeps raw tag when fetch throws asynchronously or synchronously', () async {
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
    });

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
  });
}
