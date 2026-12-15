import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Saved conversations persisted under one prefs key.
class ConversationStore {
  ConversationStore(this._prefs);

  factory ConversationStore.open() =>
      ConversationStore(SharedPreferencesAsync());

  static const String _key = 'conversations';
  final SharedPreferencesAsync _prefs;

  Future<List<Conversation>> listNewestFirst() async {
    final all = await _readAll();
    all.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return all;
  }

  Future<Conversation?> get(String id) async {
    for (final conversation in await _readAll()) {
      if (conversation.id == id) return conversation;
    }
    return null;
  }

  Future<void> upsert(Conversation conversation) async {
    final all = await _readAll();
    final index = all.indexWhere((saved) => saved.id == conversation.id);
    if (index >= 0) {
      all[index] = conversation;
    } else {
      all.add(conversation);
    }
    await _prefs.setString(
      _key,
      jsonEncode([for (final entry in all) entry.toJson()]),
    );
  }

  Future<void> delete(String id) async {
    final all = await _readAll();
    all.removeWhere((conversation) => conversation.id == id);
    await _prefs.setString(
      _key,
      jsonEncode([for (final entry in all) entry.toJson()]),
    );
  }

  Future<List<Conversation>> _readAll() async {
    final raw = await _prefs.getString(_key);
    if (raw == null || raw.isEmpty) return <Conversation>[];
    final List<dynamic> entries;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <Conversation>[];
      entries = decoded;
    } catch (_) {
      return <Conversation>[];
    }
    final result = <Conversation>[];
    for (final entry in entries) {
      if (entry is! Map) continue;
      try {
        result.add(Conversation.fromJson(Map<String, dynamic>.from(entry)));
      } catch (_) {
        // Skip corrupt entries, keep the rest.
      }
    }
    return result;
  }
}
