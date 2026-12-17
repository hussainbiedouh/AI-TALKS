import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../api_client.dart';
import '../background_keep_alive.dart';
import '../conversation_store.dart';
import '../google_search.dart';
import '../instruction_enhancer.dart';
import '../models.dart';
import '../retry.dart';
import '../scenario_store.dart';
import '../settings_store.dart';
import '../simulation_engine.dart';
import '../theme.dart';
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
    this.scenarios,
    this.conversations,
    this.apiClientFactory,
  });

  final SettingsStore? store;
  final TtsService? tts;
  final ValueNotifier<ThemeMode>? themeMode;
  final BackgroundKeepAlive? keepAlive;
  final ScenarioStore? scenarios;
  final ConversationStore? conversations;

  /// Test seam: replaces the store-backed client factory.
  final ApiClient Function()? apiClientFactory;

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

/// Warm accents: the rotation stays subtle over the chat base.
const List<Color> _chatPalette = [
  AppColors.amber,
  AppColors.amberDeep,
  AppColors.warmOrange,
  AppColors.terracotta,
  AppColors.ochre,
];

/// Radial wash over the chat base. [accent] rotates with the chat and only
/// the low-alpha wash changes, so text contrast holds in both themes.
BoxDecoration _backdropFor(Brightness brightness, Color accent) {
  final dark = brightness == Brightness.dark;
  final base = dark ? AppColors.darkBackground : AppColors.cream;
  return BoxDecoration(
    gradient: RadialGradient(
      center: const Alignment(-0.8, -0.9),
      radius: 1.5,
      colors: [accent.withValues(alpha: dark ? 0.22 : 0.18), base, base],
      stops: const [0.0, 0.55, 1.0],
    ),
  );
}

class _HomeScreenState extends State<HomeScreen> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _steerController = TextEditingController();
  List<String> _mentionOptions = const [];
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
  final ValueNotifier<bool> _paused = ValueNotifier<bool>(false);
  late final BackgroundKeepAlive _keepAlive;
  bool _keepAliveActive = false;
  late final ScenarioStore _scenarios;
  late final ConversationStore _conversations;
  List<SavedScenario> _savedScenarios = const [];
  List<Conversation> _conversationList = const [];
  Conversation? _activeConversation;
  // Chained so read-modify-write conversation upserts never interleave.
  Future<void> _saveChain = Future<void>.value();
  EngineStatus _lastEngineStatus = EngineStatus.idle;

  @override
  void initState() {
    super.initState();
    _tts = widget.tts ?? TtsService();
    _keepAlive = widget.keepAlive ?? createBackgroundKeepAlive();
    _scenarios = widget.scenarios ?? ScenarioStore.open();
    _conversations = widget.conversations ?? ConversationStore.open();
    unawaited(_loadScenarios());
    unawaited(_loadConversations());
    // A missing/erroring TTS engine must not break the app.
    unawaited(_tts.init().catchError((Object _) {}));
    unawaited(_loadVoices());
    _engine = SimulationEngine(
      clientFactory: widget.apiClientFactory ??
          () => ApiClient(
                endpoint: _store?.endpoint ?? '',
                apiKey: _store?.apiKey ?? '',
              ),
      tts: _tts,
      // The engine is built before the store loads, so availability is
      // checked when the search actually runs, not here.
      webSearch: _webSearchGuarded,
    );
    _engine.addListener(_onEngineChanged);
    _tts.currentLabel.addListener(_updateNotification);
    _keepAlive.onTogglePlayPause = _togglePause;
    _steerController.addListener(_onSteerChanged);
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
    _keepAlive.onTogglePlayPause = null;
    _engine.dispose();
    _tts.currentLabel.removeListener(_updateNotification);
    _tts.dispose();
    _scrollController.dispose();
    _steerController.removeListener(_onSteerChanged);
    _steerController.dispose();
    _messageRevision.dispose();
    _running.dispose();
    _paused.dispose();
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

  /// Suggests agents while the caret sits in an @token.
  void _onSteerChanged() {
    final text = _steerController.text;
    final selection = _steerController.selection;
    // extentOffset is the real caret (baseOffset is the anchor).
    final caret =
        selection.isValid ? selection.extentOffset : text.length;
    final beforeCaret =
        caret >= 0 && caret <= text.length ? text.substring(0, caret) : text;
    final at = beforeCaret.lastIndexOf('@');
    // Only a token start counts: 'user@domain' is not a mention.
    final isTokenStart = at >= 0 && (at == 0 || beforeCaret[at - 1].trim().isEmpty);
    final options = <String>[];
    if (isTokenStart) {
      final query = beforeCaret.substring(at + 1).toLowerCase();
      for (final agent in _engine.config?.agents ?? const <AgentConfig>[]) {
        if (agent.name.toLowerCase().contains(query)) options.add(agent.name);
      }
    }
    if (listEquals(options, _mentionOptions)) return;
    setState(() => _mentionOptions = options);
  }

  /// Replaces the whole @token with the canonical mention.
  void _insertMention(String name) {
    final text = _steerController.text;
    final selection = _steerController.selection;
    final caret = selection.isValid ? selection.extentOffset : text.length;
    if (caret < 0 || caret > text.length) return;
    final at = text.substring(0, caret).lastIndexOf('@');
    if (at < 0) return;
    // Token end: the longest known name typed after '@', else the next space.
    final names = [
      for (final agent in _engine.config?.agents ?? const <AgentConfig>[])
        agent.name,
    ]..sort((a, b) => b.length.compareTo(a.length));
    final after = text.substring(at + 1).toLowerCase();
    var end = caret;
    for (final candidate in names) {
      if (after.startsWith(candidate.toLowerCase())) {
        end = at + 1 + candidate.length;
        break;
      }
    }
    if (end == caret) {
      while (end < text.length && text[end].trim().isNotEmpty) {
        end++;
      }
    }
    var tail = text.substring(end);
    if (tail.startsWith(' ')) tail = tail.substring(1);
    final mention = '@$name ';
    final updated = text.substring(0, at) + mention + tail;
    _steerController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: at + mention.length),
    );
    setState(() => _mentionOptions = const []);
  }

  Widget _buildMentionSuggestions() {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      constraints: const BoxConstraints(maxHeight: 160),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        children: [
          for (final name in _mentionOptions)
            ListTile(
              key: ValueKey('mention-$name'),
              dense: true,
              leading: Icon(
                Icons.alternate_email,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              title: Text(name),
              onTap: () => _insertMention(name),
            ),
        ],
      ),
    );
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

  Future<void> _loadScenarios() async {
    try {
      final scenarios = await _scenarios.list();
      if (!mounted) return;
      setState(() => _savedScenarios = scenarios);
    } catch (_) {
      // Saved scenarios are optional: a broken store must not break setup.
    }
  }

  Future<void> _loadConversations() async {
    try {
      final conversations = await _conversations.listNewestFirst();
      if (!mounted) return;
      setState(() => _conversationList = conversations);
    } catch (_) {
      // Same: the drawer just stays empty.
    }
  }

  Future<void> _saveScenario(String name, RunConfig config) async {
    final index = _savedScenarios.indexWhere((scenario) => scenario.name == name);
    try {
      await _scenarios.upsert(SavedScenario(
        id: index >= 0
            ? _savedScenarios[index].id
            : DateTime.now().microsecondsSinceEpoch.toString(),
        name: name,
        config: RunConfig.fromJson(config.toJson()),
      ));
      await _loadScenarios();
    } catch (_) {
      // Ignore: a failed save leaves the previous list in place.
    }
  }

  Future<void> _deleteScenario(String id) async {
    try {
      await _scenarios.delete(id);
      await _loadScenarios();
    } catch (_) {}
  }

  /// Persists the live conversation after each message/steer and on pause or
  /// stop.
  void _saveActiveConversation() {
    final conversation = _activeConversation;
    if (conversation == null) return;
    conversation.messages = List<ChatMessage>.of(_engine.messages);
    final config = _engine.config;
    if (config != null) {
      conversation.config = RunConfig.fromJson(config.toJson());
    }
    conversation.updatedAt = DateTime.now();
    _saveChain = _saveChain
        .then((_) => _conversations.upsert(conversation))
        .then((_) async {
      final list = await _conversations.listNewestFirst();
      if (!mounted) return;
      setState(() => _conversationList = list);
    }).catchError((Object _) {});
  }

  String _autoTitle(RunConfig config) {
    final names = [
      for (final agent in config.agents)
        if (agent.name.trim().isNotEmpty) agent.name.trim(),
    ];
    final now = DateTime.now();
    final date = '${_months[now.month - 1]} ${now.day}';
    return names.isEmpty
        ? 'Conversation · $date'
        : '${names.join(' & ')} · $date';
  }

  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  String _relativeTime(DateTime at) {
    final delta = DateTime.now().difference(at);
    if (delta.inMinutes < 1) return 'now';
    if (delta.inHours < 1) return '${delta.inMinutes}m ago';
    if (delta.inDays < 1) return '${delta.inHours}h ago';
    return '${delta.inDays}d ago';
  }

  void _openConversation(Conversation conversation) {
    Navigator.of(context).pop(); // close the drawer
    _engine.stop(); // the active run is already saved
    // Reopening the current one: the live copy is newer than the drawer's.
    final latest = _activeConversation?.id == conversation.id
        ? _activeConversation!
        : conversation;
    _activeConversation = latest;
    // The transcript is replaced, possibly by one of equal or greater length.
    _bubbleCache.clear();
    _lastMessageCount = 0;
    _engine.restore(config: latest.config, messages: latest.messages);
    setState(() {
      _lastConfig = latest.config;
      _showSetup = false;
    });
  }

  void _newConversation() {
    Navigator.of(context).pop();
    _engine.stop();
    setState(() {
      _activeConversation = null;
      _showSetup = true;
    });
  }

  Future<void> _confirmDeleteConversation(Conversation conversation) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete conversation?'),
        content: Text(conversation.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // Cleared first: a save queued while the delete awaits must not re-add it.
    if (_activeConversation?.id == conversation.id) _activeConversation = null;
    // Queued behind pending upserts, otherwise a late save resurrects it.
    _saveChain = _saveChain
        .then((_) => _conversations.delete(conversation.id))
        .catchError((Object _) {});
    await _saveChain;
    await _loadConversations();
  }

  void _continueRun() {
    try {
      _engine.continueRun();
    } catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not continue: $error')),
      );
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
    _paused.value = _engine.paused;
    final status = _engine.status;
    final statusChanged = status != _lastEngineStatus;
    _lastEngineStatus = status;

    final count = _engine.messages.length;
    final countChanged = count != _lastMessageCount;
    if (countChanged) {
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
    // Save and refresh the notification per message/steer and on pause/stop,
    // never on the 1s tick.
    if (countChanged || statusChanged) {
      _saveActiveConversation();
      _updateNotification();
    }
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
      _activeConversation = Conversation(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        title: _autoTitle(config),
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        config: RunConfig.fromJson(config.toJson()),
        messages: const [],
      );
      _engine.start(config);
      if (!mounted) return;
      _saveActiveConversation(); // the run is saved before its first reply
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
    if (name == null) return AppColors.accentText(theme.brightness);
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

  /// Pause/Play from the notification action.
  void _togglePause() {
    if (!_engine.running) return;
    if (_engine.paused) {
      _engine.resume();
    } else {
      _engine.pause();
    }
  }

  /// Refreshes the ongoing notification. Called on real changes only, never
  /// on the 1s countdown tick.
  void _updateNotification() {
    if (!_engine.running) return;
    final paused = _engine.paused;
    final text = _lastNotificationText();
    unawaited(_keepAlive
        .update(text: paused ? 'Paused - $text' : text, isPlaying: !paused)
        .catchError((Object _) {}));
  }

  /// The line shown in the notification: what TTS is reading when enabled,
  /// else the latest transcript message, else a generic fallback.
  String _lastNotificationText() {
    if (_tts.enabled) {
      final label = _tts.currentLabel.value;
      if (label != null && label.isNotEmpty) return _oneLine(label);
    }
    for (final message in _engine.messages.reversed) {
      if (message.isError) continue;
      final name = message.isSteer ? 'You' : message.agentName;
      if (name == null || message.text.trim().isEmpty) continue;
      return _oneLine('$name: ${message.text}');
    }
    return 'Simulation running';
  }

  static String _oneLine(String text) {
    final single = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (single.length <= 100) return single;
    return '${single.substring(0, 99)}…';
  }

  Future<void> _applyTtsEnabled(bool enabled) async {
    try {
      await _tts.setEnabled(enabled);
    } catch (_) {
      // Keep the icon in sync even if the platform engine fails.
    }
    if (mounted) setState(() {});
    _updateNotification();
  }

  /// Countdown denominator for the status bar: the wait it started from.
  int _statusTotal() => switch (_engine.status) {
        EngineStatus.waiting => _engine.config?.waitBetweenCallsSeconds ?? 0,
        EngineStatus.retrying => RetryBackoff.delayFor(_engine.retryAttempt),
        EngineStatus.calling || EngineStatus.idle || EngineStatus.paused => 0,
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
        drawer: _buildDrawer(context),
        appBar: AppBar(
          title: const Text('AI TALKS'),
          backgroundColor: Theme.of(context).brightness == Brightness.dark
              ? AppColors.darkSurface
              : AppColors.amber,
          foregroundColor: Theme.of(context).brightness == Brightness.dark
              ? AppColors.textOnDark
              : AppColors.nearBlack,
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

  Widget _buildDrawer(BuildContext context) {
    final theme = Theme.of(context);
    return Drawer(
      backgroundColor: theme.colorScheme.surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(
                'AI TALKS',
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.add_comment_outlined),
              title: const Text('New conversation'),
              onTap: _newConversation,
            ),
            const Divider(height: 1),
            Expanded(
              child: _conversationList.isEmpty
                  ? Center(
                      child: Text(
                        'No saved conversations',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: _conversationList.length,
                      itemBuilder: (context, index) {
                        final conversation = _conversationList[index];
                        final selected =
                            conversation.id == _activeConversation?.id;
                        final agentNames = [
                          for (final agent in conversation.config.agents)
                            agent.name,
                        ].join(', ');
                        return ListTile(
                          selected: selected,
                          leading: Icon(
                            Icons.forum_outlined,
                            color: selected
                                ? AppColors.accentText(theme.brightness)
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                          title: Text(
                            conversation.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${conversation.messages.length} messages · '
                                '${_relativeTime(conversation.updatedAt)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (agentNames.isNotEmpty)
                                Text(
                                  agentNames,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                          isThreeLine: agentNames.isNotEmpty,
                          trailing: IconButton(
                            tooltip: 'Delete conversation',
                            onPressed: () =>
                                _confirmDeleteConversation(conversation),
                            icon: const Icon(Icons.delete_outline, size: 20),
                          ),
                          onTap: () => _openConversation(conversation),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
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
      scenarios: _savedScenarios,
      onSaveScenario: _saveScenario,
      onDeleteScenario: _deleteScenario,
      running: _engine.running,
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
            final scheme = Theme.of(context).colorScheme;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_mentionOptions.isNotEmpty) _buildMentionSuggestions(),
                  Container(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('steer-field'),
                        controller: _steerController,
                        enabled: running,
                        onSubmitted: (_) => _sendSteer(),
                        decoration: const InputDecoration(
                          hintText:
                            'Steer the conversation... (@name to target one agent)',
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding:
                              EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('steer-send'),
                      tooltip: 'Send steering message',
                      onPressed: running ? _sendSteer : null,
                      icon: const Icon(Icons.send),
                    ),
                  ],
                ),
                  ),
                ],
              ),
            );
          },
        ),
        ValueListenableBuilder<bool>(
          valueListenable: _running,
          builder: (context, running, child) => ValueListenableBuilder<bool>(
            valueListenable: _paused,
            builder: (context, paused, child) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Row(
                children: [
                  if (running) ...[
                    IconButton.filledTonal(
                      key: const ValueKey('pause-resume'),
                      tooltip: paused ? 'Resume' : 'Pause',
                      onPressed: paused ? _engine.resume : _engine.pause,
                      icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                    ),
                    const SizedBox(width: 12),
                    IconButton.filledTonal(
                      key: const ValueKey('stop-run'),
                      tooltip: 'Stop',
                      onPressed: _engine.stop,
                      icon: const Icon(Icons.stop),
                    ),
                  ] else ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => setState(() => _showSetup = true),
                        icon: const Icon(Icons.add),
                        label: const Text('New run'),
                      ),
                    ),
                    if (_activeConversation != null) ...[
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        key: const ValueKey('continue-run'),
                        tooltip: 'Continue conversation',
                        onPressed: _continueRun,
                        icon: const Icon(Icons.play_arrow),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
