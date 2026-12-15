
import 'dart:async';
import 'dart:convert';

import 'package:ai_talks/api_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('listModels', () {
    test('sends Bearer auth to the models endpoint and parses variants', () async {
      late http.Request captured;
      final client = ApiClient(
        endpoint: 'https://x/v1/',
        apiKey: 'secret',
        httpClient: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'm1'},
                {'id': 'm2#high'},
                'm3',
                {'nope': true},
              ],
            }),
            200,
          );
        }),
      );
      final ids = await client.listModels();
      expect(captured.method, 'GET');
      expect(captured.url.toString(), 'https://x/v1/models');
      expect(captured.headers['Authorization'], 'Bearer secret');
      expect(ids, ['m1', 'm2#high', 'm3']);
    });

    test('accepts a bare list', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient:
            MockClient((_) async => http.Response(jsonEncode(['a', 'b']), 200)),
      );
      expect(await client.listModels(), ['a', 'b']);
    });
  });

  group('chatCompletion', () {
    test('posts model and messages, returns content', () async {
      late http.Request captured;
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'choices': [
                {'message': {'content': 'hello there'}},
              ],
            }),
            200,
          );
        }),
      );
      final content = await client.chatCompletion(
        model: 'm1#high',
        messages: [
          {'role': 'user', 'content': 'hi'},
        ],
      );
      expect(captured.method, 'POST');
      expect(captured.url.toString(), 'https://x/v1/chat/completions');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['model'], 'm1#high');
      expect(body['messages'], [
        {'role': 'user', 'content': 'hi'},
      ]);
      expect(content, 'hello there');
    });

    test('empty content is allowed', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': ''},
                  },
                ],
              }),
              200,
            )),
      );
      expect(await client.chatCompletion(model: 'm', messages: []), '');
    });

    test('missing content throws with the raw body', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient:
            MockClient((_) async => http.Response(jsonEncode({'choices': []}), 200)),
      );
      await expectLater(
        client.chatCompletion(model: 'm', messages: []),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', 200)
            .having((f) => f.message, 'message', 'Unexpected response shape')),
      );
    });
  });

  group('chatCompletionWithTools', () {
    test('posts tools and parses tool_calls with the raw message', () async {
      late http.Request captured;
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          captured = request;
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
                          'arguments': '{"query":"weather"}',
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
      );
      final result = await client.chatCompletionWithTools(
        model: 'm1',
        messages: [
          {'role': 'user', 'content': 'hi'},
        ],
        tools: [
          {
            'type': 'function',
            'function': {'name': 'web_search'},
          },
        ],
      );
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['tools'], hasLength(1));
      expect(result.content, isNull);
      expect(result.toolCalls, hasLength(1));
      expect(result.toolCalls.single.id, 'call_1');
      expect(result.toolCalls.single.name, 'web_search');
      expect(result.toolCalls.single.arguments, '{"query":"weather"}');
      expect(result.rawAssistantMessage['role'], 'assistant');
      expect(
        (result.rawAssistantMessage['tool_calls'] as List).single['id'],
        'call_1',
      );
    });

    test('keeps one entry per raw tool call even when malformed', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {
                      'role': 'assistant',
                      'tool_calls': [
                        {'id': 'call_1'},
                        {
                          'id': 'call_2',
                          'function': {'name': 'web_search'},
                        },
                      ],
                    },
                  },
                ],
              }),
              200,
            )),
      );
      final result = await client.chatCompletionWithTools(
        model: 'm1',
        messages: const [],
        tools: const [],
      );
      expect(result.toolCalls, hasLength(2));
      expect(result.toolCalls.first.name, '');
      expect(result.toolCalls.last.name, 'web_search');
      expect(result.rawAssistantMessage['tool_calls'] as List, hasLength(2));
    });

    test('parses plain content without tool calls', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': 'done'},
                  },
                ],
              }),
              200,
            )),
      );
      final result = await client.chatCompletionWithTools(
        model: 'm1',
        messages: const [],
        tools: const [],
      );
      expect(result.content, 'done');
      expect(result.toolCalls, isEmpty);
    });
  });

  group('errors', () {
    test('429 is rate limited and retryable', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response(
              jsonEncode({
                'error': {'message': 'slow down'},
              }),
              429,
            )),
      );
      await expectLater(
        client.listModels(),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', 429)
            .having((f) => f.isRateLimited, 'isRateLimited', true)
            .having((f) => f.isRetryable, 'isRetryable', true)
            .having((f) => f.message, 'message', 'slow down')),
      );
    });

    test('500 is not retryable', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response('boom', 500)),
      );
      await expectLater(
        client.chatCompletion(model: 'm', messages: []),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', 500)
            .having((f) => f.isRetryable, 'isRetryable', false)
            .having((f) => f.message, 'message', 'boom')),
      );
    });

    test('ClientException maps to a retryable network failure', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient:
            MockClient((_) async => throw http.ClientException('no route')),
      );
      await expectLater(
        client.listModels(),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', isNull)
            .having((f) => f.isRetryable, 'isRetryable', true)
            .having((f) => f.message, 'message', contains('Network error'))),
      );
    });
    test('timeout maps to a retryable network failure', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        requestTimeout: const Duration(milliseconds: 20),
        httpClient: MockClient((_) => Completer<http.Response>().future),
      );
      await expectLater(
        client.listModels(),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', isNull)
            .having((f) => f.isRetryable, 'isRetryable', true)
            .having((f) => f.message, 'message', contains('timed out'))),
      );
    });

    test('unexpected Exception maps to a network failure', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((_) async => throw Exception('tls handshake')),
      );
      await expectLater(
        client.listModels(),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', isNull)
            .having((f) => f.isRetryable, 'isRetryable', true)),
      );
    });

    test('non-JSON 200 body throws with the raw body', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response('not json', 200)),
      );
      await expectLater(
        client.chatCompletion(model: 'm', messages: []),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', 200)
            .having((f) => f.responseBody, 'responseBody', 'not json')),
      );
    });

    test('non-Map error body falls back to the raw body', () async {
      final client = ApiClient(
        endpoint: 'https://x/v1',
        apiKey: 'k',
        httpClient:
            MockClient((_) async => http.Response('{"error": "oops"}', 500)),
      );
      await expectLater(
        client.listModels(),
        throwsA(isA<ApiFailure>()
            .having((f) => f.statusCode, 'statusCode', 500)
            .having((f) => f.message, 'message', '{"error": "oops"}')),
      );
    });
  });

  group('endpoint handling', () {
    test('rejects a non-absolute endpoint at construction', () {
      expect(
        () => ApiClient(
          endpoint: 'localhost:1234/v1',
          apiKey: 'k',
          httpClient: MockClient((_) async => http.Response('', 200)),
        ),
        throwsArgumentError,
      );
    });

    test('keeps query parameters from the endpoint', () async {
      late Uri captured;
      final client = ApiClient(
        endpoint: 'https://x/v1?api-version=1',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          captured = request.url;
          return http.Response('[]', 200);
        }),
      );
      await client.listModels();
      expect(captured.toString(), 'https://x/v1/models?api-version=1');
    });
  });
}
