import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

enum WebSearchKeyStatus { valid, invalid, rateLimited, networkError }

class WebSearchKeyCheck {
  const WebSearchKeyCheck(this.status, this.message);

  final WebSearchKeyStatus status;
  final String message;
}

/// Checks a Google Custom Search JSON API key + search engine id with one
/// tiny query. Never throws; closes [client] only when it created it itself.
Future<WebSearchKeyCheck> validateGoogleSearch({
  required String apiKey,
  required String cx,
  http.Client? client,
}) async {
  final ownsClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final response = await _googleGet(
      httpClient,
      apiKey: apiKey,
      cx: cx,
      query: 'test',
      count: '1',
    );
    final status = response.statusCode;
    if (status == 200) {
      return const WebSearchKeyCheck(WebSearchKeyStatus.valid, 'Key is valid');
    }
    if (status == 400 || status == 403) {
      // Google's message distinguishes a bad key/cx from exhausted quota.
      final detail = _googleErrorMessage(response.body);
      return WebSearchKeyCheck(
        WebSearchKeyStatus.invalid,
        detail ?? 'Key rejected',
      );
    }
    if (status == 429) {
      return const WebSearchKeyCheck(
        WebSearchKeyStatus.rateLimited,
        'Key works but is rate limited',
      );
    }
    return WebSearchKeyCheck(
      WebSearchKeyStatus.invalid,
      'Google returned $status',
    );
  } on TimeoutException {
    return const WebSearchKeyCheck(
      WebSearchKeyStatus.networkError,
      'Could not reach Google',
    );
  } on http.ClientException {
    return const WebSearchKeyCheck(
      WebSearchKeyStatus.networkError,
      'Could not reach Google',
    );
  } catch (_) {
    // Never throws: any other transport failure is still just unreachable.
    return const WebSearchKeyCheck(
      WebSearchKeyStatus.networkError,
      'Could not reach Google',
    );
  } finally {
    if (ownsClient) httpClient.close();
  }
}

class WebSearchResult {
  const WebSearchResult({
    required this.title,
    required this.snippet,
    required this.link,
  });

  final String title;
  final String snippet;
  final String link;
}

/// A failed web search. [message] is readable and never contains the key.
class WebSearchFailure implements Exception {
  WebSearchFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Runs a real Google Custom Search. Throws [WebSearchFailure] on failure.
/// Never leaks the API key: messages only carry the status and Google's own
/// error text.
Future<List<WebSearchResult>> googleWebSearch({
  required String apiKey,
  required String cx,
  required String query,
  http.Client? client,
}) async {
  final ownsClient = client == null;
  final httpClient = client ?? http.Client();
  try {
    final response = await _googleGet(
      httpClient,
      apiKey: apiKey,
      cx: cx,
      query: query,
      count: '5',
    );
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      final detail = _googleErrorMessage(response.body);
      throw WebSearchFailure(detail ?? 'Web search failed (HTTP $status)');
    }
    final decoded = jsonDecode(response.body);
    final items = decoded is Map ? decoded['items'] : null;
    if (items is! List) return <WebSearchResult>[];
    return [
      for (final item in items)
        if (item is Map)
          WebSearchResult(
            title: item['title'] is String ? item['title'] as String : '',
            snippet: item['snippet'] is String ? item['snippet'] as String : '',
            link: item['link'] is String ? item['link'] as String : '',
          ),
    ];
  } on WebSearchFailure {
    rethrow;
  } on TimeoutException {
    throw WebSearchFailure('Web search timed out');
  } on http.ClientException {
    throw WebSearchFailure('Could not reach the web search service');
  } catch (_) {
    // Includes malformed JSON: keep the request (and its key) out of it.
    throw WebSearchFailure('Web search failed');
  } finally {
    if (ownsClient) httpClient.close();
  }
}

/// Compact numbered lines: '1. title - snippet (link)'.
String formatWebSearchResults(String query, List<WebSearchResult> results) {
  final buffer = StringBuffer('Web results for "$query":');
  if (results.isEmpty) {
    buffer.write('\n(no results)');
    return buffer.toString();
  }
  for (var i = 0; i < results.length; i++) {
    final result = results[i];
    buffer.write(
      '\n${i + 1}. ${result.title} - ${result.snippet} (${result.link})',
    );
  }
  return buffer.toString();
}

/// One read-only Custom Search request; callers map failures their own way.
Future<http.Response> _googleGet(
  http.Client client, {
  required String apiKey,
  required String cx,
  required String query,
  required String count,
}) =>
    client
        .get(
          Uri.https('www.googleapis.com', '/customsearch/v1', {
            'key': apiKey,
            'cx': cx,
            'q': query,
            'num': count,
          }),
          headers: {'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 15));

/// Google's error.message from a JSON error body, when present.
String? _googleErrorMessage(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['error'] is Map) {
      final message = (decoded['error'] as Map)['message'];
      if (message is String && message.trim().isNotEmpty) {
        return message.trim();
      }
    }
  } catch (_) {
    // Non-JSON error bodies fall back to the generic message.
  }
  return null;
}
