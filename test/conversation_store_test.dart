import 'dart:convert';

import 'package:ai_talks/conversation_store.dart';
import 'package:ai_talks/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

Conversation _conversation(String id, DateTime updatedAt) => Conversation(
      id: id,
      title: id,
      createdAt: updatedAt,
      updatedAt: updatedAt,
      config: RunConfig(agents: [AgentConfig(name: 'Alice', model: 'm1')]),
      messages: [ChatMessage(agentName: 'Alice', text: 'hi', at: updatedAt)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('lists newest first, reads by id and deletes', () async {
    final store = ConversationStore.open();
    await store.upsert(_conversation('a', DateTime(2026, 1, 1)));
    await store.upsert(_conversation('b', DateTime(2026, 1, 3)));
    await store.upsert(_conversation('c', DateTime(2026, 1, 2)));

    expect((await store.listNewestFirst()).map((c) => c.id), ['b', 'c', 'a']);
    expect((await store.get('c'))!.messages.single.text, 'hi');
    expect(await store.get('missing'), isNull);

    await store.delete('b');
    expect((await store.listNewestFirst()).map((c) => c.id), ['c', 'a']);
  });

  test('corrupt entries are skipped', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString(
      'conversations',
      jsonEncode([
        _conversation('ok', DateTime(2026, 1, 1)).toJson(),
        'nope',
        {'id': 5},
      ]),
    );
    final list = await ConversationStore.open().listNewestFirst();
    expect(list.map((conversation) => conversation.id), ['ok']);
  });

  test('non-list JSON degrades to empty', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString('conversations', '{broken');
    expect(await ConversationStore.open().listNewestFirst(), isEmpty);
  });
}
