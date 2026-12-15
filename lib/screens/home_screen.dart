import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../background_keep_alive.dart';
import '../google_search.dart';
import '../instruction_enhancer.dart';
import '../models.dart';
import '../retry.dart';
import '../settings_store.dart';
import '../simulation_engine.dart';
import '../tts_service.dart';
import '../widgets/message_bubble.dart';
import '../widgets/motion.dart';
import '../widgets/settings_sheet.dart';
import '../widgets/setup_panel.dart';
import '../widgets/status_bar.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.store,
    this.tts,
    this.themeMode,
    this.keepAlive,
  });

  final SettingsStore? store;
  final TtsService? tts;
  final ValueNotifier<ThemeMode>? themeMode;
  final BackgroundKeepAlive? keepAlive;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// Distinct, dark-theme-friendly accents so each agent is recognizable
/// at a glance in the chat.
const List<Color> _agentPalette = [
  Color(0xFF64B5F6), // blue
  Color(0xFF81C784), // green
  Color(0xFFFFB74D), // orange
  Color(0xFFE57373), // red
  Color(0xFFBA68C8), // purple
  Color(0xFF4DD0E1), // cyan
  Color(0xFFFFF176), // yellow
  Color(0xFFF06292), // pink
];

/// Telegram-style chat backdrop accents: one step per appended message.
/// Muted, and only the low-alpha wash changes, so text contrast against the
/// fixed base colors holds in both themes.
const List<Color> _chatPalette = [
  Color(0xFF7C6CF0), // violet (app base)
  Color(0xFF4E8FD0), // blue
  Color(0xFF3F9E86), // teal
  Color(0xFFB0763C), // amber
  Color(0xFFB05A82), // rose
];

/// Radial wash over a fixed base. [accent] rotates with the chat; the base
/// colors are brightness-matched so text stays readable in both themes.
BoxDecoration _backdropFor(Brightness brightness, Color accent) =>
    BoxDecoration(
      gradient: RadialGradient(
        center: const Alignment(-0.8, -0.9),
        radius: 1.5,
        colors: brightness == Brightness.dark
            ? [
                accent.withValues(alpha: 0.4),
                const Color(0xFF1B1728),
                const Color(0xFF0C0B12),
              ]
            : [
                accent.withValues(alpha: 0.55),
                const Color(0xFFF4F1FB),
                const Color(0xFFE4DFF2),
              ],
        stops: const [0.0, 0.45, 1.0],
      ),
    );

class _HomeScreenState extends State<HomeScreen> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _steerController = TextEditingController();
  SettingsStore? _store;
  late final TtsService _tts;
  late final SimulationEngine _engine;
  List<String> _modelIds = const [];
  List<TtsVoice> _voices = const [];
  RunConfig? _lastConfig;
  bool _showSetup = true;
  bool _loading = true;
  int _lastMessageCount = 0;
  // Bumped only when the transcript changes, so the 1s engine tick cannot
  // rebuild the message list.
  final ValueNotifier<int> _messageRevision = ValueNotifier<int>(0);
  // Built bubbles by index: an appended message must not re-parse the markdown
  // of every visible bubble. Cleared on a new run or an inherited change.
  final Map<int, Widget> _bubbleCache = {};
  // Palette index actually shown. It only advances while animations are
  // allowed: battery saver keeps the current color instead of rotating.
  int _backdropIndex = 0;
  // Run state for the steer/action rows: unlike the engine itself, it does not
  // notify on the 1s countdown tick.
  final ValueNotifier<bool> _running = ValueNotifier<bool>(false);
  late final BackgroundKeepAlive _keepAlive;
  bool _keepAliveActive = false;

  @override
  void initState() {
    super.initState();
    _tts = widget.tts ?? TtsService();
    _keepAlive = widget.keepAlive ?? createBackgroundKeepAlive();
    // A missing/erroring TTS engine must not break the app.
    unawaited(_tts.init().catchError((Object _) {}));
    unawaited(_loadVoices());
    _engine = SimulationEngine(
      clientFactory: () => ApiClient(
        endpoint: _store?.endpoint ?? '',
        apiKey: _store?.apiKey ?? '',
      ),
      tts: _tts,
      // The engine is built before the store loads, so availability is
      // checked when the search actually runs, not here.
      webSearch: _webSearchGuarded,
    );
    _engine.addListener(_onEngineChanged);
    final injected = widget.store;
    if (injected != null) {
      _store = injected;
      _modelIds = injected.models;
      _loading = false;
      // Deferred: notifying the theme notifier during the first build would
      // mark an ancestor dirty mid-build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.themeMode?.value = injected.themeMode;
      });
    } else {
      unawaited(_loadStore());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Accents and animation durations are theme-derived, so cached bubbles go
    // stale whenever an inherited dependency (theme, media query) changes.
    _bubbleCache.clear();
  }

  @override
  void dispose() {
    _engine.removeListener(_onEngineChanged);
    if (_keepAliveActive) unawaited(_keepAlive.stop().catchError((Object _) {}));
    _engine.dispose();
    _tts.dispose();
    _scrollController.dispose();
    _steerController.dispose();
    _messageRevision.dispose();
    _running.dispose();
    super.dispose();
  }

  /// Platform voices may arrive long after the first build; the setup panel
  /// clamps stored agent voices against them when they do.
  Future<void> _loadVoices() async {
    final voices = await _tts.getVoices();
    if (!mounted) return;
    setState(() => _voices = voices);
  }

  void _sendSteer() {
    // Keep the text when the engine would reject it (run ended mid-typing).
    if (!_engine.running || _steerController.text.trim().isEmpty) return;
    _engine.addSteer(_steerController.text);
    _steerController.clear();
  }

  /// Tries every pulled model in order until one enhances the instructions.
  Future<EnhanceResult?> _enhanceInstructions(
    String instructions,
    List<String> agentNames,
    TurnOrder turnOrder,
  ) async {
    final store = _store;
    if (store == null) return null;
    final enhancer = InstructionEnhancer(
      clientFactory: () => ApiClient(
        endpoint: store.endpoint,
        apiKey: store.apiKey,
      ),
      candidateModels: _modelIds,
    );
    try {
      return await enhancer.enhance(
        instructions: instructions,
        agentNames: agentNames,
        turnOrder: turnOrder,
      );
    } catch (_) {
      // EnhanceFailure or a bad endpoint: the panel shows the failure.
      return null;
    }
  }

  bool get _webSearchAvailable =>
      (_store?.googleApiKey.isNotEmpty ?? false) &&
      (_store?.googleCx.isNotEmpty ?? false);

  /// Tool entry point: refuses politely until Google search is configured.
  Future<String> _webSearchGuarded(String query) async {
    if (!_webSearchAvailable) {
      return 'Web search is not available: no Google API key or search '
          'engine ID is configured.';
    }
    return _webSearch(query);
  }

  /// Runs a real Google search and formats it for the agent tool result.
  Future<String> _webSearch(String query) async {
    final store = _store;
    if (store == null) throw StateError('No settings loaded');
    final results = await googleWebSearch(
      apiKey: store.googleApiKey,
      cx: store.googleCx,
      query: query,
    );
    return formatWebSearchResults(query, results);
  }

  void _previewVoice(String? voiceName, String? voiceLocale, double speed) {
    _tts.preview(
      'This is how I sound.',
      voiceName: voiceName,
      voiceLocale: voiceLocale,
      speed: speed,
    );
  }

  Future<void> _loadStore() async {
    try {
      final store = await SettingsStore.load();
      if (!mounted) return;
      setState(() {
        _store = store;
        _modelIds = store.models;
        _loading = false;
      });
      widget.themeMode?.value = store.themeMode;
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  /// Starts/stops the background keep-alive with the run lifecycle. A
  /// failing platform service must never break the simulation.
  void _syncKeepAlive() {
    final running = _engine.running;
    if (running == _keepAliveActive) return;
    _keepAliveActive = running;
    final action = running ? _keepAlive.start() : _keepAlive.stop();
    unawaited(action.catchError((Object _) {}));
  }

  void _onEngineChanged() {
    _syncKeepAlive();
    _running.value = _engine.running; // ValueNotifier skips equal values
    final count = _engine.messages.length;
    if (count == _lastMessageCount) return;
    if (count < _lastMessageCount) {
      _bubbleCache.clear(); // new run: messages and accents both changed
    } else {
      _bubbleCache.remove(_lastMessageCount - 1); // previous newest loses its entrance animation
    }
    _lastMessageCount = count;
    _messageRevision.value++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Two positions: an outgoing chat still fading out shares this
      // controller with the new one; touching it then asserts/throws.
      if (!mounted || _scrollController.positions.length != 1) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  Future<void> _openSettings() async {
    final store = _store;
    if (store == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.transparent,
      builder: (context) => SettingsSheet(
        initialEndpoint: store.endpoint,
        initialApiKey: store.apiKey,
        initialGoogleApiKey: store.googleApiKey,
        initialGoogleCx: store.googleCx,
        onSaveGoogleApiKey: store.setGoogleApiKey,
        onSaveGoogleCx: store.setGoogleCx,
        initialModelIds: store.models,
        themeMode: widget.themeMode,
        onThemeModeChanged: store.setThemeMode,
        onSave: (endpoint, apiKey) async {
          await store.setEndpoint(endpoint);
          await store.setApiKey(apiKey);
        },
        onModels: (ids) {
          unawaited(store.setModels(ids));
          if (mounted) setState(() => _modelIds = ids);
        },
      ),
    );
    if (mounted) {
      setState(() => _modelIds = store.models);
    }
  }

  Future<void> _startRun(RunConfig config) async {
    final store = _store;
    if (store == null) return;
    try {
      await store.setLastRunConfig(config);
      if (!mounted) return;
      _engine.start(config);
      if (!mounted) return;
      // Only leave setup once the run actually started.
      setState(() {
        _lastConfig = config;
        _showSetup = false;
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not start: $error')),
      );
    }
  }

  /// Palette color per agent: stable by position in the run roster,
  /// falling back to a name hash for messages without a live roster.
  Color _accentFor(ChatMessage message) {
    final theme = Theme.of(context);
    final name = message.agentName;
    if (name == null) return theme.colorScheme.primary;
    final agents = _engine.config?.agents ?? const <AgentConfig>[];
    final index = agents.indexWhere((agent) => agent.name == name);
    final accent = index >= 0
        ? _agentPalette[index % _agentPalette.length]
        : _agentPalette[name.hashCode.abs() % _agentPalette.length];
    // The palette is tuned for dark surfaces; on light ones darken until
    // the accent clears WCAG AA against the surface.
    return theme.brightness == Brightness.dark
        ? accent
        : _readableOnLight(accent, theme.colorScheme.surface);
  }

  /// Darkens [accent] toward black until it reaches a 4.5:1 contrast ratio
  /// with [background].
  Color _readableOnLight(Color accent, Color background) {
    var result = accent;
    for (var i = 0;
        i < 10 && _contrastRatio(result, background) < 4.5;
        i++) {
      result = Color.lerp(result, Colors.black, 0.12)!;
    }
    return result;
  }

  double _contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final lighter = la > lb ? la : lb;
    final darker = la > lb ? lb : la;
    return (lighter + 0.05) / (darker + 0.05);
  }

  void _toggleTts() {
    unawaited(_applyTtsEnabled(!_tts.enabled));
  }

  Future<void> _applyTtsEnabled(bool enabled) async {
    try {
      await _tts.setEnabled(enabled);
    } catch (_) {
      // Keep the icon in sync even if the platform engine fails.
    }
    if (mounted) setState(() {});
  }

  /// Countdown denominator for the status bar: the wait it started from.
  int _statusTotal() => switch (_engine.status) {
        EngineStatus.waiting => _engine.config?.waitBetweenCallsSeconds ?? 0,
        EngineStatus.retrying => RetryBackoff.delayFor(_engine.retryAttempt),
        EngineStatus.calling || EngineStatus.idle => 0,
      };

  @override
  Widget build(BuildContext context) {
    // Built once per real rebuild. The 1s engine tick below reuses these exact
    // instances, and Flutter skips rebuilding an identical widget subtree.
    final setupView = KeyedSubtree(
      key: const ValueKey<String>('setup'),
      child: _buildSetup(),
    );
    final chatView = KeyedSubtree(
      key: const ValueKey<String>('chat'),
      child: _buildChat(),
    );
    final scaffold = Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('AI TALKS'),
          backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
          elevation: 0,
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent,
          actions: [
            IconButton(
              icon: AnimatedSwitcher(
                duration:
                    motionDuration(context, const Duration(milliseconds: 200)),
                transitionBuilder: (child, animation) => RotationTransition(
                  turns: Tween<double>(begin: -0.25, end: 0).animate(animation),
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: Icon(
                  _tts.enabled ? Icons.volume_up : Icons.volume_off,
                  key: ValueKey<bool>(_tts.enabled),
                ),
              ),
              tooltip: 'Read messages aloud',
              onPressed: _toggleTts,
            ),
            IconButton(
              icon: const Icon(Icons.settings),
              tooltip: 'Settings',
              onPressed: _store == null ? null : _openSettings,
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _store == null
                ? const Center(child: Text('Could not load settings.'))
                : AnimatedBuilder(
                    animation: _engine,
                    builder: (context, _) {
                      final showSetup =
                          _showSetup && _engine.status == EngineStatus.idle;
                      return AnimatedSwitcher(
                        duration: motionDuration(
                            context, const Duration(milliseconds: 250)),
                        switchInCurve: Curves.easeOutCubic,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) =>
                            FadeTransition(
                          opacity: animation,
                          child: ScaleTransition(
                            scale: Tween<double>(begin: 0.98, end: 1)
                                .animate(animation),
                            child: child,
                          ),
                        ),
                        child: showSetup ? setupView : chatView,
                      );
                    },
                  ),
    );
    return ValueListenableBuilder<int>(
      valueListenable: _messageRevision,
      child: scaffold,
      builder: (context, revision, child) {
        // Reduced motion (Android battery saver sets the same flag) turns the
        // rotation off: the backdrop keeps its current color.
        final reduced = MediaQuery.disableAnimationsOf(context);
        if (!reduced) {
          _backdropIndex = _engine.messages.length % _chatPalette.length;
        }
        return AnimatedContainer(
          key: const ValueKey('chat-backdrop'),
          duration: motionDuration(context, const Duration(milliseconds: 400)),
          curve: Curves.easeInOut,
          decoration: _backdropFor(
            Theme.of(context).brightness,
            _chatPalette[_backdropIndex],
          ),
          child: child,
        );
      },
    );
  }

  Widget _buildSetup() {
    return SetupPanel(
      initialConfig: _lastConfig ?? _store?.lastRunConfig,
      modelIds: _modelIds,
      voices: _voices,
      hasEndpoint: _store?.endpoint.isNotEmpty ?? false,
      onOpenSettings: _openSettings,
      onStart: _startRun,
      onPreviewVoice: _previewVoice,
      onEnhanceInstructions: _enhanceInstructions,
      webSearchAvailable: _webSearchAvailable,
    );
  }

  Widget _buildChat() {
    return Column(
      children: [
        Expanded(
          // Rebuilt only when the transcript changes, never on the 1s tick.
          child: ValueListenableBuilder<int>(
            valueListenable: _messageRevision,
            builder: (context, revision, child) {
              // Snapshot: an outgoing chat kept alive by the switch animation
              // must not index into the engine's live (and possibly cleared)
              // message list.
              final messages = List<ChatMessage>.of(_engine.messages);
              if (messages.isEmpty) {
                return const Center(child: Text('No messages yet'));
              }
              return ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.symmetric(vertical: 8),
                itemCount: messages.length,
                itemBuilder: (context, index) {
                  final cached = _bubbleCache[index];
                  if (cached != null) return cached;
                  return _bubbleCache[index] = MessageBubble(
                    message: messages[index],
                    accent: _accentFor(messages[index]),
                    // Only the newest bubble animates in; older ones stay
                    // static when scrolled back into view.
                    animate: index == messages.length - 1,
                  );
                },
              );
            },
          ),
        ),
        // Only the status row follows the 1s countdown.
        ListenableBuilder(
          listenable: _engine,
          builder: (context, child) => StatusBar(
            status: _engine.status,
            agentName: _engine.activeAgentName,
            seconds: _engine.status == EngineStatus.retrying
                ? _engine.retrySecondsRemaining
                : _engine.secondsUntilNextCall,
            retryAttempt: _engine.retryAttempt,
            detail: _engine.statusDetail,
            totalSeconds: _statusTotal(),
          ),
        ),
        // A human directive, not a turn: only enabled while the run is live.
        ValueListenableBuilder<bool>(
          valueListenable: _running,
          builder: (context, running, child) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('steer-field'),
                      controller: _steerController,
                      enabled: running,
                      onSubmitted: (_) => _sendSteer(),
                      decoration: const InputDecoration(
                        hintText: 'Steer the conversation...',
                        isDense: true,
                        border: OutlineInputBorder(),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    key: const ValueKey('steer-send'),
                    tooltip: 'Send steering message',
                    onPressed: running ? _sendSteer : null,
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            );
          },
        ),
        ValueListenableBuilder<bool>(
          valueListenable: _running,
          builder: (context, running, child) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Row(
              children: [
                Expanded(
                  child: running
                      ? FilledButton.icon(
                          onPressed: _engine.stop,
                          icon: const Icon(Icons.stop),
                          label: const Text('Stop'),
                        )
                      : OutlinedButton.icon(
                          onPressed: () => setState(() => _showSetup = true),
                          icon: const Icon(Icons.add),
                          label: const Text('New run'),
                        ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
