
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:ai_talks/api_client.dart';
import 'package:ai_talks/models.dart';
import 'package:ai_talks/simulation_engine.dart';
import 'package:ai_talks/tts_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class FakeTts extends FlutterTts {
  final List<String> spoken = [];
  final List<double> speechRates = [];

  @override
  Future<dynamic> speak(String text, {bool focus = false}) async {
    spoken.add(text);
    return 1;
  }

  @override
  Future<dynamic> setSpeechRate(double rate) async {
    speechRates.add(rate);
    return 1;
  }

  @override
  Future<dynamic> stop() async => 1;

  @override
  Future<dynamic> awaitSpeakCompletion(bool awaitCompletion) async => 1;

  @override
  void setCompletionHandler(VoidCallback callback) {}

  @override
  void setCancelHandler(VoidCallback callback) {}

  @override
  void setErrorHandler(ErrorHandler handler) {}
}

String toolCallResponse(String arguments) => jsonEncode({
      'choices': [
        {
          'message': {
            'role': 'assistant',
            'content': null,
            'tool_calls': [
              {
                'id': 'call_1',
                'type': 'function',
                'function': {'name': 'web_search', 'arguments': arguments},
              },
            ],
          },
        },
      ],
    });

Future<void> waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TurnPicker', () {
    test('sequential cycles in order, reset restarts at 0', () {
      final picker = TurnPicker();
      expect(
        [for (var i = 0; i < 5; i++) picker.next(3, TurnOrder.sequential)],
        [0, 1, 2, 0, 1],
      );
      picker.reset();
      expect(picker.next(3, TurnOrder.sequential), 0);
    });

    test('random stays in range, covers all indexes, never repeats', () {
      final picker = TurnPicker(random: Random(7));
      final seen = <int>{};
      int? previous;
      for (var i = 0; i < 200; i++) {
        final index = picker.next(3, TurnOrder.random);
        expect(index, inInclusiveRange(0, 2));
        expect(index, isNot(previous));
        previous = index;
        seen.add(index);
      }
      expect(seen, {0, 1, 2});
    });

    test('seedAfter continues round-robin for sequential order', () {
      final picker = TurnPicker();
      picker.seedAfter(1);
      expect(picker.next(3, TurnOrder.sequential), 2);
      expect(picker.next(3, TurnOrder.sequential), 0);
    });

    test('seedAfter never repeats the seeded agent in random order', () {
      final picker = TurnPicker(random: Random(3));
      picker.seedAfter(0); // Alice spoke last
      var previous = 0;
      for (var i = 0; i < 20; i++) {
        final index = picker.next(2, TurnOrder.random);
        expect(index, inInclusiveRange(0, 1));
        expect(index, isNot(previous));
        previous = index;
      }
    });

    test('random with a single agent keeps picking it', () {
      final picker = TurnPicker(random: Random(1));
      for (var i = 0; i < 5; i++) {
        expect(picker.next(1, TurnOrder.random), 0);
      }
    });
  });

  group('parseAgentReply', () {
    test('parses the two-part JSON', () {
      final (reply, thought) =
          parseAgentReply('{"reply":"Hi","inner-thought":"Be brief"}');
      expect(reply, 'Hi');
      expect(thought, 'Be brief');
    });

    test('accepts JSON without a thought', () {
      final (reply, thought) = parseAgentReply('{"reply":"Hi"}');
      expect(reply, 'Hi');
      expect(thought, isNull);
    });

    test('falls back to raw text for legacy or malformed output', () {
      expect(parseAgentReply('plain reply').$1, 'plain reply');
      expect(parseAgentReply('plain reply').$2, isNull);
      expect(
        parseAgentReply('{"thought":"no reply"}').$1,
        '{"thought":"no reply"}',
      );
      expect(parseAgentReply('{not json').$1, '{not json');
    });

    test('normalizes fields and rejects an empty reply', () {
      expect(
        parseAgentReply('{"reply":" Hi ","inner-thought":"  "}'),
        ('Hi', null),
      );
      expect(parseAgentReply('{"reply": 5}').$1, '{"reply": 5}');
      expect(parseAgentReply('42').$1, '42');
    });

    test('an empty reply never echoes the raw JSON thought', () {
      final (reply, thought) =
          parseAgentReply('{"reply":"  ","inner-thought":"secret"}');
      expect(reply, isEmpty);
      expect(reply, isNot(contains('secret')));
      expect(thought, 'secret');
    });

    test('a broken two-part JSON never exposes the thought', () {
      final (reply, thought) =
          parseAgentReply('{"reply":"Hi","inner-thought":"secret plan');
      expect(reply, 'Hi');
      expect(thought, 'secret plan');
      expect(reply, isNot(contains('secret')));

      final (noReply, noReplyThought) =
          parseAgentReply('{"inner-thought":"secret"}');
      expect(noReply, isEmpty);
      expect(noReplyThought, 'secret');
    });

    test('strips an echoed private marker from the reply', () {
      final content = jsonEncode({
        'reply': 'Hello\n[Your private earlier thought]: secret',
        'inner-thought': 't',
      });
      final (reply, thought) = parseAgentReply(content);
      expect(reply, 'Hello');
      expect(thought, 't');
    });

    test('a reply that is only a marker becomes the generic fallback', () {
      final content = jsonEncode({
        'reply': 'note to self: secret',
        'inner-thought': 't',
      });
      final (reply, thought) = parseAgentReply(content);
      expect(reply, '(continued)');
      expect(thought, 't');
    });

    test('raw text with a leaked marker is stripped too', () {
      expect(parseAgentReply('Sure\nnote to self: secret').$1, 'Sure');
      expect(
        parseAgentReply('[YOUR PRIVATE EARLIER THOUGHT]: secret').$1,
        '(continued)',
      );
    });

    test('recovers JSON embedded in prose', () {
      expect(
        parseAgentReply('Sure! {"reply":"Fenced","inner-thought":"t"} done'),
        ('Fenced', 't'),
      );
    });
  });

  group('buildChatPayload', () {
    final agents = [
      AgentConfig(name: 'Alice', model: 'm1'),
      AgentConfig(name: 'Bob', model: 'm2'),
    ];

    List<Map<String, String>> payloadFor(
      List<ChatMessage> transcript, {
      String environmentInstructions = '',
      AgentConfig? agent,
    }) =>
        buildChatPayload(
          agent: agent ?? agents.first,
          agents: agents,
          environmentInstructions: environmentInstructions,
          transcript: transcript,
        );

    test('empty transcript sends system prompt and start nudge', () {
      final payload = payloadFor(const []);
      expect(payload, hasLength(2));
      expect(payload.first['role'], 'system');
      final system = payload.first['content']!;
      expect(system,
          contains('You are Alice, one of 2 AI agents in a group conversation.'));
      expect(system, contains('Participants: Alice, Bob.'));
      expect(system, contains('Reply with your message only'));
      expect(system, isNot(contains('Environment instructions')));
      expect(payload.last,
          {'role': 'user', 'content': 'Start the conversation as Alice.'});
    });

    test('system prompt explains the transcript conventions', () {
      final system = payloadFor(const []).first['content']!;
      expect(system, contains('Transcript format:'));
      expect(
        system,
        contains('- Messages from other agents are user messages that start '
            'with "Name: ".'),
      );
      expect(
        system,
        contains('- Assistant messages are YOUR OWN earlier messages (they '
            'have no name prefix). They belong to you - never treat them as '
            'another agent, and never reply to yourself.'),
      );
      expect(
        system,
        contains('You are Alice on every turn, even when your own words '
            'appear earlier in the transcript.'),
      );
    });

    test('maps own messages to assistant and others to prefixed user', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Alice', text: 'hi all'),
        ChatMessage(agentName: 'Bob', text: 'hello'),
      ]);
      expect(payload[1], {'role': 'assistant', 'content': 'hi all'});
      expect(payload[2], {'role': 'user', 'content': 'Bob: hello'});
      expect(payload, hasLength(3));
    });

    test('excludes error lines, system lines and blank text', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Alice', text: 'hi'),
        ChatMessage(text: 'something broke', isError: true),
        ChatMessage(text: 'system line'),
        ChatMessage(agentName: 'Bob', text: '   '),
      ]);
      expect(payload, hasLength(3)); // system + Alice's line + continue nudge
      expect(payload[1], {'role': 'assistant', 'content': 'hi'});
      expect(payload.last['role'], 'user');
      expect(payload.last['content'], contains('Continue your own line'));
    });

    test('includes environment instructions when non-empty', () {
      final payload = payloadFor(const [], environmentInstructions: 'Be concise.');
      expect(payload.first['content'],
          contains('Environment instructions:\nBe concise.'));
    });

    test('adds continue nudge when the last visible message is the agent own',
        () {
      final payload = payloadFor([ChatMessage(agentName: 'Alice', text: 'part 1')]);
      expect(payload.last['role'], 'user');
      expect(
        payload.last['content'],
        'Your last message above is yours (you are Alice). Continue your own '
        'line - do not answer yourself as if you were another agent.',
      );
      expect(payload.last['content'], isNot(contains('Continue as Alice.')));
    });

    test('consecutive own messages both map to assistant role', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Alice', text: 'a1'),
        ChatMessage(agentName: 'Alice', text: 'a2'),
      ]);
      expect(payload[1], {'role': 'assistant', 'content': 'a1'});
      expect(payload[2], {'role': 'assistant', 'content': 'a2'});
      expect(payload.last['content'], contains('Continue your own line'));
    });

    test('steer messages are marked user directives, never assistant', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Alice', text: 'hi'),
        ChatMessage(text: 'focus on pricing', isSteer: true),
      ]);
      expect(payload, hasLength(4)); // system + Alice + steer + nudge
      expect(payload[2]['role'], 'user');
      expect(
        payload[2]['content'],
        '[Message from the human user - not an agent. Use it to steer the '
        'conversation]: focus on pricing',
      );
      expect(
        payload
            .where((line) => line['content']!.contains('focus on pricing'))
            .every((line) => line['role'] == 'user'),
        isTrue,
      );
    });

    test('inner thoughts stay private to their owner', () {
      final payload = payloadFor([
        ChatMessage(
          agentName: 'Alice',
          text: 'a1',
          innerThought: 'alice secret',
        ),
        ChatMessage(agentName: 'Bob', text: 'b1', innerThought: 'bob secret'),
      ], agent: agents.first); // Alice
      final contents = payload.map((line) => line['content']!).join('\n');
      expect(contents, contains('note to self: alice secret'));
      expect(contents, isNot(contains('bob secret')));
      // Bob's line is only his reply, never his thought.
      final bobLine =
          payload.firstWhere((line) => line['content'] == 'Bob: b1');
      expect(bobLine['role'], 'user');
    });

    test('keeps every own thought and drops others', () {
      final transcript = [
        ChatMessage(
          agentName: 'Alice',
          text: 'a1',
          innerThought: 'athought1',
        ),
        ChatMessage(agentName: 'Bob', text: 'b1', innerThought: 'bthought1'),
        ChatMessage(
          agentName: 'Alice',
          text: 'a2',
          innerThought: 'athought2',
        ),
      ];
      final forAlice = payloadFor(transcript, agent: agents.first);
      final aliceText = forAlice.map((line) => line['content']!).join('\n');
      expect(aliceText, contains('note to self: athought1'));
      expect(aliceText, contains('note to self: athought2'));
      expect(aliceText, isNot(contains('bthought1')));

      final forBob = payloadFor(transcript, agent: agents[1]);
      final bobText = forBob.map((line) => line['content']!).join('\n');
      expect(bobText, contains('note to self: bthought1'));
      expect(bobText, isNot(contains('athought1')));
      expect(bobText, isNot(contains('athought2')));
    });

    test('a targeted steer reaches only its agent', () {
      final steer = ChatMessage(
        text: 'summarize please',
        isSteer: true,
        targetedAgentName: 'Alice',
      );
      final forAlice = payloadFor([steer], agent: agents.first);
      expect(forAlice[1], {
        'role': 'user',
        'content': '[Message from the human user for you only - not an agent]: '
            'summarize please',
      });

      final forBob = payloadFor([steer], agent: agents[1]);
      expect(
        forBob.any((line) => line['content']!.contains('summarize please')),
        isFalse,
      );
      expect(forBob.last, {
        'role': 'user',
        'content': 'Start the conversation as Bob.',
      });
    });

    test('a targeted steer does not hide the continue nudge', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Alice', text: 'part 1'),
        ChatMessage(
          text: 'go on',
          isSteer: true,
          targetedAgentName: 'Alice',
        ),
      ], agent: agents.first);
      expect(payload.last['content'], contains('Continue your own line'));
    });

    test('a global steer reaches every agent', () {
      final steer = ChatMessage(text: 'be brief', isSteer: true);
      for (final agent in agents) {
        final payload = payloadFor([steer], agent: agent);
        expect(
          payload.any((line) => line['content']!.contains('be brief')),
          isTrue,
        );
        expect(
          payload.any((line) => line['content']!.contains('for you only')),
          isFalse,
        );
      }
    });

    test('multi-line thoughts are flattened in history', () {
      final payload = payloadFor([
        ChatMessage(
          agentName: 'Alice',
          text: 'a1',
          innerThought: 'plan A\nmore',
        ),
      ], agent: agents.first);
      final companion = payload.firstWhere(
        (line) => line['content']!.startsWith('note to self:'),
      );
      expect(companion['content'], 'note to self: plan A more');
    });

    test('a steer does not hide the consecutive-own nudge', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Alice', text: 'part 1'),
        ChatMessage(text: 'go on', isSteer: true),
      ], agent: agents.first);
      expect(payload.last['content'], contains('Continue your own line'));
      expect(payload.last['content'], isNot(contains('go on')));
    });

    test('a steer after another agent does not trigger a continue nudge', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Bob', text: 'b1'),
        ChatMessage(text: 'go on', isSteer: true),
      ], agent: agents.first);
      expect(payload.last['content'], contains('go on'));
      expect(payload.last['content'], isNot(contains('Continue your own line')));
    });

    test('a steer on an empty conversation still asks the agent to start', () {
      final payload = payloadFor([ChatMessage(text: 'hello', isSteer: true)]);
      expect(payload.last['content'], 'Start the conversation as Alice.');
    });

    test('all earlier messages of a re-picked agent stay assistant', () {
      final payload = payloadFor([
        ChatMessage(agentName: 'Alice', text: 'a1'),
        ChatMessage(agentName: 'Bob', text: 'b1'),
        ChatMessage(agentName: 'Alice', text: 'a2'),
      ]);
      expect(payload[1], {'role': 'assistant', 'content': 'a1'});
      expect(payload[2], {'role': 'user', 'content': 'Bob: b1'});
      expect(payload[3], {'role': 'assistant', 'content': 'a2'});
      expect(payload.last['content'], contains('Continue your own line'));
    });
  });

  group('SimulationEngine', () {
    Future<SimulationEngine> startWaitingEngine(List<String> names) async {
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async => http.Response(
                jsonEncode({
                  'choices': [
                    {
                      'message': {'content': 'reply'},
                    },
                  ],
                }),
                200,
              )),
        ),
        tts: TtsService(tts: FakeTts()),
      );
      addTearDown(engine.dispose);
      engine.start(RunConfig(
        agents: [
          for (final name in names) AgentConfig(name: name, model: 'm1'),
        ],
        waitBetweenCallsSeconds: 60,
      ));
      await waitUntil(() => engine.status == EngineStatus.waiting);
      return engine;
    }

    test(
        'runs turns, speaks without blocking, and ignores late results after stop',
        () async {
      final fakeTts = FakeTts();
      final tts = TtsService(tts: fakeTts);
      await tts.init();
      await tts.setEnabled(true);
      addTearDown(tts.dispose);

      var served = 0;
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((request) async {
            // Zero-delay hop so the WBC-0 loop yields to the event loop.
            await Future<void>.delayed(Duration.zero);
            served++;
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'reply $served'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: tts,
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [
          AgentConfig(name: 'Alice', model: 'm1'),
          AgentConfig(name: 'Bob', model: 'm2'),
        ],
        waitBetweenCallsSeconds: 0,
      ));
      expect(engine.status, EngineStatus.calling);
      expect(engine.activeAgentName, 'Alice');

      await waitUntil(() => engine.messages.length >= 2);

      expect(engine.messages.length, greaterThanOrEqualTo(2));
      expect(
        engine.messages.map((m) => m.agentName).toSet(),
        containsAll(['Alice', 'Bob']),
      );
      // The fake never completes an utterance, so exactly the first one was
      // spoken while many calls went through: TTS never blocks the engine.
      expect(fakeTts.spoken, hasLength(1));
      expect(fakeTts.spoken.single, startsWith('reply '));

      engine.stop();
      expect(engine.status, EngineStatus.idle);
      final count = engine.messages.length;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(engine.messages.length, count);
    });

    test('a two-part reply speaks only the reply', () async {
      final fakeTts = FakeTts();
      final tts = TtsService(tts: fakeTts);
      await tts.init();
      await tts.setEnabled(true);
      addTearDown(tts.dispose);
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async => http.Response(
                jsonEncode({
                  'choices': [
                    {
                      'message': {
                        'content':
                            '{"reply":"Hi there","inner-thought":"Keep it short"}',
                      },
                    },
                  ],
                }),
                200,
              )),
        ),
        tts: tts,
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 60,
      ));
      await waitUntil(() => engine.messages.isNotEmpty);

      expect(engine.messages.single.text, 'Hi there');
      expect(engine.messages.single.innerThought, 'Keep it short');
      expect(fakeTts.spoken, ['Hi there']); // never the thought
      engine.stop();
    });

    test('addSteer resolves @mentions to one agent', () async {
      final engine = await startWaitingEngine(['Agent', 'Agent 1']);

      engine.addSteer('@Agent 1 please summarize');
      expect(engine.messages.last.targetedAgentName, 'Agent 1');
      expect(engine.messages.last.text, 'please summarize');

      engine.addSteer('@agent 1 again'); // case-insensitive
      expect(engine.messages.last.targetedAgentName, 'Agent 1');
      expect(engine.messages.last.text, 'again');

      engine.addSteer('@Nobody hi'); // unknown: intact, global
      expect(engine.messages.last.targetedAgentName, isNull);
      expect(engine.messages.last.text, '@Nobody hi');

      engine.addSteer('@Agent @Agent 1 both'); // multiple: global
      expect(engine.messages.last.targetedAgentName, isNull);
      expect(engine.messages.last.text, '@Agent @Agent 1 both');

      engine.addSteer('@Agent 1, summarize'); // punctuation boundary
      expect(engine.messages.last.targetedAgentName, 'Agent 1');
      expect(engine.messages.last.text, 'summarize');

      engine.addSteer('@Agent 1'); // mention only: keep the original text
      expect(engine.messages.last.targetedAgentName, 'Agent 1');
      expect(engine.messages.last.text, '@Agent 1');

      engine.stop();
    });

    test('addSteer injects a directive without a turn or speech', () async {
      final fakeTts = FakeTts();
      final tts = TtsService(tts: fakeTts);
      await tts.init();
      await tts.setEnabled(true);
      addTearDown(tts.dispose);
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async => http.Response(
                jsonEncode({
                  'choices': [
                    {
                      'message': {'content': 'reply'},
                    },
                  ],
                }),
                200,
              )),
        ),
        tts: tts,
      );
      addTearDown(engine.dispose);

      // Idle: ignored.
      engine.addSteer('too early');
      expect(engine.messages, isEmpty);

      engine.start(RunConfig(
        agents: [
          AgentConfig(name: 'Alice', model: 'm1'),
          AgentConfig(name: 'Bob', model: 'm2'),
        ],
        waitBetweenCallsSeconds: 60,
      ));
      await waitUntil(() => engine.status == EngineStatus.waiting);
      final agentBefore = engine.activeAgentName;
      final spokenBefore = List<String>.of(fakeTts.spoken);
      var notified = 0;
      engine.addListener(() => notified++);

      engine.addSteer('  focus on pricing  ');

      expect(notified, greaterThan(0));
      expect(engine.messages.last.isSteer, isTrue);
      expect(engine.messages.last.text, 'focus on pricing');
      expect(engine.activeAgentName, agentBefore); // no turn taken
      expect(fakeTts.spoken, spokenBefore); // never spoken

      engine.addSteer('   ');
      expect(engine.messages.where((m) => m.isSteer), hasLength(1));
      engine.stop();
    });

    test('web search round feeds results back and keeps only final text',
        () async {
      final requests = <Map<String, dynamic>>[];
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((request) async {
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            if (requests.length == 1) {
              return http.Response(
                  toolCallResponse('{"query":"weather"}'), 200);
            }
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'It is sunny.'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
        webSearch: (query) async {
          expect(query, 'weather');
          return '1. Sunny - 25C (https://x)';
        },
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 60,
        webSearchEnabled: true,
      ));
      await waitUntil(() => engine.messages.isNotEmpty);

      expect(engine.messages.single.text, 'It is sunny.');
      expect(requests, hasLength(2));
      expect(requests.first['tools'] as List, hasLength(1));
      expect((requests[1]['messages'] as List).last, {
        'role': 'tool',
        'tool_call_id': 'call_1',
        'content': '1. Sunny - 25C (https://x)',
      });
      engine.stop();
    });

    test('a failed web search becomes a tool message and the run continues',
        () async {
      final requests = <Map<String, dynamic>>[];
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((request) async {
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            if (requests.length == 1) {
              return http.Response(
                  toolCallResponse('{"query":"weather"}'), 200);
            }
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'No data.'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
        webSearch: (_) async => throw Exception('offline'),
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 60,
        webSearchEnabled: true,
      ));
      await waitUntil(() => engine.messages.isNotEmpty);

      expect(engine.messages.single.text, 'No data.');
      final toolMessage = (requests[1]['messages'] as List).last as Map;
      expect(toolMessage['role'], 'tool');
      expect(toolMessage['content'], contains('Web search failed'));
      engine.stop();
    });

    test('two tool calls in one response both get tool replies', () async {
      final requests = <Map<String, dynamic>>[];
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((request) async {
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            if (requests.length == 1) {
              return http.Response(
                jsonEncode({
                  'choices': [
                    {
                      'message': {
                        'role': 'assistant',
                        'content': null,
                        'tool_calls': [
                          {
                            'id': 'call_1',
                            'type': 'function',
                            'function': {
                              'name': 'web_search',
                              'arguments': '{"query":"one"}',
                            },
                          },
                          {
                            'id': 'call_2',
                            'type': 'function',
                            'function': {
                              'name': 'web_search',
                              'arguments': '{"query":"two"}',
                            },
                          },
                        ],
                      },
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'Both done.'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
        webSearch: (query) async => 'results for $query',
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 60,
        webSearchEnabled: true,
      ));
      await waitUntil(() => engine.messages.isNotEmpty);

      expect(engine.messages.single.text, 'Both done.');
      final toolMessages = [
        for (final message in requests[1]['messages'] as List)
          if (message is Map && message['role'] == 'tool') message,
      ];
      expect(toolMessages, hasLength(2));
      expect(
        toolMessages.map((message) => message['tool_call_id']).toList(),
        ['call_1', 'call_2'],
      );
      engine.stop();
    });

    test('tool budget is capped and ends with the fallback answer', () async {
      final requests = <Map<String, dynamic>>[];
      var searches = 0;
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((request) async {
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'role': 'assistant',
                      'content': 'Let me search for that.',
                      'tool_calls': [
                        {
                          'id': 'call_1',
                          'type': 'function',
                          'function': {
                            'name': 'web_search',
                            'arguments': '{"query":"one"}',
                          },
                        },
                        {
                          'id': 'call_2',
                          'type': 'function',
                          'function': {
                            'name': 'web_search',
                            'arguments': '{"query":"two"}',
                          },
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
        webSearch: (_) async {
          searches++;
          return 'results';
        },
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 60,
        webSearchEnabled: true,
      ));
      await waitUntil(() => engine.messages.isNotEmpty);

      // The stale preamble is not spoken after the round cap.
      expect(
        engine.messages.single.text,
        'I could not finish that answer after searching the web.',
      );
      expect(requests, hasLength(4));
      expect(searches, 4); // 4 rounds x 2 calls, only 4 searches executed
      final skipped = [
        for (final request in requests)
          for (final message in request['messages'] as List)
            if (message is Map &&
                message['content'] ==
                    'Web search skipped: too many searches in one turn.')
              message,
      ];
      // Only round 3's skips were sent before the round cap ended the loop.
      expect(skipped, hasLength(2));
      engine.stop();
    });

    test('a 400 on tools falls back to a plain call', () async {
      final requests = <Map<String, dynamic>>[];
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((request) async {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            requests.add(body);
            if (body.containsKey('tools')) {
              return http.Response(
                  jsonEncode({
                    'error': {'message': 'tools unsupported'},
                  }),
                  400);
            }
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'Plain answer.'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
        webSearch: (_) async => 'never used',
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 60,
        webSearchEnabled: true,
      ));
      await waitUntil(() => engine.messages.isNotEmpty);

      expect(engine.messages.single.text, 'Plain answer.');
      expect(requests, hasLength(2));
      expect(requests.first.containsKey('tools'), isTrue);
      expect(requests.last.containsKey('tools'), isFalse);
      engine.stop();
    });

    test('pause freezes the countdown and no call happens while paused',
        () async {
      var requests = 0;
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async {
            requests++;
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'reply'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 1,
      ));
      await waitUntil(() => engine.status == EngineStatus.waiting);
      engine.pause();
      expect(engine.status, EngineStatus.paused);
      expect(engine.paused, isTrue);
      final frozen = engine.secondsUntilNextCall;

      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(requests, 1);
      expect(engine.status, EngineStatus.paused);
      expect(engine.secondsUntilNextCall, frozen);

      engine.resume();
      expect(engine.status, EngineStatus.waiting);
      await waitUntil(() => requests >= 2);
      engine.stop();
    });

    test('a paused in-flight result still enters the transcript', () async {
      final gate = Completer<void>();
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async {
            await gate.future;
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'late reply'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
        waitBetweenCallsSeconds: 60,
      ));
      expect(engine.status, EngineStatus.calling);
      engine.pause();
      expect(engine.status, EngineStatus.paused);

      gate.complete();
      await waitUntil(() => engine.messages.isNotEmpty);
      expect(engine.messages.single.text, 'late reply');
      expect(engine.status, EngineStatus.paused);
      expect(engine.running, isTrue);

      engine.resume();
      expect(engine.status, EngineStatus.waiting);
      engine.stop();
    });

    test('a non-retryable failure while paused ends the run', () async {
      final gate = Completer<void>();
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async {
            await gate.future;
            return http.Response('boom', 500);
          }),
        ),
        tts: TtsService(tts: FakeTts()),
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
      ));
      engine.pause();
      gate.complete();
      await waitUntil(() => !engine.running);

      expect(engine.paused, isFalse);
      expect(engine.status, EngineStatus.idle);
      expect(engine.messages.single.isError, isTrue);
    });

    test('continueRun fails cleanly without a valid endpoint', () {
      final engine = SimulationEngine(
        clientFactory: () => throw ArgumentError('Must be an http(s) URL'),
        tts: TtsService(tts: FakeTts()),
      );
      addTearDown(engine.dispose);
      engine.restore(
        config: RunConfig(agents: [AgentConfig(name: 'Alice', model: 'm1')]),
        messages: const [],
      );
      expect(() => engine.continueRun(), throwsArgumentError);
      expect(engine.running, isFalse);
    });

    test('restore keeps the transcript and continueRun resumes after it',
        () async {
      var requests = 0;
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async {
            requests++;
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'next reply'},
                  },
                ],
              }),
              200,
            );
          }),
        ),
        tts: TtsService(tts: FakeTts()),
      );
      addTearDown(engine.dispose);

      engine.restore(
        config: RunConfig(
          agents: [
            AgentConfig(name: 'Alice', model: 'm1'),
            AgentConfig(name: 'Bob', model: 'm1'),
          ],
          waitBetweenCallsSeconds: 60,
        ),
        messages: [ChatMessage(agentName: 'Alice', text: 'old')],
      );
      expect(engine.status, EngineStatus.idle);
      expect(engine.running, isFalse);
      expect(engine.messages.single.text, 'old');

      engine.continueRun();
      expect(engine.running, isTrue);
      expect(engine.activeAgentName, 'Bob'); // sequential continues after Alice
      await waitUntil(() => engine.messages.length >= 2);
      expect(engine.messages.last.text, 'next reply');
      expect(requests, 1);
      engine.stop();
    });

    test('retryable failure retries the same agent turn', () async {
      final tts = TtsService(tts: FakeTts());
      addTearDown(tts.dispose);
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async => http.Response(
                jsonEncode({
                  'error': {'message': 'slow down'},
                }),
                429,
              )),
        ),
        tts: tts,
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [
          AgentConfig(name: 'Alice', model: 'm1'),
          AgentConfig(name: 'Bob', model: 'm2'),
        ],
      ));
      await waitUntil(() => engine.status == EngineStatus.retrying);

      expect(engine.status, EngineStatus.retrying);
      expect(engine.retryAttempt, 1);
      expect(engine.retrySecondsRemaining, inInclusiveRange(1, 5));
      expect(engine.statusDetail, '429 Too Many Requests');
      expect(engine.activeAgentName, 'Alice'); // retry keeps the same turn

      engine.stop();
      expect(engine.status, EngineStatus.idle);
      expect(engine.retryAttempt, 0);
      expect(engine.activeAgentName, isNull);
    });

    test('non-retryable failure records an error and stops the run', () async {
      final tts = TtsService(tts: FakeTts());
      addTearDown(tts.dispose);
      final engine = SimulationEngine(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async => http.Response('boom', 500)),
        ),
        tts: tts,
      );
      addTearDown(engine.dispose);

      engine.start(RunConfig(
        agents: [AgentConfig(name: 'Alice', model: 'm1')],
      ));
      await waitUntil(() => engine.messages.isNotEmpty);

      expect(engine.messages.single.isError, isTrue);
      expect(engine.messages.single.text, 'boom');
      expect(engine.messages.single.agentName, isNull);
      expect(engine.status, EngineStatus.idle);
      expect(engine.running, isFalse);
    });
  });
}
