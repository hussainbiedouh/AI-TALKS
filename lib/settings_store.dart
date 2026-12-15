
import 'dart:convert';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class SettingsStore {
  SettingsStore(this._prefs);

  static const String _endpointKey = 'endpoint';
  static const String _apiKeyKey = 'apiKey';
  static const String _googleApiKeyKey = 'googleApiKey';
  static const String _googleCxKey = 'googleCx';
  static const String _modelsKey = 'models';
  static const String _lastRunConfigKey = 'lastRunConfig';
  static const String _themeModeKey = 'themeMode';

  final SharedPreferencesAsync _prefs;

  String _endpoint = '';
  String _apiKey = '';
  String _googleApiKey = '';
  String _googleCx = '';
  List<String> _models = <String>[];
  RunConfig? _lastRunConfig;
  ThemeMode _themeMode = ThemeMode.dark;

  static Future<SettingsStore> load() async {
    final store = SettingsStore(SharedPreferencesAsync());
    await store.init();
    return store;
  }

  String get endpoint => _endpoint;
  String get apiKey => _apiKey;
  String get googleApiKey => _googleApiKey;
  String get googleCx => _googleCx;
  List<String> get models => List.unmodifiable(_models);
  ThemeMode get themeMode => _themeMode;

  RunConfig? get lastRunConfig {
    final config = _lastRunConfig;
    // Copy out so callers cannot mutate the store without persisting.
    return config == null ? null : RunConfig.fromJson(config.toJson());
  }

  /// Reads persisted values. Corrupt or missing JSON degrades to defaults.
  Future<void> init() async {
    _endpoint = await _prefs.getString(_endpointKey) ?? '';
    _apiKey = await _prefs.getString(_apiKeyKey) ?? '';
    _googleApiKey = await _prefs.getString(_googleApiKeyKey) ?? '';
    _googleCx = await _prefs.getString(_googleCxKey) ?? '';
    _models = _decodeModels(await _prefs.getString(_modelsKey));
    _lastRunConfig =
        _decodeRunConfig(await _prefs.getString(_lastRunConfigKey));
    _themeMode = _decodeThemeMode(await _prefs.getString(_themeModeKey));
  }

  Future<void> setEndpoint(String value) async {
    await _prefs.setString(_endpointKey, value);
    _endpoint = value;
  }

  Future<void> setApiKey(String value) async {
    await _prefs.setString(_apiKeyKey, value);
    _apiKey = value;
  }

  Future<void> setGoogleApiKey(String value) async {
    await _prefs.setString(_googleApiKeyKey, value);
    _googleApiKey = value;
  }

  Future<void> setGoogleCx(String value) async {
    await _prefs.setString(_googleCxKey, value);
    _googleCx = value;
  }

  Future<void> setModels(List<String> ids) async {
    final copy = List<String>.of(ids);
    await _prefs.setString(_modelsKey, jsonEncode(copy));
    _models = copy;
  }

  Future<void> setLastRunConfig(RunConfig config) async {
    final snapshot = RunConfig.fromJson(config.toJson());
    await _prefs.setString(_lastRunConfigKey, jsonEncode(snapshot.toJson()));
    _lastRunConfig = snapshot;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    await _prefs.setString(_themeModeKey, mode.name);
    _themeMode = mode;
  }

  static List<String> _decodeModels(String? raw) {
    if (raw == null || raw.isEmpty) return <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <String>[];
      return [
        for (final entry in decoded)
          if (entry is String && entry.isNotEmpty) entry,
      ];
    } catch (_) {
      return <String>[];
    }
  }

  /// Missing or corrupt values degrade to dark, the app's original look.
  static ThemeMode _decodeThemeMode(String? raw) {
    for (final mode in ThemeMode.values) {
      if (mode.name == raw) return mode;
    }
    return ThemeMode.dark;
  }

  static RunConfig? _decodeRunConfig(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return RunConfig.fromJson(decoded);
    } catch (_) {
      // Bare catch: fromJson can throw a TypeError (an Error, not Exception).
      return null;
    }
  }
}
