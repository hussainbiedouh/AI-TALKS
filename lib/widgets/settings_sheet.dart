import 'dart:async';

import 'package:flutter/material.dart';
import '../api_client.dart';
import '../google_search.dart';
import '../retry.dart';
import '../theme.dart';

/// Default validator for the sheet: the live Google Custom Search check.
Future<WebSearchKeyCheck> _validateGoogleSearch(String apiKey, String cx) =>
    validateGoogleSearch(apiKey: apiKey, cx: cx);

class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.initialEndpoint,
    required this.initialApiKey,
    required this.initialModelIds,
    required this.onSave,
    required this.onModels,
    this.initialGoogleApiKey = '',
    this.initialGoogleCx = '',
    this.onSaveGoogleApiKey,
    this.onSaveGoogleCx,
    this.validateSearch = _validateGoogleSearch,
    this.themeMode,
    this.onThemeModeChanged,
  });

  final String initialEndpoint;
  final String initialApiKey;
  final String initialGoogleApiKey;
  final String initialGoogleCx;
  final List<String> initialModelIds;
  final Future<void> Function(String endpoint, String apiKey) onSave;
  final Future<void> Function(String googleApiKey)? onSaveGoogleApiKey;
  final Future<void> Function(String googleCx)? onSaveGoogleCx;
  final Future<WebSearchKeyCheck> Function(String apiKey, String cx)
      validateSearch;
  final ValueChanged<List<String>> onModels;
  final ValueNotifier<ThemeMode>? themeMode;
  final Future<void> Function(ThemeMode mode)? onThemeModeChanged;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  late final TextEditingController _endpointController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _googleKeyController;
  late final TextEditingController _googleCxController;
  late List<String> _models;
  bool _obscureGoogleKey = true;
  bool _checkingSearch = false;
  WebSearchKeyCheck? _searchCheck;
  int _searchGeneration = 0;
  String _lastGoogleKey = '';
  String _lastGoogleCx = '';
  final RetryBackoff _backoff = RetryBackoff();
  bool _obscureKey = true;
  bool _pulling = false;
  bool _retrying = false;
  int _retrySeconds = 0;
  int _retryAttempt = 0;
  String? _error;
  String? _statusMessage;
  Timer? _retryTimer;
  Completer<void>? _retryGate;
  bool _cancelRequested = false;
  bool _disposed = false;
  late ThemeMode _themeMode;

  @override
  void initState() {
    super.initState();
    _endpointController = TextEditingController(text: widget.initialEndpoint);
    _apiKeyController = TextEditingController(text: widget.initialApiKey);
    _googleKeyController =
        TextEditingController(text: widget.initialGoogleApiKey);
    _googleCxController =
        TextEditingController(text: widget.initialGoogleCx);
    _models = List.of(widget.initialModelIds);
    _themeMode = widget.themeMode?.value ?? ThemeMode.dark;
    _endpointController.addListener(_onFieldsChanged);
    _apiKeyController.addListener(_onFieldsChanged);
    _lastGoogleKey = _googleKeyController.text;
    _lastGoogleCx = _googleCxController.text;
    _googleKeyController.addListener(_onSearchFieldsChanged);
    _googleCxController.addListener(_onSearchFieldsChanged);
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelRequested = true;
    _retryTimer?.cancel();
    final gate = _retryGate;
    if (gate != null && !gate.isCompleted) gate.complete();
    final endpoint = _endpointController.text.trim();
    final apiKey = _apiKeyController.text.trim();
    // Persist on close too, but only a complete pair: never wipe stored values.
    if (endpoint.isNotEmpty && apiKey.isNotEmpty) {
      unawaited(widget.onSave(endpoint, apiKey));
    }
    _endpointController.removeListener(_onFieldsChanged);
    _apiKeyController.removeListener(_onFieldsChanged);
    _googleKeyController.removeListener(_onSearchFieldsChanged);
    _googleCxController.removeListener(_onSearchFieldsChanged);
    _endpointController.dispose();
    _apiKeyController.dispose();
    _googleKeyController.dispose();
    _googleCxController.dispose();
    super.dispose();
  }

  void _setThemeMode(ThemeMode mode) {
    setState(() => _themeMode = mode);
    widget.themeMode?.value = mode;
    final save = widget.onThemeModeChanged;
    if (save != null) unawaited(save(mode));
  }

  void _onFieldsChanged() {
    if (_pulling || !mounted) return;
    setState(() {});
  }

  bool get _canPull =>
      !_pulling &&
      _endpointController.text.trim().isNotEmpty &&
      _apiKeyController.text.trim().isNotEmpty;

  void _onSearchFieldsChanged() {
    if (!mounted) return;
    final key = _googleKeyController.text;
    final cx = _googleCxController.text;
    // Cursor/selection moves also notify; only real text edits matter.
    if (key == _lastGoogleKey && cx == _lastGoogleCx) return;
    final keyChanged = key != _lastGoogleKey;
    final cxChanged = cx != _lastGoogleCx;
    _lastGoogleKey = key;
    _lastGoogleCx = cx;
    // Persist immediately: the sheet is disposed only after the route pops,
    // too late for HomeScreen's post-close refresh of web-search availability.
    final saveKey = widget.onSaveGoogleApiKey;
    if (keyChanged && saveKey != null) {
      unawaited(saveKey(key.trim()).catchError((Object _) {}));
    }
    final saveCx = widget.onSaveGoogleCx;
    if (cxChanged && saveCx != null) {
      unawaited(saveCx(cx.trim()).catchError((Object _) {}));
    }
    setState(() {
      // An in-flight check is stale now: free the spinner and the button.
      _searchGeneration++;
      _checkingSearch = false;
      _searchCheck = null;
    });
  }

  bool get _canCheckSearch =>
      !_checkingSearch &&
      _googleKeyController.text.trim().isNotEmpty &&
      _googleCxController.text.trim().isNotEmpty;

  Future<void> _checkSearch() async {
    final apiKey = _googleKeyController.text.trim();
    final cx = _googleCxController.text.trim();
    if (apiKey.isEmpty || cx.isEmpty || _checkingSearch) return;
    final generation = ++_searchGeneration;
    setState(() {
      _checkingSearch = true;
      _searchCheck = null;
    });
    WebSearchKeyCheck check;
    try {
      check = await widget.validateSearch(apiKey, cx);
    } catch (_) {
      // The default validator never throws, but an injected one might.
      check = const WebSearchKeyCheck(
        WebSearchKeyStatus.networkError,
        'Could not reach Google',
      );
    }
    if (!mounted || generation != _searchGeneration) return;
    setState(() {
      _checkingSearch = false;
      _searchCheck = check;
    });
  }

  Future<void> _pullModels() async {
    if (_pulling) return;
    final endpoint = _endpointController.text.trim();
    final apiKey = _apiKeyController.text.trim();

    final ApiClient client;
    try {
      client = ApiClient(endpoint: endpoint, apiKey: apiKey);
    } on ArgumentError catch (error) {
      setState(() => _error = error.message?.toString() ?? 'Invalid endpoint');
      return;
    }

    _backoff.reset();
    _cancelRequested = false;
    setState(() {
      _pulling = true;
      _retrying = false;
      _retrySeconds = 0;
      _retryAttempt = 0;
      _error = null;
      _statusMessage = null;
    });
    try {
      while (!_cancelRequested && !_disposed) {
        try {
          final ids = await client.listModels();
          if (_disposed) return;
          await widget.onSave(endpoint, apiKey);
          if (_disposed) return;
          widget.onModels(ids);
          setState(() {
            _pulling = false;
            _retrying = false;
            _retrySeconds = 0;
            _models = ids;
            _statusMessage = '${ids.length} models loaded';
          });
          return;
        } on ApiFailure catch (failure) {
          if (_disposed || _cancelRequested) return;
          if (!failure.isRetryable) {
            setState(() {
              _pulling = false;
              _retrying = false;
              _retrySeconds = 0;
              _error = failure.message;
            });
            return;
          }
          final delay = _backoff.recordFailure();
          setState(() {
            _retrying = true;
            _retrySeconds = delay;
            _retryAttempt = _backoff.consecutiveFailures;
          });
          final gate = _retryGate = Completer<void>();
          _startRetryTimer(gate);
          await gate.future;
          if (_disposed || _cancelRequested) return;
          // The attempt is starting now: no countdown row while it runs.
          if (mounted) {
            setState(() {
              _retrying = false;
              _retrySeconds = 0;
            });
          }
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _pulling = false;
          _retrying = false;
          _error = 'Pull failed: $error';
        });
      }
    } finally {
      client.close();
      if (mounted && _pulling) {
        setState(() {
          _pulling = false;
          _retrying = false;
          _retrySeconds = 0;
        });
      }
    }
  }

  Widget _buildSearchStatus(ThemeData theme) {
    if (_checkingSearch) {
      return const Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 8),
          Text('Checking...'),
        ],
      );
    }
    final check = _searchCheck;
    if (check == null) return const SizedBox.shrink();
    // The validator owns the text; the status only picks icon and color.
    final (IconData icon, Color color) = switch (check.status) {
      WebSearchKeyStatus.valid => (Icons.check_circle, Colors.green),
      WebSearchKeyStatus.invalid => (Icons.error, theme.colorScheme.error),
      WebSearchKeyStatus.rateLimited => (Icons.warning_amber, Colors.amber),
      WebSearchKeyStatus.networkError => (
          Icons.cloud_off,
          theme.colorScheme.onSurfaceVariant,
        ),
    };
    return Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            check.message,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
      ],
    );
  }

  void _startRetryTimer(Completer<void> gate) {
    _retryTimer?.cancel();
    _retryTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      setState(() => _retrySeconds--);
      if (_retrySeconds <= 0) {
        timer.cancel();
        _retryTimer = null;
        if (!gate.isCompleted) gate.complete();
      }
    });
  }

  void _cancelRetry() {
    _cancelRequested = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    final gate = _retryGate;
    if (gate != null && !gate.isCompleted) gate.complete();
    setState(() {
      _pulling = false;
      _retrying = false;
      _retrySeconds = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, bottomInset + 16),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Settings', style: theme.textTheme.titleLarge),
              const SizedBox(height: 16),
              TextField(
                controller: _endpointController,
                enabled: !_pulling,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'Endpoint',
                  hintText: 'https://api.openai.com/v1',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _apiKeyController,
                enabled: !_pulling,
                obscureText: _obscureKey,
                decoration: InputDecoration(
                  labelText: 'API key',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscureKey ? 'Show API key' : 'Hide API key',
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                    icon: Icon(
                      _obscureKey ? Icons.visibility : Icons.visibility_off,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('Web search (Google)', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('google-key-field'),
                controller: _googleKeyController,
                enabled: !_pulling,
                obscureText: _obscureGoogleKey,
                decoration: InputDecoration(
                  labelText: 'Google API key',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscureGoogleKey
                        ? 'Show Google key'
                        : 'Hide Google key',
                    onPressed: () => setState(
                        () => _obscureGoogleKey = !_obscureGoogleKey),
                    icon: Icon(
                      _obscureGoogleKey
                          ? Icons.visibility
                          : Icons.visibility_off,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('google-cx-field'),
                controller: _googleCxController,
                enabled: !_pulling,
                decoration: const InputDecoration(
                  labelText: 'Search engine ID',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('google-check'),
                  onPressed: _canCheckSearch ? _checkSearch : null,
                  icon: const Icon(Icons.travel_explore),
                  label: const Text('Check'),
                ),
              ),
              if (_checkingSearch || _searchCheck != null) ...[
                const SizedBox(height: 8),
                _buildSearchStatus(theme),
              ],
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: _canPull ? _pullModels : null,
                icon: _pulling
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_download_outlined),
                label: Text(
                  _pulling ? (_retrying ? 'Retrying...' : 'Pulling...') : 'Pull models',
                ),
              ),
              if (_retrying) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Retry in ${_retrySeconds}s (attempt $_retryAttempt)',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: _cancelRetry,
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ],
              if (_statusMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  _statusMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.accentText(theme.brightness),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error),
                ),
              ],
              const SizedBox(height: 16),
              Text('Appearance', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.dark, label: Text('Dark')),
                  ButtonSegment(value: ThemeMode.light, label: Text('Light')),
                  ButtonSegment(value: ThemeMode.system, label: Text('Auto')),
                ],
                selected: {_themeMode},
                showSelectedIcon: false,
                expandedInsets: EdgeInsets.zero,
                onSelectionChanged: (selection) =>
                    _setThemeMode(selection.first),
              ),
              if (_models.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('Models (${_models.length})', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final id in _models) Chip(label: Text(id)),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}