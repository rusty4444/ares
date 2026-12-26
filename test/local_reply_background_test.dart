import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/nextgen/data/local_background_work.dart';

void main() {
  test('local replies register even with cloud background work off', () async {
    final calls = <String>[];
    final sync = LocalBackgroundWorkSync(
      enabled: () => false,
      setWork: (id, {required active, label}) async {
        calls.add('$id $active');
        return true;
      },
    );
    sync.sync(
      const [LocalBackgroundWorkItem('chat:a:1', 'Hermes is working')],
      localReplies: const [
        LocalBackgroundWorkItem('local:a:2', 'Hermes is working'),
      ],
    );
    await sync.idle;
    expect(calls, ['local:a:2 true']);
    sync.sync(const []);
    await sync.idle;
    expect(calls, ['local:a:2 true', 'local:a:2 false']);
  });
}
