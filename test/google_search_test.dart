import 'dart:async';
import 'dart:convert';

import 'package:ai_talks/google_search.dart';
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
  group('validateGoogleSearch', () {
    test('200 is valid and sends key, cx and q without Authorization',
        () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response('{}', 200);
      });

      final check = await validateGoogleSearch(
        apiKey: 'google-key',
        cx: 'engine-id',
        client: client,
      );

      expect(check.status, WebSearchKeyStatus.valid);
      expect(captured.method, 'GET');
      expect(captured.url.host, 'www.googleapis.com');
      expect(captured.url.path, '/customsearch/v1');
      expect(captured.url.queryParameters['key'], 'google-key');
      expect(captured.url.queryParameters['cx'], 'engine-id');
      expect(captured.url.queryParameters['q'], 'test');
      expect(captured.url.queryParameters['num'], '1');
      expect(captured.headers.containsKey('Authorization'), isFalse);
      expect(captured.headers['Accept'], 'application/json');
    });

    test('400 is invalid with Google\'s message', () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => http.Response(
              '{"error":{"code":400,"message":"API key not valid. Please pass a valid API key."}}',
              400,
            )),
      );
      expect(check.status, WebSearchKeyStatus.invalid);
      expect(check.message, contains('API key not valid'));
    });

    test('403 with a quota message is invalid and keeps the message',
        () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => http.Response(
              '{"error":{"code":403,"message":"Daily Limit Exceeded"}}',
              403,
            )),
      );
      expect(check.status, WebSearchKeyStatus.invalid);
      expect(check.message, 'Daily Limit Exceeded');
    });

    test('429 is rate limited', () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => http.Response('slow down', 429)),
      );
      expect(check.status, WebSearchKeyStatus.rateLimited);
      expect(check.message, 'Key works but is rate limited');
    });

    test('other non-2xx statuses are invalid with the code', () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => http.Response('boom', 500)),
      );
      expect(check.status, WebSearchKeyStatus.invalid);
      expect(check.message, contains('500'));
    });

    test('a thrown ClientException is a network error', () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => throw http.ClientException('offline')),
      );
      expect(check.status, WebSearchKeyStatus.networkError);
      expect(check.message, 'Could not reach Google');
    });

    test('a non-JSON 400 body falls back to the generic rejection', () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => http.Response('<html>bad</html>', 400)),
      );
      expect(check.status, WebSearchKeyStatus.invalid);
      expect(check.message, 'Key rejected');
    });

    test('an unexpected error is still a network error', () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => throw Exception('boom')),
      );
      expect(check.status, WebSearchKeyStatus.networkError);
    });

    test('does not close an injected client', () async {
      final client = _CloseRecordingClient(
        MockClient((_) async => http.Response('{}', 200)),
      );
      await validateGoogleSearch(apiKey: 'k', cx: 'c', client: client);
      expect(client.closed, isFalse);
    });

    test('googleWebSearch parses items and sends the query', () async {
      late http.Request captured;
      final client = MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'items': [
              {
                'title': 'Flutter',
                'snippet': 'UI toolkit',
                'link': 'https://flutter.dev',
              },
              {'title': 'Dart', 'snippet': 'Lang', 'link': 'https://dart.dev'},
            ],
          }),
          200,
        );
      });

      final results = await googleWebSearch(
        apiKey: 'k',
        cx: 'c',
        query: 'flutter',
        client: client,
      );

      expect(captured.url.queryParameters['q'], 'flutter');
      expect(captured.url.queryParameters['num'], '5');
      expect(results, hasLength(2));
      expect(results.first.title, 'Flutter');
      expect(results.first.snippet, 'UI toolkit');
      expect(results.first.link, 'https://flutter.dev');
    });

    test('googleWebSearch returns [] when there are no items', () async {
      final results = await googleWebSearch(
        apiKey: 'k',
        cx: 'c',
        query: 'x',
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      expect(results, isEmpty);
    });

    test('googleWebSearch throws a readable failure without the key',
        () async {
      final client = MockClient((_) async => http.Response(
            '{"error":{"code":403,"message":"Daily Limit Exceeded"}}',
            403,
          ));
      await expectLater(
        googleWebSearch(
            apiKey: 'secret-key', cx: 'c', query: 'x', client: client),
        throwsA(isA<WebSearchFailure>().having(
          (failure) => failure.message,
          'message',
          allOf(equals('Daily Limit Exceeded'), isNot(contains('secret-key'))),
        )),
      );
    });

    test('googleWebSearch does not close an injected client', () async {
      final client = _CloseRecordingClient(
        MockClient((_) async => http.Response('{}', 200)),
      );
      await googleWebSearch(apiKey: 'k', cx: 'c', query: 'x', client: client);
      expect(client.closed, isFalse);
    });

    test('googleWebSearch maps transport errors to WebSearchFailure',
        () async {
      await expectLater(
        googleWebSearch(
          apiKey: 'k',
          cx: 'c',
          query: 'x',
          client: MockClient((_) async => throw http.ClientException('down')),
        ),
        throwsA(isA<WebSearchFailure>()),
      );
    });

    test('formatWebSearchResults numbers the lines', () {
      final text = formatWebSearchResults('flutter', const [
        WebSearchResult(
          title: 'Flutter',
          snippet: 'UI toolkit',
          link: 'https://flutter.dev',
        ),
        WebSearchResult(title: 'Dart', snippet: 'Lang', link: 'https://dart.dev'),
      ]);
      expect(text, contains('1. Flutter - UI toolkit (https://flutter.dev)'));
      expect(text, contains('2. Dart - Lang (https://dart.dev)'));
    });

    test('formatWebSearchResults says when nothing was found', () {
      expect(formatWebSearchResults('x', const []), contains('no results'));
    });

    test('a TimeoutException is a network error', () async {
      final check = await validateGoogleSearch(
        apiKey: 'k',
        cx: 'c',
        client: MockClient((_) async => throw TimeoutException('slow')),
      );
      expect(check.status, WebSearchKeyStatus.networkError);
    });
  });
}
