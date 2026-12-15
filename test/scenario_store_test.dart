import 'package:ai_talks/models.dart';
import 'package:ai_talks/scenario_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('upsert, list and delete roundtrip', () async {
    final store = ScenarioStore.open();
    await store.upsert(SavedScenario(
      id: '1',
      name: 'Chat',
      config: RunConfig(environmentInstructions: 'be nice'),
    ));
    await store.upsert(SavedScenario(
      id: '2',
      name: 'Debate',
      config: RunConfig(turnOrder: TurnOrder.random),
    ));

    final all = await store.list();
    expect(all.map((scenario) => scenario.name), ['Chat', 'Debate']);
    final reloaded = await ScenarioStore.open().list();
    expect(reloaded.first.config.environmentInstructions, 'be nice');

    await store.delete('1');
    expect((await store.list()).map((scenario) => scenario.name), ['Debate']);
  });

  test('saving an existing name updates it instead of duplicating', () async {
    final store = ScenarioStore.open();
    await store.upsert(
        SavedScenario(id: '1', name: 'Chat', config: RunConfig()));
    await store.upsert(SavedScenario(
      id: '9',
      name: 'Chat',
      config: RunConfig(environmentInstructions: 'updated'),
    ));
    final all = await store.list();
    expect(all, hasLength(1));
    expect(all.single.id, '1');
    expect(all.single.config.environmentInstructions, 'updated');
  });

  test('corrupt JSON degrades to an empty list', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString('scenarios', '{not json');
    expect(await ScenarioStore.open().list(), isEmpty);
  });
}
