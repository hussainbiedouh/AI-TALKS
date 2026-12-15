import 'dart:convert';

import 'package:ai_talks/api_client.dart';
import 'package:ai_talks/instruction_enhancer.dart';
import 'package:ai_talks/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _CloseRecordingClient extends http.BaseClient {
  _CloseRecordingClient(this._inner);

  final http.Client _inner;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {
    closed = true;
    _inner.close();
  }
}

void main() {
  group('InstructionEnhancer', () {
    test('tries models in order and returns the first success', () async {
      final tried = <String>[];
      late Map<String, dynamic> sentBody;
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final model = body['model'] as String;
        tried.add(model);
        sentBody = body;
        if (model == 'm1') {
          return http.Response(
            jsonEncode({
              'error': {'message': 'slow down'},
            }),
            429,
          );
        }
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '  Improved instructions.  '},
              },
            ],
          }),
          200,
        );
      });
      final enhancer = InstructionEnhancer(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: client,
        ),
        candidateModels: const ['m1', 'm2'],
      );

      final result = await enhancer.enhance(
        instructions: 'be nice',
        agentNames: const ['Alice', 'Bob'],
        turnOrder: TurnOrder.random,
      );

      expect(tried, ['m1', 'm2']);
      expect(result.model, 'm2');
      expect(result.text, 'Improved instructions.');
      final messages = sentBody['messages'] as List;
      expect((messages.first as Map)['role'], 'system');
      final user = (messages.last as Map)['content'] as String;
      expect(user, contains('be nice'));
      expect(user, contains('Alice, Bob'));
      expect(user, contains('random'));
    });

    test('skips a model that returns empty content', () async {
      final tried = <String>[];
      final client = MockClient((request) async {
        final model = (jsonDecode(request.body) as Map)['model'] as String;
        tried.add(model);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': model == 'm1' ? '   ' : 'Better.'},
              },
            ],
          }),
          200,
        );
      });
      final enhancer = InstructionEnhancer(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: client,
        ),
        candidateModels: const ['m1', 'm2'],
      );

      final result = await enhancer.enhance(
        instructions: '',
        agentNames: const [],
        turnOrder: TurnOrder.sequential,
      );

      expect(tried, ['m1', 'm2']);
      expect(result.text, 'Better.');
    });

    test('closes the client it created', () async {
      final client = _CloseRecordingClient(
        MockClient((_) async => http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'ok'},
                  },
                ],
              }),
              200,
            )),
      );
      final enhancer = InstructionEnhancer(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: client,
        ),
        candidateModels: const ['m1'],
      );
      await enhancer.enhance(
        instructions: '',
        agentNames: const [],
        turnOrder: TurnOrder.sequential,
      );
      expect(client.closed, isTrue);
    });

    test('throws EnhanceFailure when every model fails', () async {
      final enhancer = InstructionEnhancer(
        clientFactory: () => ApiClient(
          endpoint: 'https://x/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async => http.Response('boom', 500)),
        ),
        candidateModels: const ['m1', 'm2'],
      );
      await expectLater(
        enhancer.enhance(
          instructions: '',
          agentNames: const [],
          turnOrder: TurnOrder.sequential,
        ),
        throwsA(isA<EnhanceFailure>()),
      );
    });

    test('throws EnhanceFailure without models and creates no client',
        () async {
      var created = 0;
      final enhancer = InstructionEnhancer(
        clientFactory: () {
          created++;
          return ApiClient(
            endpoint: 'https://x/v1',
            apiKey: 'k',
            httpClient: MockClient((_) async => http.Response('{}', 200)),
          );
        },
        candidateModels: const [],
      );
      await expectLater(
        enhancer.enhance(
          instructions: '',
          agentNames: const [],
          turnOrder: TurnOrder.sequential,
        ),
        throwsA(isA<EnhanceFailure>()),
      );
      expect(created, 0);
    });
  });
}
