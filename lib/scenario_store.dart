import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Saved setup scenarios persisted under one prefs key.
class ScenarioStore {
  ScenarioStore(this._prefs);

  factory ScenarioStore.open() => ScenarioStore(SharedPreferencesAsync());

  static const String _key = 'scenarios';
  final SharedPreferencesAsync _prefs;

  Future<List<SavedScenario>> list() async {
    final raw = await _prefs.getString(_key);
    if (raw == null || raw.isEmpty) return <SavedScenario>[];
    final List<dynamic> entries;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <SavedScenario>[];
      entries = decoded;
    } catch (_) {
      return <SavedScenario>[];
    }
    final result = <SavedScenario>[];
    for (final entry in entries) {
      if (entry is! Map) continue;
      try {
        result.add(SavedScenario.fromJson(Map<String, dynamic>.from(entry)));
      } catch (_) {
        // Skip corrupt entries, keep the rest.
      }
    }
    return result;
  }

  /// Inserts or replaces by id; an existing name is updated, not duplicated.
  Future<void> upsert(SavedScenario scenario) async {
    final all = await list();
    final byId = all.indexWhere((saved) => saved.id == scenario.id);
    if (byId >= 0) {
      all[byId] = scenario;
    } else {
      final byName = all.indexWhere((saved) => saved.name == scenario.name);
      if (byName >= 0) {
        all[byName] = SavedScenario(
          id: all[byName].id,
          name: scenario.name,
          config: scenario.config,
        );
      } else {
        all.add(scenario);
      }
    }
    await _write(all);
  }

  Future<void> delete(String id) async {
    final all = await list();
    all.removeWhere((scenario) => scenario.id == id);
    await _write(all);
  }

  Future<void> _write(List<SavedScenario> scenarios) => _prefs.setString(
        _key,
        jsonEncode([for (final scenario in scenarios) scenario.toJson()]),
      );
}
