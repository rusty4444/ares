import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hermes_android/core/services/connection_manager.dart';
import 'package:hermes_android/core/services/ws_client.dart';
import 'package:hermes_android/nextgen/data/chat_controller.dart';
import 'package:hermes_android/nextgen/data/nextgen_gateway.dart';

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

Map<String, dynamic> _row({
  String plugin = 'alerts',
  String card = 'example',
  Object? text = 'Sample notice',
}) => {
  'id': 42,
  'role': 'user',
  'content': '[alerts posted a card opaque]',
  'display_kind': 'plugin_card',
  'display_metadata': {
    'display_text': text,
    'plugin_card': {'plugin_id': plugin, 'card_id': card},
  },
};

StreamEvent _event({
  String session = 'rt',
  String plugin = 'alerts',
  String card = 'example',
  String text = 'Sample notice',
}) => WsClient.parseGatewayEvent({
  'type': 'plugin.card',
  'session_id': session,
  'payload': {'plugin_id': plugin, 'card_id': card, 'text': text},
})!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late NextGenGateway gateway;
  late NgChatController chat;

  setUp(() {
    gateway = NextGenGateway(_connection());
    chat = NgChatController(gateway, sessionId: 'stored')..runtimeId = 'rt';
  });
  tearDown(() {
    chat.dispose();
    gateway.dispose();
  });

  test('history displays public card text without altering the model row', () {
    final row = _row();
    chat.debugApplyHistory([row]);
    expect(chat.items.whereType<NgNoticeItem>().single.text, 'Sample notice');
    expect(chat.items.whereType<NgUserItem>(), isEmpty);
    expect(chat.items.whereType<NgAssistantItem>(), isEmpty);
    expect(row['content'], '[alerts posted a card opaque]');
  });

  test('hidden and model-only cards are not displayed', () {
    final hidden = _row()..['display_kind'] = 'hidden';
    final modelOnly = _row();
    (modelOnly['display_metadata'] as Map)['model_only'] = true;
    chat.debugApplyHistory([hidden, modelOnly]);
    expect(chat.items, isEmpty);
  });

  test('missing display text never exposes the model reference', () {
    chat.debugApplyHistory([_row(text: null)]);
    expect(chat.items.whereType<NgNoticeItem>().single.text, 'Plugin card');
  });

  test('live cards without display text use a neutral placeholder', () async {
    gateway.debugEmit(_event(text: ' '));
    await pumpEventQueue();
    expect(chat.items.whereType<NgNoticeItem>().single.text, 'Plugin card');
  });

  test('replay and history catch-up show one card per plugin and id', () async {
    gateway.debugEmit(_event());
    gateway.debugEmit(_event());
    gateway.debugEmit(_event(session: 'other'));
    gateway.debugEmit(_event(plugin: 'other'));
    await pumpEventQueue();
    expect(chat.items.whereType<NgNoticeItem>().length, 2);

    chat.debugApplyHistory([_row(), _row(), _row(plugin: 'other')]);
    expect(chat.items.whereType<NgNoticeItem>().length, 2);
    gateway.debugEmit(_event());
    await pumpEventQueue();
    expect(chat.items.whereType<NgNoticeItem>().length, 2);
  });

  test('a reopened chat displays cards missed live', () {
    chat.debugApplyHistory([_row()]);
    expect(chat.items.whereType<NgNoticeItem>().single.text, 'Sample notice');
  });

  test('a card is not treated as a prompt when trimming a history page', () {
    final prompt = {'role': 'user', 'content': 'Question'};
    final page = [
      {'role': 'assistant', 'content': 'Older answer'},
      _row(),
      prompt,
    ];
    expect(ngFromFirstTurn(page), [prompt]);
  });
}
