import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_talks/api_client.dart';
import 'package:ai_talks/background_keep_alive.dart';
import 'package:ai_talks/conversation_store.dart';
import 'package:ai_talks/google_search.dart';
import 'package:ai_talks/instruction_enhancer.dart';
import 'package:ai_talks/models.dart';
import 'package:ai_talks/screens/home_screen.dart';
import 'package:ai_talks/settings_store.dart';
import 'package:ai_talks/simulation_engine.dart';
import 'package:ai_talks/tts_service.dart';
import 'package:ai_talks/widgets/message_bubble.dart';
import 'package:ai_talks/widgets/motion.dart';
import 'package:ai_talks/widgets/settings_sheet.dart';
import 'package:ai_talks/widgets/searchable_dropdown.dart';
import 'package:ai_talks/widgets/setup_panel.dart';
import 'package:ai_talks/widgets/status_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

class FakeTts extends FlutterTts {
  @override
  Future<dynamic> speak(String text, {bool focus = false}) async => 1;

  @override
  Future<dynamic> stop() async => 1;

  @override
  Future<dynamic> awaitSpeakCompletion(bool awaitCompletion) async => 1;

  @override
  Future<dynamic> get getDefaultVoice async =>
      <String, dynamic>{'name': 'Fake', 'locale': 'en-US'};

  @override
  Future<dynamic> get getVoices async => <dynamic>[];

  @override
  Future<dynamic> setSpeechRate(double rate) async => 1;

  @override
  Future<dynamic> setVoice(Map<String, String> voice) async => 1;

  @override
  void setCompletionHandler(VoidCallback callback) {}

  @override
  void setCancelHandler(VoidCallback callback) {}

  @override
  void setErrorHandler(ErrorHandler handler) {}
}

class FakeKeepAlive implements BackgroundKeepAlive {
  int starts = 0;
  int stops = 0;
  final List<({String text, bool isPlaying})> updates = [];

  @override
  void Function()? onTogglePlayPause;

  @override
  Future<void> start() async => starts++;

  @override
  Future<void> stop() async => stops++;

  @override
  Future<void> update({required String text, required bool isPlaying}) async {
    updates.add((text: text, isPlaying: isPlaying));
  }
}

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

/// Keeps the first HTTP request pending, so a simulation run stays active
/// long enough to interact with it in a widget test.
class _HangingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _HangingHttpClient();
}

class _HangingHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Completer<HttpClientRequest>().future;

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void _useInMemoryPrefs() {
  final previous = SharedPreferencesAsyncPlatform.instance;
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  addTearDown(() => SharedPreferencesAsyncPlatform.instance = previous);
}

void _enlargeSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// Starts a run whose HTTP request hangs, so the chat stays live.
Future<FakeKeepAlive> _pumpRunningHome(
  WidgetTester tester, {
  bool reduceMotion = false,
  int extraAgents = 0,
}) async {
  _enlargeSurface(tester);
  _useInMemoryPrefs();
  final previousOverrides = HttpOverrides.current;
  HttpOverrides.global = _HangingHttpOverrides();
  addTearDown(() => HttpOverrides.global = previousOverrides);
  final store = await SettingsStore.load();
  await store.setEndpoint('https://x/v1');
  await store.setApiKey('key');
  await store.setModels(['m1']);
  final keepAlive = FakeKeepAlive();
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: keepAlive,
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  for (var i = 0; i < extraAgents; i++) {
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
  }
  await tester.tap(find.text('Start simulation'));
  await tester.pump();
  await tester.pump();
  // 61s > ApiClient's 60s request timeout, which fires the retryable failure
  // into the engine's 5s retry countdown. Keep this constant in sync with
  // those defaults. The 1s retry timer stays pending until the tree is
  // disposed, so every caller must end with pumpWidget(const SizedBox()).
  await tester.pump(const Duration(seconds: 61));
  return keepAlive;
}

AnimatedContainer _backdropWidget(WidgetTester tester) => tester
    .widget<AnimatedContainer>(find.byKey(const ValueKey('chat-backdrop')));

BoxDecoration _backdropTarget(WidgetTester tester) =>
    _backdropWidget(tester).decoration! as BoxDecoration;

void main() {
  group('SetupPanel', () {
    testWidgets('start is disabled when no models exist', (tester) async {
      await tester.pumpWidget(_wrap(SetupPanel(
        modelIds: const [],
        hasEndpoint: false,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Start simulation'),
      );
      expect(button.onPressed, isNull);
      expect(find.textContaining('No endpoint yet'), findsOneWidget);
      expect(find.textContaining('No models available'), findsOneWidget);
    });

    testWidgets('start is enabled and emits the configured RunConfig',
        (tester) async {
      _enlargeSurface(tester);
      RunConfig? started;
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          environmentInstructions: 'Be brief.',
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
          waitBetweenCallsSeconds: 5,
        ),
        modelIds: const ['m1', 'm2#high'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (config) => started = config,
      )));
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Start simulation'),
      );
      expect(button.onPressed, isNotNull);

      await tester.tap(find.text('Start simulation'));
      expect(started, isNotNull);
      expect(started!.agents.single.name, 'Alice');
      expect(started!.agents.single.wireModel, 'm1');
      expect(started!.environmentInstructions, 'Be brief.');
      expect(started!.waitBetweenCallsSeconds, 5);
      expect(started!.turnOrder, TurnOrder.sequential);
    });

    testWidgets('variant dropdown appears only when the base has variants',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1', 'm2#high', 'm2#low'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      expect(find.byKey(const ValueKey('agent-variant-0')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('agent-model-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('m2').last);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('agent-variant-0')), findsOneWidget);
      final variant = tester.widget<SearchableDropdown<String>>(
        find.byKey(const ValueKey('agent-variant-0')),
      );
      // m2 is not listed alone, so the first variant is preselected.
      expect(variant.selected, 'high');
    });

    testWidgets('add and remove change the agent rows', (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      expect(find.byKey(const ValueKey('agent-name-1')), findsNothing);

      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
      expect(find.byKey(const ValueKey('agent-name-1')), findsOneWidget);

      await tester.tap(find.byIcon(Icons.remove));
      await tester.pump();
      expect(find.byKey(const ValueKey('agent-name-1')), findsNothing);

      final removeButton = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.remove),
      );
      expect(removeButton.onPressed, isNull);
    });

    testWidgets('re-clamps agents when the model catalog changes',
        (tester) async {
      _enlargeSurface(tester);
      Widget build(List<String> ids) => _wrap(SetupPanel(
            initialConfig: RunConfig(
              agents: [AgentConfig(name: 'Alice', model: 'm1')],
            ),
            modelIds: ids,
            hasEndpoint: true,
            onOpenSettings: () {},
            onStart: (_) {},
          ));

      await tester.pumpWidget(build(const ['m1']));
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-model-0')))
            .selected,
        'm1',
      );

      // Same widget type: didUpdateWidget re-clamps against the new catalog.
      await tester.pumpWidget(build(const ['m2#high', 'm3']));
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-model-0')))
            .selected,
        'm2',
      );
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-variant-0')))
            .selected,
        'high',
      );
    });

    testWidgets('voice dropdown appears and clamps unknown voices',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [
            AgentConfig(
              name: 'Alice',
              model: 'm1',
              voiceName: 'Gone',
              voiceLocale: 'xx',
            ),
          ],
        ),
        modelIds: const ['m1'],
        voices: const [TtsVoice(name: 'Voice A', locale: 'en-US')],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      final dropdown = find.byKey(const ValueKey('agent-voice-0'));
      expect(dropdown, findsOneWidget);
      // The restored voice no longer exists, so it clamps to Default.
      expect(tester.widget<DropdownButton<TtsVoice?>>(dropdown).value, isNull);

      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('en-US - Voice A').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<DropdownButton<TtsVoice?>>(dropdown).value,
        const TtsVoice(name: 'Voice A', locale: 'en-US'),
      );
    });

    testWidgets('late voices keep or clamp the saved agent voice',
        (tester) async {
      _enlargeSurface(tester);
      Widget build(List<TtsVoice> voices) => _wrap(SetupPanel(
            initialConfig: RunConfig(
              agents: [
                AgentConfig(
                  name: 'Alice',
                  model: 'm1',
                  voiceName: 'Voice A',
                  voiceLocale: 'en-US',
                ),
              ],
            ),
            modelIds: const ['m1'],
            voices: voices,
            hasEndpoint: true,
            onOpenSettings: () {},
            onStart: (_) {},
          ));

      // Platform list unknown yet: the saved voice must survive.
      await tester.pumpWidget(build(const []));
      expect(find.byKey(const ValueKey('agent-voice-0')), findsNothing);

      await tester.pumpWidget(
          build(const [TtsVoice(name: 'Voice A', locale: 'en-US')]));
      expect(
        tester
            .widget<DropdownButton<TtsVoice?>>(
                find.byKey(const ValueKey('agent-voice-0')))
            .value,
        const TtsVoice(name: 'Voice A', locale: 'en-US'),
      );

      // The saved voice vanished from the platform list: clamp to Default.
      await tester.pumpWidget(
          build(const [TtsVoice(name: 'Voice B', locale: 'en-US')]));
      expect(
        tester
            .widget<DropdownButton<TtsVoice?>>(
                find.byKey(const ValueKey('agent-voice-0')))
            .value,
        isNull,
      );
    });

    testWidgets('speed dropdown and preview button forward the selection',
        (tester) async {
      _enlargeSurface(tester);
      String? previewedVoice;
      String? previewedLocale;
      double? previewedSpeed;
      RunConfig? started;
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [
            AgentConfig(
              name: 'Alice',
              model: 'm1',
              voiceName: 'Voice A',
              voiceLocale: 'en-US',
              voiceSpeed: 1.5,
            ),
          ],
        ),
        modelIds: const ['m1'],
        voices: const [TtsVoice(name: 'Voice A', locale: 'en-US')],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (config) => started = config,
        onPreviewVoice: (voiceName, voiceLocale, speed) {
          previewedVoice = voiceName;
          previewedLocale = voiceLocale;
          previewedSpeed = speed;
        },
      )));

      final speed = find.byKey(const ValueKey('agent-speed-0'));
      expect(tester.widget<DropdownButton<double>>(speed).value, 1.5);

      await tester.tap(find.byTooltip('Preview voice'));
      expect(previewedVoice, 'Voice A');
      expect(previewedLocale, 'en-US');
      expect(previewedSpeed, 1.5);

      await tester.tap(speed);
      await tester.pumpAndSettle();
      await tester.tap(find.text('2x').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Preview voice'));
      expect(previewedSpeed, 2.0);

      await tester.tap(find.text('Start simulation'));
      expect(started!.agents.single.voiceSpeed, 2.0);
    });

    testWidgets('scenario bar loads and saves with injected callbacks',
        (tester) async {
      _enlargeSurface(tester);
      String? savedName;
      RunConfig? savedConfig;
      String? deletedId;
      final scenario = SavedScenario(
        id: 's1',
        name: 'Debate',
        config: RunConfig(
          environmentInstructions: 'Argue both sides',
          agents: [AgentConfig(name: 'Bob', model: 'm1')],
          turnOrder: TurnOrder.random,
          waitBetweenCallsSeconds: 3,
        ),
      );
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
        scenarios: [scenario],
        onSaveScenario: (name, config) {
          savedName = name;
          savedConfig = config;
        },
        onDeleteScenario: (id) => deletedId = id,
      )));

      // Loading a scenario fills the form.
      await tester.tap(find.byKey(const ValueKey('scenario-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Debate').last);
      await tester.pumpAndSettle();
      expect(find.text('Argue both sides'), findsOneWidget);
      expect(find.text('Bob'), findsOneWidget);

      // Saving pre-fills the loaded name.
      await tester.tap(find.byKey(const ValueKey('scenario-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(savedName, 'Debate');
      expect(savedConfig!.turnOrder, TurnOrder.random);
      expect(savedConfig!.agents.single.name, 'Bob');
      expect(savedConfig!.waitBetweenCallsSeconds, 3);

      // Deleting removes the loaded scenario.
      await tester.tap(find.byKey(const ValueKey('scenario-delete')));
      await tester.pump();
      expect(deletedId, 's1');
    });

    testWidgets('loading a scenario restores every agent field',
        (tester) async {
      _enlargeSurface(tester);
      final scenario = SavedScenario(
        id: 's1',
        name: 'Full',
        config: RunConfig(
          agents: [
            AgentConfig(
              name: 'Alice',
              model: 'm1',
              variant: 'high',
              voiceName: 'Voice A',
              voiceLocale: 'en-US',
              voiceSpeed: 1.5,
            ),
            AgentConfig(
              name: 'Bob',
              model: 'm2',
              variant: 'low',
              voiceName: 'Voice B',
              voiceLocale: 'en-GB',
              voiceSpeed: 0.75,
            ),
          ],
          turnOrder: TurnOrder.random,
          waitBetweenCallsSeconds: 9,
          webSearchEnabled: true,
        ),
      );
      await tester.pumpWidget(_wrap(SetupPanel(
        modelIds: const ['m1#high', 'm2#low'],
        voices: const [
          TtsVoice(name: 'Voice A', locale: 'en-US'),
          TtsVoice(name: 'Voice B', locale: 'en-GB'),
        ],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
        scenarios: [scenario],
        webSearchAvailable: true,
      )));

      await tester.tap(find.byKey(const ValueKey('scenario-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Full').last);
      await tester.pumpAndSettle();

      for (var i = 0; i < 2; i++) {
        expect(find.byKey(ValueKey('agent-name-$i')), findsOneWidget);
      }
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('agent-name-0')))
            .controller!
            .text,
        'Alice',
      );
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-model-0')))
            .selected,
        'm1',
      );
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-variant-0')))
            .selected,
        'high',
      );
      expect(
        tester
            .widget<DropdownButton<TtsVoice?>>(
                find.byKey(const ValueKey('agent-voice-0')))
            .value,
        const TtsVoice(name: 'Voice A', locale: 'en-US'),
      );
      expect(
        tester
            .widget<DropdownButton<double>>(
                find.byKey(const ValueKey('agent-speed-0')))
            .value,
        1.5,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('agent-name-1')))
            .controller!
            .text,
        'Bob',
      );
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-model-1')))
            .selected,
        'm2',
      );
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-variant-1')))
            .selected,
        'low',
      );
      expect(
        tester
            .widget<DropdownButton<TtsVoice?>>(
                find.byKey(const ValueKey('agent-voice-1')))
            .value,
        const TtsVoice(name: 'Voice B', locale: 'en-GB'),
      );
      expect(
        tester
            .widget<DropdownButton<double>>(
                find.byKey(const ValueKey('agent-speed-1')))
            .value,
        0.75,
      );
      expect(
        tester
            .widget<SegmentedButton<TurnOrder>>(
                find.byType(SegmentedButton<TurnOrder>))
            .selected,
        {TurnOrder.random},
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('wait-field')))
            .controller!
            .text,
        '9',
      );
      expect(
        tester
            .widget<SwitchListTile>(
                find.byKey(const ValueKey('web-search-toggle')))
            .value,
        isTrue,
      );
    });

    testWidgets('loading a scenario without models keeps the saved agent',
        (tester) async {
      _enlargeSurface(tester);
      RunConfig? saved;
      final scenario = SavedScenario(
        id: 's1',
        name: 'Offline',
        config: RunConfig(
          agents: [
            AgentConfig(name: 'Alice', model: 'm1', variant: 'high'),
          ],
        ),
      );
      await tester.pumpWidget(_wrap(SetupPanel(
        modelIds: const [],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
        scenarios: [scenario],
        onSaveScenario: (_, config) => saved = config,
      )));
      await tester.tap(find.byKey(const ValueKey('scenario-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Offline').last);
      await tester.pumpAndSettle();

      // No catalog yet: saving again must not silently wipe the model.
      await tester.tap(find.byKey(const ValueKey('scenario-save')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      // The exact id survives even with no catalog to resolve against.
      expect(saved!.agents.single.model, 'm1#high');
      expect(saved!.agents.single.variant, 'high');
      expect(saved!.agents.single.wireModel, 'm1#high');
      expect(saved!.agents.single.name, 'Alice');
    });

    testWidgets('a loaded scenario reappears when the catalog arrives',
        (tester) async {
      _enlargeSurface(tester);
      final scenario = SavedScenario(
        id: 's1',
        name: 'Offline',
        config: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1', variant: 'high')],
        ),
      );
      Widget build(List<String> ids) => _wrap(SetupPanel(
            modelIds: ids,
            hasEndpoint: true,
            onOpenSettings: () {},
            onStart: (_) {},
            scenarios: [scenario],
          ));

      await tester.pumpWidget(build(const []));
      await tester.tap(find.byKey(const ValueKey('scenario-dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Offline').last);
      await tester.pumpAndSettle();

      // Catalog arrives later: the row re-clamps onto the saved model.
      await tester.pumpWidget(build(const ['m1#high']));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-model-0')))
            .selected,
        'm1',
      );
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-variant-0')))
            .selected,
        'high',
      );
    });

    testWidgets('saving captures every agent field', (tester) async {
      _enlargeSurface(tester);
      RunConfig? saved;
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [
            AgentConfig(
              name: ' Alice ',
              model: 'm1',
              variant: 'high',
              voiceName: 'Voice A',
              voiceLocale: 'en-US',
              voiceSpeed: 1.5,
            ),
            AgentConfig(
              name: 'Bob',
              model: 'm2',
              variant: 'low',
              voiceName: 'Voice B',
              voiceLocale: 'en-GB',
              voiceSpeed: 0.75,
            ),
          ],
        ),
        modelIds: const ['m1#high', 'm2#low'],
        voices: const [
          TtsVoice(name: 'Voice A', locale: 'en-US'),
          TtsVoice(name: 'Voice B', locale: 'en-GB'),
        ],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
        onSaveScenario: (_, config) => saved = config,
      )));
      await tester.tap(find.byKey(const ValueKey('scenario-save')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('scenario-name')), 'Snapshot');
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();

      expect(saved!.agents, hasLength(2));
      final first = saved!.agents[0];
      expect(first.name, 'Alice'); // trimmed
      expect(first.model, 'm1#high'); // exact pulled id
      expect(first.variant, 'high');
      expect(first.wireModel, 'm1#high');
      expect(first.voiceName, 'Voice A');
      expect(first.voiceLocale, 'en-US');
      expect(first.voiceSpeed, 1.5);
      final second = saved!.agents[1];
      expect(second.name, 'Bob');
      expect(second.model, 'm2#low');
      expect(second.variant, 'low');
      expect(second.wireModel, 'm2#low');
      expect(second.voiceName, 'Voice B');
      expect(second.voiceLocale, 'en-GB');
      expect(second.voiceSpeed, 0.75);
    });

    testWidgets('a colon variant can be picked and is saved exactly',
        (tester) async {
      _enlargeSurface(tester);
      RunConfig? started;
      await tester.pumpWidget(_wrap(SetupPanel(
        modelIds: const ['deepseek-r1:free', 'deepseek-r1:paid', 'other'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (config) => started = config,
      )));

      await tester.tap(find.byKey(const ValueKey('agent-model-0')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('agent-model-0-deepseek-r1')).last);
      await tester.pumpAndSettle();

      // The variant control exists for a ':'-separated id.
      expect(find.byKey(const ValueKey('agent-variant-0')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('agent-variant-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('agent-variant-0-paid')));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Start simulation'));
      expect(started!.agents.single.model, 'deepseek-r1:paid');
      expect(started!.agents.single.variant, 'paid');
      expect(started!.agents.single.wireModel, 'deepseek-r1:paid');
    });

    testWidgets('model search filters by substring and selects',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        modelIds: const ['deepseek-r1:free', 'free-user/model', 'llama-3'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      await tester.tap(find.byKey(const ValueKey('agent-model-0')));
      await tester.pumpAndSettle();

      // Empty query shows all models.
      expect(find.byKey(const ValueKey('agent-model-0-deepseek-r1')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('agent-model-0-free-user/model')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('agent-model-0-llama-3')), findsOneWidget);

      // Case-insensitive substring anywhere, not prefix-only.
      await tester.enterText(
          find.byKey(const ValueKey('agent-model-search-0')), 'FREE');
      await tester.pump();
      expect(find.byKey(const ValueKey('agent-model-0-deepseek-r1')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('agent-model-0-free-user/model')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('agent-model-0-llama-3')), findsNothing);

      // Empty state.
      await tester.enterText(
          find.byKey(const ValueKey('agent-model-search-0')), 'zzz');
      await tester.pump();
      expect(find.text('No models match'), findsOneWidget);

      // Selecting a filtered entry updates the row.
      await tester.enterText(
          find.byKey(const ValueKey('agent-model-search-0')), 'llama');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('agent-model-0-llama-3')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SearchableDropdown<String>>(
                find.byKey(const ValueKey('agent-model-0')))
            .selected,
        'llama-3',
      );
    });

    testWidgets('each agent row keeps its own search', (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        modelIds: const ['m1', 'm2'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('agent-model-0')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('agent-model-search-0')), 'm2');
      await tester.pump();
      expect(find.byKey(const ValueKey('agent-model-0-m1')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('agent-model-1')));
      await tester.pumpAndSettle();
      // The second row is unfiltered.
      expect(find.byKey(const ValueKey('agent-model-1-m1')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-model-1-m2')), findsOneWidget);
    });

    testWidgets('web search toggle is disabled without a Google key',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      expect(
        tester
            .widget<SwitchListTile>(
                find.byKey(const ValueKey('web-search-toggle')))
            .onChanged,
        isNull,
      );
      expect(
        find.text('Add a Google API key and search engine ID in settings'),
        findsOneWidget,
      );
    });

    testWidgets('web search toggle is emitted in the RunConfig',
        (tester) async {
      _enlargeSurface(tester);
      RunConfig? started;
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1'],
        hasEndpoint: true,
        webSearchAvailable: true,
        onOpenSettings: () {},
        onStart: (config) => started = config,
      )));
      await tester.tap(find.byKey(const ValueKey('web-search-toggle')));
      await tester.pump();
      await tester.tap(find.text('Start simulation'));
      expect(started!.webSearchEnabled, isTrue);
    });

    testWidgets('enhance wand is disabled without models', (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const [],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
        onEnhanceInstructions: (_, _, _) async => null,
      )));
      expect(
        tester
            .widget<IconButton>(
                find.byKey(const ValueKey('enhance-instructions')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('enhance wand rewrites the instructions and reports the model',
        (tester) async {
      _enlargeSurface(tester);
      String? sentInstructions;
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          environmentInstructions: 'be nice',
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
        onEnhanceInstructions: (instructions, names, order) async {
          sentInstructions = instructions;
          expect(names, ['Alice']);
          expect(order, TurnOrder.sequential);
          return const EnhanceResult(text: 'Improved.', model: 'm1');
        },
      )));
      await tester.tap(find.byKey(const ValueKey('enhance-instructions')));
      await tester.pump();
      await tester.pump();
      expect(sentInstructions, 'be nice');
      expect(find.text('Improved.'), findsOneWidget);
      expect(find.text('Enhanced with m1'), findsOneWidget);
    });

    testWidgets('enhance failure shows the error snackbar', (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
        onEnhanceInstructions: (_, _, _) async => null,
      )));
      await tester.tap(find.byKey(const ValueKey('enhance-instructions')));
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Could not enhance instructions - check endpoint and key'),
        findsOneWidget,
      );
    });

    testWidgets('shows a hint when no TTS voices are available',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SetupPanel(
        initialConfig: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
        ),
        modelIds: const ['m1'],
        hasEndpoint: true,
        onOpenSettings: () {},
        onStart: (_) {},
      )));
      expect(find.byKey(const ValueKey('agent-voice-0')), findsNothing);
      expect(find.text('No TTS voices found'), findsOneWidget);
    });
  });

  group('SettingsSheet', () {
    testWidgets('pull models stays disabled until endpoint and key are filled',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
      )));

      FilledButton pullButton() => tester.widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Pull models'),
          );
      expect(pullButton().onPressed, isNull);

      await tester.enterText(find.byType(TextField).at(0), 'https://x/v1');
      await tester.pump();
      expect(pullButton().onPressed, isNull);

      await tester.enterText(find.byType(TextField).at(1), 'key');
      await tester.pump();
      expect(pullButton().onPressed, isNotNull);
    });

    testWidgets('appearance control reflects and updates the theme mode',
        (tester) async {
      _enlargeSurface(tester);
      final mode = ValueNotifier<ThemeMode>(ThemeMode.dark);
      addTearDown(mode.dispose);
      ThemeMode? saved;
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
        themeMode: mode,
        onThemeModeChanged: (value) async => saved = value,
      )));

      SegmentedButton<ThemeMode> control() =>
          tester.widget<SegmentedButton<ThemeMode>>(
              find.byType(SegmentedButton<ThemeMode>));
      expect(control().selected, {ThemeMode.dark});

      await tester.tap(find.text('Light'));
      await tester.pump();
      expect(mode.value, ThemeMode.light);
      expect(saved, ThemeMode.light);
      expect(control().selected, {ThemeMode.light});
    });

    testWidgets('search check is disabled until key and engine id are typed',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
      )));
      FilledButton checkButton() => tester.widget<FilledButton>(
            find.byKey(const ValueKey('google-check')),
          );
      expect(checkButton().onPressed, isNull);

      await tester.enterText(
          find.byKey(const ValueKey('google-key-field')), 'google-key');
      await tester.pump();
      expect(checkButton().onPressed, isNull);

      await tester.enterText(
          find.byKey(const ValueKey('google-cx-field')), 'engine-id');
      await tester.pump();
      expect(checkButton().onPressed, isNotNull);
    });

    testWidgets('checking a google search key shows the result',
        (tester) async {
      _enlargeSurface(tester);
      String? checkedKey;
      String? checkedCx;
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialGoogleApiKey: 'google-key',
        initialGoogleCx: 'engine-id',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
        validateSearch: (apiKey, cx) async {
          checkedKey = apiKey;
          checkedCx = cx;
          return const WebSearchKeyCheck(
              WebSearchKeyStatus.valid, 'Key is valid');
        },
      )));
      await tester.tap(find.byKey(const ValueKey('google-check')));
      await tester.pump();
      await tester.pump();
      expect(checkedKey, 'google-key');
      expect(checkedCx, 'engine-id');
      expect(find.text('Key is valid'), findsOneWidget);
    });

    testWidgets('the status text comes from the validator', (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialGoogleApiKey: 'google-key',
        initialGoogleCx: 'engine-id',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
        validateSearch: (_, _) async => const WebSearchKeyCheck(
            WebSearchKeyStatus.rateLimited, 'custom quota detail'),
      )));
      await tester.tap(find.byKey(const ValueKey('google-check')));
      await tester.pump();
      await tester.pump();
      expect(find.text('custom quota detail'), findsOneWidget);
    });

    testWidgets('a throwing validator shows a network error and re-enables',
        (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialGoogleApiKey: 'google-key',
        initialGoogleCx: 'engine-id',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
        validateSearch: (_, _) async => throw Exception('boom'),
      )));
      await tester.tap(find.byKey(const ValueKey('google-check')));
      await tester.pump();
      await tester.pump();
      expect(find.text('Could not reach Google'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('google-check')))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('editing clears an already shown result', (tester) async {
      _enlargeSurface(tester);
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialGoogleApiKey: 'google-key',
        initialGoogleCx: 'engine-id',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
        validateSearch: (_, _) async =>
            const WebSearchKeyCheck(WebSearchKeyStatus.valid, 'Key is valid'),
      )));
      await tester.tap(find.byKey(const ValueKey('google-check')));
      await tester.pump();
      await tester.pump();
      expect(find.text('Key is valid'), findsOneWidget);

      await tester.enterText(
          find.byKey(const ValueKey('google-key-field')), 'other-key');
      await tester.pump();
      expect(find.text('Key is valid'), findsNothing);
    });

    testWidgets('the check button stays disabled while a check runs',
        (tester) async {
      _enlargeSurface(tester);
      final gate = Completer<WebSearchKeyCheck>();
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialGoogleApiKey: 'google-key',
        initialGoogleCx: 'engine-id',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
        validateSearch: (_, _) => gate.future,
      )));
      await tester.tap(find.byKey(const ValueKey('google-check')));
      await tester.pump();
      expect(find.text('Checking...'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('google-check')))
            .onPressed,
        isNull,
      );

      gate.complete(
          const WebSearchKeyCheck(WebSearchKeyStatus.valid, 'Key is valid'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Key is valid'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('google-check')))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('a result for an edited key is discarded', (tester) async {
      _enlargeSurface(tester);
      final gate = Completer<WebSearchKeyCheck>();
      await tester.pumpWidget(_wrap(SettingsSheet(
        initialEndpoint: '',
        initialApiKey: '',
        initialGoogleApiKey: 'google-key',
        initialGoogleCx: 'engine-id',
        initialModelIds: const [],
        onSave: (_, _) async {},
        onModels: (_) {},
        validateSearch: (_, _) => gate.future,
      )));
      await tester.tap(find.byKey(const ValueKey('google-check')));
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('google-key-field')), 'other-key');
      await tester.pump();
      gate.complete(
          const WebSearchKeyCheck(WebSearchKeyStatus.valid, 'Key is valid'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Key is valid'), findsNothing);
    });

    testWidgets('search settings are saved as they change', (tester) async {
      _enlargeSurface(tester);
      final savedKeys = <String>[];
      final savedCx = <String>[];
      Future<void> saveKey(String key) async => savedKeys.add(key);
      Future<void> saveCx(String cx) async => savedCx.add(cx);

      Future<void> pumpSheet(String key, String cx) => tester.pumpWidget(_wrap(
            SettingsSheet(
              initialEndpoint: '',
              initialApiKey: '',
              initialGoogleApiKey: key,
              initialGoogleCx: cx,
              initialModelIds: const [],
              onSave: (_, _) async {},
              onModels: (_) {},
              onSaveGoogleApiKey: saveKey,
              onSaveGoogleCx: saveCx,
            ),
          ));

      // Untouched: nothing written.
      await pumpSheet('old-key', 'old-cx');
      await tester.pumpWidget(const SizedBox());
      expect(savedKeys, isEmpty);
      expect(savedCx, isEmpty);

      // Only the edited field is written, right away.
      await pumpSheet('old-key', 'old-cx');
      await tester.enterText(
          find.byKey(const ValueKey('google-key-field')), 'new-key');
      await tester.pump();
      expect(savedKeys, ['new-key']);
      expect(savedCx, isEmpty);

      // Clearing persists the empty value.
      await tester.enterText(find.byKey(const ValueKey('google-key-field')), '');
      await tester.pump();
      expect(savedKeys, ['new-key', '']);

      await tester.enterText(
          find.byKey(const ValueKey('google-cx-field')), 'new-cx');
      await tester.pump();
      expect(savedCx, ['new-cx']);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('StatusBar', () {
    testWidgets('renders waiting text', (tester) async {
      await tester.pumpWidget(_wrap(const StatusBar(
        status: EngineStatus.waiting,
        agentName: 'Alice',
        seconds: 7,
      )));
      expect(find.text('Next: Alice in 7s'), findsOneWidget);
    });

    testWidgets('renders retrying text', (tester) async {
      await tester.pumpWidget(_wrap(const StatusBar(
        status: EngineStatus.retrying,
        agentName: 'Bob',
        seconds: 5,
        retryAttempt: 2,
        detail: '429 Too Many Requests',
      )));
      expect(
        find.text('429 Too Many Requests - retry in 5s (attempt 2)'),
        findsOneWidget,
      );
    });
  });

  group('isRtlText', () {
    test('detects RTL scripts from the first strong character', () {
      expect(isRtlText('مرحبا'), isTrue);
      expect(isRtlText('שלום'), isTrue);
    });

    test('detects LTR text', () {
      expect(isRtlText('Hello'), isFalse);
      expect(isRtlText('hello مرحبا'), isFalse);
    });

    test('skips neutral leading characters', () {
      expect(isRtlText(''), isFalse);
      expect(isRtlText('123!?'), isFalse);
      expect(isRtlText('123 مرحبا'), isTrue);
      expect(isRtlText('١٢٣ hello'), isFalse);
      expect(isRtlText('\uFEFFHello'), isFalse);
    });
  });

  group('motionDuration', () {
    testWidgets('collapses to zero when animations are disabled',
        (tester) async {
      late Duration normal;
      late Duration reduced;
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (context) {
          normal = motionDuration(context, const Duration(milliseconds: 250));
          return MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: Builder(builder: (context) {
              reduced =
                  motionDuration(context, const Duration(milliseconds: 250));
              return const SizedBox();
            }),
          );
        }),
      ));
      expect(normal, const Duration(milliseconds: 250));
      expect(reduced, Duration.zero);
    });
  });

  group('MessageBubble', () {
    testWidgets('renders agent name, text and timestamp', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: 'Hello there',
        at: DateTime(2026, 1, 2, 12, 5),
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.text('Alice'), findsOneWidget);
      final textFinder = find.textContaining('Hello there', findRichText: true);
      expect(textFinder, findsOneWidget);
      expect(
        Directionality.of(tester.element(textFinder)),
        TextDirection.ltr,
      );
      expect(find.text('12:05'), findsOneWidget);
    });

    testWidgets('renders markdown without literal markup', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: 'This is **bold** text',
        at: DateTime(2026, 1, 2, 12, 5),
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.textContaining('bold', findRichText: true), findsOneWidget);
      expect(find.textContaining('**', findRichText: true), findsNothing);
    });

    testWidgets('blocks remote images from model output', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: '![pixel](https://example.com/pixel.png)',
        at: DateTime(2026, 1, 2, 12, 5),
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('falls back for undecodable data images', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: '![broken](data:image/png;base64,AAAA)',
        at: DateTime(2026, 1, 2, 12, 5),
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('broken'), findsOneWidget);
    });

    testWidgets('malformed data image URIs do not throw', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: '![bad](data:image/png;base64,!!!not-base64!!!)',
        at: DateTime(2026, 1, 2, 12, 5),
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(tester.takeException(), isNull);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('renders Arabic message right-to-left', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: 'مرحبا بالعالم',
        at: DateTime(2026, 1, 2, 12, 5),
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      final textFinder = find.textContaining('مرحبا', findRichText: true);
      expect(textFinder, findsOneWidget);
      expect(Directionality.of(tester.element(textFinder)), TextDirection.rtl);
    });

    testWidgets('renders error lines', (tester) async {
      final message = ChatMessage(text: 'Something failed', isError: true);
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.text('Something failed'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
    });

    testWidgets('renders steer messages as a human directive',
        (tester) async {
      final message = ChatMessage(text: 'focus on pricing', isSteer: true);
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.text('You'), findsOneWidget);
      expect(find.text('focus on pricing'), findsOneWidget);
      expect(find.byType(CircleAvatar), findsNothing);
    });

    testWidgets('a targeted steer shows the only-for label', (tester) async {
      await tester.pumpWidget(_wrap(MessageBubble(
        message: ChatMessage(
          text: 'summarize',
          isSteer: true,
          targetedAgentName: 'Alice',
        ),
        accent: Colors.purple,
      )));
      expect(find.text('Only @Alice'), findsOneWidget);

      await tester.pumpWidget(_wrap(MessageBubble(
        message: ChatMessage(text: 'summarize', isSteer: true),
        accent: Colors.purple,
      )));
      expect(find.textContaining('Only @'), findsNothing);
    });

    testWidgets('inner thought is collapsed until tapped', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: 'Hello',
        innerThought: 'Hmm, careful',
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.text('Inner thought'), findsOneWidget);
      expect(find.text('Hmm, careful'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('inner-thought-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('inner-thought-panel')), findsOneWidget);
      expect(find.text('Hmm, careful'), findsOneWidget);
    });

    testWidgets('a leaked marker is hidden in the bubble', (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: 'Hello\n[Your private earlier thought]: secret',
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.textContaining('Hello', findRichText: true), findsOneWidget);
      expect(find.textContaining('secret', findRichText: true), findsNothing);

      // The current marker form is filtered too.
      await tester.pumpWidget(_wrap(MessageBubble(
        message: ChatMessage(
          agentName: 'Alice',
          text: 'Hello\nnote to self: secret',
        ),
        accent: Colors.purple,
      )));
      expect(find.textContaining('Hello', findRichText: true), findsOneWidget);
      expect(find.textContaining('secret', findRichText: true), findsNothing);
    });

    testWidgets('no thought chip without a thought', (tester) async {
      final message = ChatMessage(agentName: 'Alice', text: 'Hello');
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      expect(find.text('Inner thought'), findsNothing);
    });

    testWidgets('bubble corners tuck toward the speaker side',
        (tester) async {
      BorderRadius radiusOf(WidgetTester tester, Finder content) {
        final container = tester.widget<Container>(
          find.ancestor(of: content, matching: find.byType(Container)).first,
        );
        return (container.decoration! as BoxDecoration).borderRadius!
            as BorderRadius;
      }

      await tester.pumpWidget(_wrap(MessageBubble(
        message: ChatMessage(agentName: 'Alice', text: 'Hello'),
        accent: Colors.purple,
      )));
      expect(
        radiusOf(tester, find.byType(MarkdownBody)).bottomLeft,
        const Radius.circular(4),
      );

      // RTL text mirrors the incoming tail.
      await tester.pumpWidget(_wrap(MessageBubble(
        message: ChatMessage(agentName: 'Alice', text: 'مرحبا'),
        accent: Colors.purple,
      )));
      final incomingRtl = radiusOf(tester, find.byType(MarkdownBody));
      expect(incomingRtl.bottomRight, const Radius.circular(4));
      expect(incomingRtl.bottomLeft, const Radius.circular(16));

      await tester.pumpWidget(_wrap(MessageBubble(
        message: ChatMessage(text: 'steer', isSteer: true),
        accent: Colors.purple,
      )));
      final steer = radiusOf(tester, find.byType(SelectableText));
      expect(steer.bottomRight, const Radius.circular(4));
      expect(steer.bottomLeft, const Radius.circular(16));

      // The steer bubble stays pinned right, so an RTL steer keeps its tail
      // on the right too.
      await tester.pumpWidget(_wrap(MessageBubble(
        message: ChatMessage(text: 'مرحبا steer', isSteer: true),
        accent: Colors.purple,
      )));
      final steerRtl = radiusOf(tester, find.byType(SelectableText));
      expect(steerRtl.bottomRight, const Radius.circular(4));
      expect(steerRtl.bottomLeft, const Radius.circular(16));
    });

    testWidgets('entrance animation runs only when animate is true',
        (tester) async {
      final message = ChatMessage(
        agentName: 'Alice',
        text: 'Hello',
        at: DateTime(2026, 1, 2, 12, 5),
      );
      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple, animate: false),
      ));
      final static = tester.widget<TweenAnimationBuilder<double>>(
          find.byType(TweenAnimationBuilder<double>));
      expect(static.duration, Duration.zero);
      expect(static.tween.begin, 1);

      await tester.pumpWidget(_wrap(
        MessageBubble(message: message, accent: Colors.purple),
      ));
      final animated = tester.widget<TweenAnimationBuilder<double>>(
          find.byType(TweenAnimationBuilder<double>));
      expect(animated.duration, const Duration(milliseconds: 250));
      expect(animated.tween.begin, 0);
    });
  });

  group('HomeScreen', () {
    testWidgets('loads an injected store and shows the setup panel',
        (tester) async {
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('AI TALKS'), findsOneWidget);
      expect(find.byType(SetupPanel), findsOneWidget);
    });

    testWidgets('start enters the chat and new run returns to setup',
        (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      await store.setEndpoint('https://x/v1');
      await store.setApiKey('key');
      await store.setModels(['m1']);

      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Start simulation'));
      await tester.pump();
      // The test HttpClient answers 400, so the run ends with an error line.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();

      expect(find.byType(MessageBubble), findsOneWidget);
      expect(find.text('New run'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('steer-field')))
            .enabled,
        isFalse,
      );

      await tester.tap(find.text('New run'));
      await tester.pumpAndSettle();
      expect(find.byType(SetupPanel), findsOneWidget);
    });

    testWidgets('sending a steer adds it to the transcript', (tester) async {
      final keepAlive = await _pumpRunningHome(tester);

      final field = find.byKey(const ValueKey('steer-field'));
      expect(tester.widget<TextField>(field).enabled, isTrue);
      await tester.enterText(field, 'focus on pricing');
      await tester.tap(find.byKey(const ValueKey('steer-send')));
      await tester.pump();

      expect(find.text('You'), findsOneWidget);
      expect(find.text('focus on pricing'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);

      // Dispose while the run is active: keep-alive must be stopped.
      await tester.pumpWidget(const SizedBox());
      expect(keepAlive.stops, 1);
    });

    testWidgets('backdrop color changes with each new message', (tester) async {
      await _pumpRunningHome(tester);
      final before = _backdropTarget(tester);

      await tester.enterText(find.byKey(const ValueKey('steer-field')), 'next');
      await tester.tap(find.byKey(const ValueKey('steer-send')));
      await tester.pump();

      expect(_backdropTarget(tester), isNot(equals(before)));
      expect(
        _backdropWidget(tester).duration,
        const Duration(milliseconds: 400),
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('backdrop keeps its color under reduced motion',
        (tester) async {
      await _pumpRunningHome(tester, reduceMotion: true);
      final before = _backdropTarget(tester);

      await tester.enterText(find.byKey(const ValueKey('steer-field')), 'next');
      await tester.tap(find.byKey(const ValueKey('steer-send')));
      await tester.pump();

      // Android battery saver sets disableAnimations: the message lands but
      // the backdrop keeps its current color instead of rotating.
      expect(find.text('next'), findsOneWidget);
      expect(_backdropWidget(tester).duration, Duration.zero);
      expect(_backdropTarget(tester), equals(before));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('drawer lists newest first and opens a conversation',
        (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      final conversations = ConversationStore.open();
      await conversations.upsert(Conversation(
        id: 'old',
        title: 'Older',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        config: RunConfig(agents: [AgentConfig(name: 'Alice', model: 'm1')]),
        messages: [
          ChatMessage(
            agentName: 'Alice',
            text: 'old message',
            at: DateTime(2026, 1, 1),
          ),
        ],
      ));
      await conversations.upsert(Conversation(
        id: 'new',
        title: 'Newer',
        createdAt: DateTime(2026, 1, 2),
        updatedAt: DateTime(2026, 1, 2),
        config: RunConfig(agents: [AgentConfig(name: 'Bob', model: 'm1')]),
        messages: [
          ChatMessage(
            agentName: 'Bob',
            text: 'new message',
            at: DateTime(2026, 1, 2),
          ),
        ],
      ));

      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
          conversations: conversations,
        ),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      expect(find.text('Newer'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Newer')).dy,
        lessThan(tester.getTopLeft(find.text('Older')).dy),
      );

      await tester.tap(find.text('Older'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('old message', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('opening a conversation replaces the cached bubbles',
        (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      await store.setEndpoint('https://x/v1');
      await store.setApiKey('key');
      await store.setModels(['m1']);
      final conversations = ConversationStore.open();
      await conversations.upsert(Conversation(
        id: 'c1',
        title: 'Saved',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        config: RunConfig(agents: [AgentConfig(name: 'Bob', model: 'm1')]),
        messages: [
          ChatMessage(
            agentName: 'Bob',
            text: 'saved message',
            at: DateTime(2026, 1, 1),
          ),
        ],
      ));

      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
          conversations: conversations,
        ),
      ));
      await tester.pumpAndSettle();

      // One error message, so the saved conversation has the same count.
      await tester.tap(find.text('Start simulation'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('saved message', findRichText: true),
        findsNothing,
      );

      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('saved message', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('continue reports a missing endpoint instead of crashing',
        (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load(); // no endpoint
      final conversations = ConversationStore.open();
      await conversations.upsert(Conversation(
        id: 'c1',
        title: 'Saved',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        config: RunConfig(agents: [AgentConfig(name: 'Bob', model: 'm1')]),
        messages: [
          ChatMessage(
            agentName: 'Bob',
            text: 'saved message',
            at: DateTime(2026, 1, 1),
          ),
        ],
      ));

      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
          conversations: conversations,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Saved'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('continue-run')));
      await tester.pump();
      expect(find.textContaining('Could not continue'), findsOneWidget);
    });

    testWidgets('a run is auto-saved as a conversation', (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      await store.setEndpoint('https://x/v1');
      await store.setApiKey('key');
      await store.setModels(['m1']);
      final conversations = ConversationStore.open();

      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
          conversations: conversations,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start simulation'));
      await tester.pump();
      // The test HttpClient answers 400, so the run ends right after.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      final saved = await conversations.listNewestFirst();
      expect(saved, hasLength(1));
      expect(saved.single.title, contains('Agent 1'));
      expect(saved.single.messages, hasLength(1)); // the error line
    });

    testWidgets('notification follows transcript, TTS, pause and toggle',
        (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      await store.setEndpoint('https://x/v1');
      await store.setApiKey('key');
      await store.setModels(['m1']);
      final tts = TtsService(tts: FakeTts());
      final keepAlive = FakeKeepAlive();

      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: tts,
          keepAlive: keepAlive,
          apiClientFactory: () => ApiClient(
            endpoint: 'https://x/v1',
            apiKey: 'k',
            httpClient: MockClient((_) async => http.Response(
                  jsonEncode({
                    'choices': [
                      {
                        'message': {'content': 'hello'},
                      },
                    ],
                  }),
                  200,
                )),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // Read-aloud on before the reply, so the TTS label is the real one.
      await tester.tap(find.byTooltip('Read messages aloud'));
      await tester.pump();

      await tester.tap(find.text('Start simulation'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));

      // The service starts with the initial text.
      expect(keepAlive.starts, 1);
      expect(keepAlive.updates.first.text, 'Simulation running');
      expect(keepAlive.updates.first.isPlaying, isTrue);

      // The reply is spoken, and its TTS label is what the notification shows.
      expect(tts.currentLabel.value, 'Agent 1: hello');
      expect(keepAlive.updates.last.text, 'Agent 1: hello');

      // Pause shows 'Paused' and flips the action; resume restores it.
      await tester.tap(find.byKey(const ValueKey('pause-resume')));
      await tester.pump();
      expect(keepAlive.updates.last.isPlaying, isFalse);
      expect(keepAlive.updates.last.text, 'Paused - Agent 1: hello');
      await tester.tap(find.byKey(const ValueKey('pause-resume')));
      await tester.pump();
      expect(keepAlive.updates.last.isPlaying, isTrue);

      // The notification's Pause/Play action drives the engine.
      keepAlive.onTogglePlayPause!();
      await tester.pump();
      expect(keepAlive.updates.last.isPlaying, isFalse);
      keepAlive.onTogglePlayPause!();
      await tester.pump();
      expect(keepAlive.updates.last.isPlaying, isTrue);

      // After the run ends the action is inert.
      await tester.tap(find.byKey(const ValueKey('stop-run')));
      await tester.pump();
      final updatesAfterStop = keepAlive.updates.length;
      keepAlive.onTogglePlayPause!();
      await tester.pump();
      expect(keepAlive.updates.length, updatesAfterStop);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('thoughts survive a steer and the saved conversation',
        (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      await store.setEndpoint('https://x/v1');
      await store.setApiKey('key');
      await store.setModels(['m1']);
      final conversations = ConversationStore.open();
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
          conversations: conversations,
          apiClientFactory: () => ApiClient(
            endpoint: 'https://x/v1',
            apiKey: 'k',
            httpClient: MockClient((_) async {
              calls++;
              final content = calls == 1
                  ? '{"reply":"r1","inner-thought":"thought one"}'
                  : '{"reply":"r2","inner-thought":"thought two"}';
              return http.Response(
                jsonEncode({
                  'choices': [
                    {
                      'message': {'content': content},
                    },
                  ],
                }),
                200,
              );
            }),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // Short wait so the second turn fires quickly.
      await tester.enterText(find.byKey(const ValueKey('wait-field')), '1');
      await tester.tap(find.text('Start simulation'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Inner thought'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('steer-field')), 'go on');
      await tester.tap(find.byKey(const ValueKey('steer-send')));
      await tester.pump();

      // Let the next turn run.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Inner thought'), findsNWidgets(2));
      final toggles = find.byKey(const ValueKey('inner-thought-toggle'));
      await tester.tap(toggles.first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('thought one'), findsOneWidget);
      await tester.tap(toggles.last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('thought two'), findsOneWidget);

      // An expanded thought stays expanded after a steer.
      await tester.enterText(
          find.byKey(const ValueKey('steer-field')), 'another steer');
      await tester.tap(find.byKey(const ValueKey('steer-send')));
      await tester.pump();
      expect(find.text('thought one'), findsOneWidget);
      // The newest bubble is rebuilt without its entrance wrapper: it must
      // not remount and collapse its expanded thought.
      expect(find.text('thought two'), findsOneWidget);

      // Conversation JSON keeps both.
      await tester.pumpWidget(const SizedBox());
      final saved = await conversations.listNewestFirst();
      final thoughts = [
        for (final message in saved.single.messages)
          if (message.innerThought != null) message.innerThought,
      ];
      expect(thoughts, ['thought one', 'thought two']);

      // Reopening the saved conversation restores both chips.
      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: FakeKeepAlive(),
          conversations: conversations,
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.menu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(saved.single.title).first);
      await tester.pumpAndSettle();
      expect(find.text('Inner thought'), findsNWidgets(2));
    });

    testWidgets('typing @ suggests agents and inserts the mention',
        (tester) async {
      await _pumpRunningHome(tester, extraAgents: 1);

      final field = find.byKey(const ValueKey('steer-field'));
      await tester.enterText(field, '@ag');
      await tester.pump();
      expect(find.byKey(const ValueKey('mention-Agent 1')), findsOneWidget);
      expect(find.byKey(const ValueKey('mention-Agent 2')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mention-Agent 2')));
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, '@Agent 2 ');
      expect(find.byKey(const ValueKey('mention-Agent 1')), findsNothing);

      // Mid-token caret: the whole token is replaced, not just @..caret.
      await tester.enterText(field, '@Agent 1 hello');
      final controller = tester.widget<TextField>(field).controller!;
      controller.selection = const TextSelection.collapsed(offset: 3);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('mention-Agent 2')));
      await tester.pump();
      expect(controller.text, '@Agent 2 hello');

      // An email address is not a mention.
      await tester.enterText(field, 'john@ag');
      await tester.pump();
      expect(find.byKey(const ValueKey('mention-Agent 1')), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('starts and stops background keep-alive with the run',
        (tester) async {
      _enlargeSurface(tester);
      _useInMemoryPrefs();
      final store = await SettingsStore.load();
      await store.setEndpoint('https://x/v1');
      await store.setApiKey('key');
      await store.setModels(['m1']);
      final keepAlive = FakeKeepAlive();

      await tester.pumpWidget(MaterialApp(
        home: HomeScreen(
          store: store,
          tts: TtsService(tts: FakeTts()),
          keepAlive: keepAlive,
        ),
      ));
      await tester.pumpAndSettle();
      expect(keepAlive.starts, 0);

      await tester.tap(find.text('Start simulation'));
      await tester.pump();
      expect(keepAlive.starts, 1);

      // The test HttpClient answers 400, so the run ends right after.
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      expect(keepAlive.stops, 1);
    });
  });
}