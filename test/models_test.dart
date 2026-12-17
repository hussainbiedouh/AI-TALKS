
import 'package:ai_talks/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ModelCatalog', () {
    const catalog = ModelCatalog(['m1', 'm2#high', 'm2#low', 'm3']);

    test('baseModels are unique bases in original order', () {
      expect(catalog.baseModels, ['m1', 'm2', 'm3']);
    });

    test('variantsOf returns suffixes', () {
      expect(catalog.variantsOf('m2'), ['high', 'low']);
      expect(catalog.variantsOf('m1'), isEmpty);
    });

    test('variantsOf trims and dedupes', () {
      const dup = ModelCatalog(['m#high', 'm#high', 'm#low']);
      expect(dup.variantsOf(' m '), ['high', 'low']);
    });

    test('baseModels skips empty ids', () {
      expect(const ModelCatalog(['', '#high', 'm']).baseModels, ['m']);
    });

    test('baseListedAlone', () {
      expect(catalog.baseListedAlone('m1'), isTrue);
      expect(catalog.baseListedAlone(' m1 '), isTrue);
      expect(catalog.baseListedAlone('m2'), isFalse);
    });

    test('resolve rebuilds exact ids', () {
      expect(catalog.resolve('m2', 'high'), 'm2#high');
      expect(catalog.resolve('m2', null), 'm2');
      expect(catalog.resolve('m2', ''), 'm2');
      expect(catalog.resolve('', 'high'), isNull);
    });
  });

  group('ModelCatalog separators', () {
    const catalog = ModelCatalog([
      'deepseek-r1:free',
      'deepseek-r1:paid',
      'm2#high',
      'plain',
    ]);

    test('parses variants from : and # ids', () {
      expect(catalog.baseModels, ['deepseek-r1', 'm2', 'plain']);
      expect(catalog.variantsOf('deepseek-r1'), ['free', 'paid']);
      expect(catalog.variantsOf('m2'), ['high']);
      expect(catalog.variantsOf('plain'), isEmpty);
    });

    test('resolve preserves the exact pulled id', () {
      expect(catalog.resolve('deepseek-r1', 'free'), 'deepseek-r1:free');
      expect(catalog.resolve('m2', 'high'), 'm2#high');
      expect(catalog.resolve('plain', null), 'plain');
    });

    test('baseListedAlone only for bare ids', () {
      expect(catalog.baseListedAlone('plain'), isTrue);
      expect(catalog.baseListedAlone('deepseek-r1'), isFalse);
    });

    test('namespaced ids keep their slash', () {
      const namespaced = ModelCatalog(['meta-llama/Llama-3:free']);
      expect(namespaced.baseModels, ['meta-llama/Llama-3']);
      expect(namespaced.variantsOf('meta-llama/Llama-3'), ['free']);
      expect(
        namespaced.resolve('meta-llama/Llama-3', 'free'),
        'meta-llama/Llama-3:free',
      );
    });

    test('split keeps the separator side semantics', () {
      expect(ModelCatalog.split('m:free'), ('m', 'free'));
      expect(ModelCatalog.split('m#high'), ('m', 'high'));
      expect(ModelCatalog.split('m'), ('m', null));
    });

    test('a leading @ is part of the id', () {
      const atPrefixed = ModelCatalog([
        '@cf/meta/llama-3-8b-instruct',
        'openai/gpt-4o:free',
      ]);
      expect(atPrefixed.baseModels, [
        '@cf/meta/llama-3-8b-instruct',
        'openai/gpt-4o',
      ]);
      expect(
        atPrefixed.idsOf('@cf/meta/llama-3-8b-instruct'),
        ['@cf/meta/llama-3-8b-instruct'],
      );
    });

    test('trailing separators and multi-separator ids', () {
      const edge = ModelCatalog(['m:', 'm:free:online', 'plain']);
      expect(edge.baseModels, ['m', 'plain']);
      expect(edge.variantsOf('m'), ['free:online']);
      expect(edge.resolve('m', 'free:online'), 'm:free:online');
    });

    test('resolve keeps an already exact base', () {
      const exact = ModelCatalog([]);
      expect(exact.resolve('m:free', 'free'), 'm:free');
    });

    test('idsOf groups the full ids', () {
      expect(catalog.idsOf('deepseek-r1'), [
        'deepseek-r1:free',
        'deepseek-r1:paid',
      ]);
    });
  });

  group('sanitizeThoughtLeaks', () {
    test('drops marker lines and keeps the rest', () {
      expect(
        sanitizeThoughtLeaks('Hello\n[Your private earlier thought]: x'),
        'Hello',
      );
      expect(sanitizeThoughtLeaks('Hello\nnote to self: x\ntail'), 'Hello\ntail');
      expect(sanitizeThoughtLeaks('line [YOUR PRIVATE EARLIER THOUGHT]: x'), 'line');
      expect(sanitizeThoughtLeaks('plain'), 'plain');
      // Mid-line 'note to self:' is normal English: kept.
      expect(
        sanitizeThoughtLeaks('Sure. Note to self: ask later'),
        'Sure. Note to self: ask later',
      );
      // Markdown-decorated marker lines are dropped whole.
      expect(sanitizeThoughtLeaks('**note to self:** secret'), '');
    });
  });

  group('normalizeBaseUrl', () {
    test('trims and strips endpoint suffixes', () {
      expect(normalizeBaseUrl(' https://x/v1 '), 'https://x/v1');
      expect(normalizeBaseUrl('https://x/v1/models'), 'https://x/v1');
      expect(normalizeBaseUrl('https://x/v1/chat/completions'), 'https://x/v1');
      expect(normalizeBaseUrl('https://x/v1/'), 'https://x/v1');
      expect(normalizeBaseUrl('https://x/v1/models?api-version=1'),
          'https://x/v1?api-version=1');
      expect(normalizeBaseUrl('https://x/v1/chat/completions/'),
          'https://x/v1');
    });
  });

  group('AgentConfig', () {
    test('wireModel appends variant only when set', () {
      final agent = AgentConfig(name: 'a', model: 'm1');
      expect(agent.wireModel, 'm1');
      agent.variant = 'high';
      expect(agent.wireModel, 'm1#high');
      agent.variant = '';
      expect(agent.wireModel, 'm1');
    });

    test('wireModel keeps an exact id and still appends otherwise', () {
      expect(
        AgentConfig(name: 'a', model: 'm:free', variant: 'free').wireModel,
        'm:free',
      );
      expect(
        AgentConfig(name: 'a', model: 'm', variant: 'free').wireModel,
        'm#free',
      );
    });

    test('JSON roundtrip', () {
      final agent = AgentConfig(name: 'Nova', model: 'm2', variant: 'low');
      final restored = AgentConfig.fromJson(agent.toJson());
      expect(restored.name, 'Nova');
      expect(restored.model, 'm2');
      expect(restored.variant, 'low');
      expect(restored.wireModel, 'm2#low');
    });

    test('empty variant is not serialized', () {
      final json = AgentConfig(name: 'a', model: 'm', variant: '').toJson();
      expect(json.containsKey('variant'), isFalse);
    });

    test('copy can clear the variant', () {
      final agent = AgentConfig(name: 'a', model: 'm1', variant: 'high');
      expect(agent.copy(name: 'b').variant, 'high');
      expect(agent.copy(variant: null).variant, isNull);
    });

    test('JSON roundtrip keeps voice fields', () {
      final agent = AgentConfig(
        name: 'Nova',
        model: 'm2',
        voiceName: 'Microsoft Zira Desktop',
        voiceLocale: 'en-US',
      );
      final restored = AgentConfig.fromJson(agent.toJson());
      expect(restored.voiceName, 'Microsoft Zira Desktop');
      expect(restored.voiceLocale, 'en-US');
    });

    test('JSON roundtrip keeps voice speed', () {
      final agent = AgentConfig(name: 'Nova', model: 'm2', voiceSpeed: 1.25);
      expect(AgentConfig.fromJson(agent.toJson()).voiceSpeed, 1.25);
    });

    test('default voice speed is not serialized', () {
      expect(
        AgentConfig(name: 'a', model: 'm').toJson().containsKey('voiceSpeed'),
        isFalse,
      );
    });

    test('copy keeps or resets voice speed', () {
      final agent = AgentConfig(name: 'a', model: 'm1', voiceSpeed: 1.5);
      expect(agent.copy(name: 'b').voiceSpeed, 1.5);
      expect(agent.copy(voiceSpeed: 2.0).voiceSpeed, 2.0);
      expect(agent.copy(voiceSpeed: null).voiceSpeed, 1.0);
    });

    test('copy keeps or clears voice fields', () {
      final agent = AgentConfig(
        name: 'a',
        model: 'm1',
        voiceName: 'Voice A',
        voiceLocale: 'en-US',
      );
      expect(agent.copy(name: 'b').voiceName, 'Voice A');
      expect(agent.copy(name: 'b').voiceLocale, 'en-US');
      expect(agent.copy(voiceName: null).voiceName, isNull);
      expect(agent.copy(voiceLocale: null).voiceLocale, isNull);
    });
  });

  group('ChatMessage JSON', () {
    test('roundtrips all fields', () {
      final message = ChatMessage(
        agentName: 'Alice',
        text: 'hi',
        at: DateTime(2026, 1, 2, 12, 5),
        isError: true,
        isSteer: true,
        innerThought: 'private reasoning',
        targetedAgentName: 'Alice',
      );
      final restored = ChatMessage.fromJson(message.toJson());
      expect(restored.agentName, 'Alice');
      expect(restored.text, 'hi');
      expect(restored.at, DateTime(2026, 1, 2, 12, 5));
      expect(restored.isError, isTrue);
      expect(restored.isSteer, isTrue);
      expect(restored.innerThought, 'private reasoning');
      expect(restored.targetedAgentName, 'Alice');
    });

    test('an empty thought is not serialized', () {
      final json = ChatMessage(text: 'hi', innerThought: '').toJson();
      expect(json.containsKey('innerThought'), isFalse);
    });

    test('missing fields default safely', () {
      final restored = ChatMessage.fromJson(const <String, dynamic>{});
      expect(restored.text, '');
      expect(restored.agentName, isNull);
      expect(restored.isError, isFalse);
      expect(restored.isSteer, isFalse);
    });
  });

  group('Conversation JSON', () {
    test('keeps thoughts around a steer', () {
      final conversation = Conversation(
        id: 'c1',
        title: 't',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        config: RunConfig(),
        messages: [
          ChatMessage(agentName: 'A', text: 'r1', innerThought: 't1'),
          ChatMessage(text: 'steer', isSteer: true),
          ChatMessage(agentName: 'A', text: 'r2', innerThought: 't2'),
        ],
      );
      final restored = Conversation.fromJson(conversation.toJson());
      expect(
        restored.messages.map((message) => message.innerThought),
        ['t1', null, 't2'],
      );
    });

    test('roundtrips config and messages', () {
      final conversation = Conversation(
        id: 'c1',
        title: 'Alice & Bob',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 2),
        config: RunConfig(
          agents: [AgentConfig(name: 'Alice', model: 'm1')],
          webSearchEnabled: true,
        ),
        messages: [
          ChatMessage(
            agentName: 'Alice',
            text: 'hi',
            at: DateTime(2026, 1, 1, 10),
          ),
        ],
      );
      final restored = Conversation.fromJson(conversation.toJson());
      expect(restored.id, 'c1');
      expect(restored.title, 'Alice & Bob');
      expect(restored.config.webSearchEnabled, isTrue);
      expect(restored.messages.single.text, 'hi');
      expect(restored.messages.single.agentName, 'Alice');
    });
  });

  group('RunConfig', () {
    test('JSON roundtrip keeps values and defaults WBC to 15', () {
      final run = RunConfig(
        environmentInstructions: 'be nice',
        agents: [AgentConfig(name: 'a', model: 'm1')],
        turnOrder: TurnOrder.random,
      );
      final restored = RunConfig.fromJson(run.toJson());
      expect(restored.environmentInstructions, 'be nice');
      expect(restored.agents.single.name, 'a');
      expect(restored.turnOrder, TurnOrder.random);
      expect(restored.waitBetweenCallsSeconds, 15);
    });

    test('web search flag roundtrips and defaults to false', () {
      final run = RunConfig(webSearchEnabled: true);
      expect(RunConfig.fromJson(run.toJson()).webSearchEnabled, isTrue);
      expect(
        RunConfig.fromJson(const <String, dynamic>{}).webSearchEnabled,
        isFalse,
      );
    });
  });
}
