
import 'dart:convert';

import 'package:ai_talks/models.dart';
import 'package:ai_talks/settings_store.dart';
import 'package:flutter/material.dart' show ThemeMode;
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

  test('empty storage yields defaults', () async {
    final store = await SettingsStore.load();
    expect(store.endpoint, '');
    expect(store.apiKey, '');
    expect(store.googleApiKey, '');
    expect(store.googleCx, '');
    expect(store.models, isEmpty);
    expect(store.lastRunConfig, isNull);
  });

  test('values roundtrip through a fresh store instance', () async {
    final store = await SettingsStore.load();
    await store.setEndpoint('https://x/v1');
    await store.setApiKey('key');
    await store.setGoogleApiKey('google-key');
    await store.setGoogleCx('engine-id');
    await store.setModels(['m1', 'm2#high']);
    await store.setLastRunConfig(RunConfig(
      environmentInstructions: 'be nice',
      agents: [AgentConfig(name: 'Alice', model: 'm1')],
      turnOrder: TurnOrder.random,
    ));

    final reloaded = await SettingsStore.load();
    expect(reloaded.endpoint, 'https://x/v1');
    expect(reloaded.apiKey, 'key');
    expect(reloaded.googleApiKey, 'google-key');
    expect(reloaded.googleCx, 'engine-id');
    expect(reloaded.models, ['m1', 'm2#high']);
    expect(reloaded.lastRunConfig!.agents.single.name, 'Alice');
    expect(reloaded.lastRunConfig!.turnOrder, TurnOrder.random);
  });

  test('mutating a returned config does not change the store', () async {
    final store = await SettingsStore.load();
    await store.setLastRunConfig(RunConfig(
      agents: [AgentConfig(name: 'Alice', model: 'm1')],
    ));
    store.lastRunConfig!.agents.clear();
    expect(store.lastRunConfig!.agents, hasLength(1));
  });

  test('theme mode roundtrips and defaults to dark', () async {
    final store = await SettingsStore.load();
    expect(store.themeMode, ThemeMode.dark);
    await store.setThemeMode(ThemeMode.light);
    expect((await SettingsStore.load()).themeMode, ThemeMode.light);
    await store.setThemeMode(ThemeMode.system);
    expect((await SettingsStore.load()).themeMode, ThemeMode.system);
  });

  test('corrupt theme mode degrades to dark', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString('themeMode', 'neon');
    final store = await SettingsStore.load();
    expect(store.themeMode, ThemeMode.dark);
  });

  test('corrupt JSON degrades to defaults', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString('models', '{not json');
    await prefs.setString('lastRunConfig', '[1,2,3]');
    final store = await SettingsStore.load();
    expect(store.models, isEmpty);
    expect(store.lastRunConfig, isNull);
  });

  test('wrong field types degrade to defaults instead of throwing', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString('lastRunConfig', jsonEncode({'agents': 'nope'}));
    final store = await SettingsStore.load();
    expect(store.lastRunConfig, isNull);
  });

  test('models with malformed entries keep only non-empty strings', () async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString('models', jsonEncode(['m1', 2, null, '', 'm2']));
    final store = await SettingsStore.load();
    expect(store.models, ['m1', 'm2']);
  });
}
