import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/projects_repository.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/core/widgets/session_organisation.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';
import 'package:hermes_android/nextgen/ui/nextgen_scope.dart';
import 'package:hermes_android/nextgen/ui/sessions_sidebar.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'nextgen.sidebar.organisation.c-622';

SavedConnection _conn({String id = 'c-622'}) => SavedConnection(
  id: id,
  label: 'Home',
  host: '127.0.0.1',
  port: 9119,
  apiKey: '',
  desktopGatewayUrl: 'http://127.0.0.1:9119',
  gatewayProfile: 'work',
  singleLogin: true,
  signInMethod: 'none',
);

class _FakeWs extends Fake implements WsClient {
  @override
  bool get isConnected => true;
}

class _FakeGateway extends NextGenGateway {
  _FakeGateway(super.connection, {required super.dashboard, required this.onCall});

  final Future<Map<String, dynamic>> Function(
    String method,
    Map<String, dynamic> params,
  )
  onCall;

  final _wsFake = _FakeWs();

  @override
  NgConnectionState get state =>
      const NgConnectionState(NgConnectionPhase.connected);

  @override
  Future<WsClient> connected({
    Duration timeout = const Duration(seconds: 20),
  }) async => _wsFake;

  @override
  Future<Map<String, dynamic>> call(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 30),
  }) => onCall(method, params);
}

class _Harness {
  _Harness({required this.gateway, required this.model, required this.prefs});

  final _FakeGateway gateway;
  final NgSessionsModel model;
  final SharedPreferences prefs;
}

Future<_Harness> _mk({
  required Map<String, Object> seed,
  SavedConnection? conn,
  Future<Map<String, dynamic>> Function(String method, Map<String, dynamic> p)?
  onCall,
  bool preProbeUnsupported = false,
}) async {
  SharedPreferences.setMockInitialValues(seed);
  final prefs = await SharedPreferences.getInstance();
  final connection = conn ?? _conn();
  final dashboard = DashboardClient.fromConnection(
    connection,
    httpClient: MockClient((_) async => http.Response('{}', 200)),
  );
  final gateway = _FakeGateway(
    connection,
    dashboard: dashboard,
    onCall: onCall ?? (_, _) async => const <String, dynamic>{},
  );
  if (preProbeUnsupported) {
    final view = await gateway.projects(prefs).repository.refresh();
    expect(view.support, ProjectsSupport.unsupported);
  }
  final model = NgSessionsModel(
    NgScope(
      connManager: ConnectionManager(prefs),
      gateway: gateway,
      connections: [connection],
      switchTo: (_) async {},
      addGateway: () async {},
      signOut: (_) async {},
      reload: () async {},
      signInAgain: () async {},
      child: const SizedBox(),
    ),
  );
  addTearDown(model.dispose);
  addTearDown(gateway.dispose);
  return _Harness(gateway: gateway, model: model, prefs: prefs);
}

void main() {
  test('restores saved sort, group and details from prefs', () async {
    final h = await _mk(
      seed: {_key: '{"sort":"cost","group":"project","details":true}'},
    );
    expect(h.model.sort, SessionSort.cost);
    expect(h.model.group, SessionGroup.project);
    expect(h.model.details, isTrue);
  });

  test('writes organisation to prefs when a choice changes', () async {
    final h = await _mk(seed: {});
    h.model.group = SessionGroup.status;
    await pumpEventQueue();
    await h.prefs.reload();
    expect(
      h.prefs.getString(_key),
      '{"sort":"recent","group":"status","details":false}',
    );
    h.model.sort = SessionSort.tokens;
    await pumpEventQueue();
    await h.prefs.reload();
    expect(
      h.prefs.getString(_key),
      '{"sort":"tokens","group":"status","details":false}',
    );
    h.model.details = true;
    await pumpEventQueue();
    await h.prefs.reload();
    expect(
      h.prefs.getString(_key),
      '{"sort":"tokens","group":"status","details":true}',
    );
  });

  test('corrupt stored value falls back to defaults without crashing', () async {
    final h = await _mk(seed: {_key: 'not json'});
    expect(h.model.sort, SessionSort.recent);
    expect(h.model.group, SessionGroup.standard);
    expect(h.model.details, isFalse);

    final h2 = await _mk(seed: {_key: '{"group":"quicksort"}'});
    expect(h2.model.group, SessionGroup.standard);
    expect(h2.model.sort, SessionSort.recent);
    expect(h2.model.details, isFalse);
  });

  test('choices are per connection', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    SavedConnection connWith(String id) => _conn(id: id);
    _Harness harnessFor(String id) {
      final connection = connWith(id);
      final dashboard = DashboardClient.fromConnection(
        connection,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      final gateway = _FakeGateway(
        connection,
        dashboard: dashboard,
        onCall: (_, _) async => const <String, dynamic>{},
      );
      final model = NgSessionsModel(
        NgScope(
          connManager: ConnectionManager(prefs),
          gateway: gateway,
          connections: [connection],
          switchTo: (_) async {},
          addGateway: () async {},
          signOut: (_) async {},
          reload: () async {},
          signInAgain: () async {},
          child: const SizedBox(),
        ),
      );
      addTearDown(model.dispose);
      addTearDown(gateway.dispose);
      return _Harness(gateway: gateway, model: model, prefs: prefs);
    }

    final first = harnessFor('c-622');
    first.model.group = SessionGroup.project;
    first.model.sort = SessionSort.cost;
    await pumpEventQueue();

    final second = harnessFor('c-other');
    expect(second.model.sort, SessionSort.recent);
    expect(second.model.group, SessionGroup.standard);
    expect(second.model.details, isFalse);
  });

  test(
    'stored project group on an unsupported gateway shows standard but keeps '
    'the stored value',
    () async {
      final h = await _mk(
        seed: {_key: '{"group":"project"}'},
        preProbeUnsupported: true,
        onCall: (method, _) async {
          throw JsonRpcError(method, 'Method not found', code: -32601);
        },
      );
      expect(h.model.projectsGroupingSupported, isFalse);
      expect(h.model.group, SessionGroup.standard);
      await h.prefs.reload();
      expect(h.prefs.getString(_key), contains('"project"'));
    },
  );

  test(
    'a shadowed project choice survives an unrelated sort change',
    () async {
      final h = await _mk(
        seed: {_key: '{"sort":"recent","group":"project","details":false}'},
        preProbeUnsupported: true,
        onCall: (method, _) async {
          throw JsonRpcError(method, 'Method not found', code: -32601);
        },
      );
      expect(h.model.group, SessionGroup.standard);
      h.model.sort = SessionSort.cost;
      await pumpEventQueue();
      await h.prefs.reload();
      expect(
        h.prefs.getString(_key),
        '{"sort":"cost","group":"project","details":false}',
      );
    },
  );

  test('explicitly picking a group clears a shadowed project choice', () async {
    final h = await _mk(
      seed: {_key: '{"sort":"recent","group":"project","details":false}'},
      preProbeUnsupported: true,
      onCall: (method, _) async {
        throw JsonRpcError(method, 'Method not found', code: -32601);
      },
    );
    h.model.sort = SessionSort.cost;
    h.model.group = SessionGroup.status;
    await pumpEventQueue();
    await h.prefs.reload();
    expect(
      h.prefs.getString(_key),
      '{"sort":"cost","group":"status","details":false}',
    );
  });

  test(
    'explicitly re-picking the displayed group clears a shadowed choice',
    () async {
      final h = await _mk(
        seed: {_key: '{"sort":"recent","group":"project","details":false}'},
        preProbeUnsupported: true,
        onCall: (method, _) async {
          throw JsonRpcError(method, 'Method not found', code: -32601);
        },
      );
      expect(h.model.group, SessionGroup.standard);
      // The menu reports the pick even when the tapped item is the one
      // already displayed, so pinning the shadowed-to group must clear the
      // shadow instead of being swallowed by the setter's equality guard.
      h.model.group = SessionGroup.standard;
      h.model.sort = SessionSort.cost;
      await pumpEventQueue();
      await h.prefs.reload();
      expect(
        h.prefs.getString(_key),
        '{"sort":"cost","group":"standard","details":false}',
      );
    },
  );

  test(
    'a project choice discovered unsupported after load also survives',
    () async {
      final h = await _mk(
        seed: {_key: '{"sort":"recent","group":"project","details":false}'},
        onCall: (method, _) async {
          throw JsonRpcError(method, 'Method not found', code: -32601);
        },
      );
      // Support unknown at load: no shadow yet, project is shown.
      expect(h.model.group, SessionGroup.project);
      await h.model.loadProjectsOverview();
      expect(h.model.group, SessionGroup.standard);
      h.model.details = true;
      await pumpEventQueue();
      await h.prefs.reload();
      expect(
        h.prefs.getString(_key),
        '{"sort":"recent","group":"project","details":true}',
      );
    },
  );

  test(
    'a projects-support change on the repository stream also shadows',
    () async {
      var unsupported = false;
      final h = await _mk(
        seed: {_key: '{"sort":"recent","group":"project","details":false}'},
        onCall: (method, _) async {
          if (unsupported) {
            throw JsonRpcError(method, 'Method not found', code: -32601);
          }
          return <String, dynamic>{};
        },
      );
      // Support unknown at load: no shadow yet, project is shown.
      expect(h.model.group, SessionGroup.project);
      // The projects repository learns the gateway has no projects and
      // publishes it on its change stream; the sidebar listener must shadow
      // the stored project choice just like the load-failure path does.
      unsupported = true;
      await h.gateway.projects(h.prefs).repository.refresh();
      await pumpEventQueue();
      expect(h.model.group, SessionGroup.standard);
      h.model.details = true;
      await pumpEventQueue();
      await h.prefs.reload();
      expect(
        h.prefs.getString(_key),
        '{"sort":"recent","group":"project","details":true}',
      );
    },
  );
}
