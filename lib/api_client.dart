
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

class ApiFailure implements Exception {
  final int? statusCode; // null = network/timeout error
  final String message;
  final String? responseBody;

  ApiFailure(this.statusCode, this.message, {this.responseBody});

  bool get isRetryable => statusCode == null || statusCode == 429;

  bool get isRateLimited => statusCode == 429;

  @override
  String toString() => message;
}

class ToolCall {
  const ToolCall({
    required this.id,
    required this.name,
    required this.arguments,
  });

  final String id;
  final String name;
  final String arguments; // raw JSON string as the model sent it
}

class ChatCompletionResult {
  const ChatCompletionResult({
    this.content,
    required this.toolCalls,
    required this.rawAssistantMessage,
  });

  final String? content;
  final List<ToolCall> toolCalls;

  /// The assistant message map, `tool_calls` included, so it can be appended
  /// to the conversation verbatim.
  final Map<String, dynamic> rawAssistantMessage;
}

class ApiClient {
  ApiClient({
    required String endpoint,
    required String apiKey,
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 60),
  })  : baseUrl = _validatedBaseUrl(endpoint),
        _apiKey = apiKey,
        _http = httpClient ?? http.Client(),
        _requestTimeout = requestTimeout;

  /// Validates before the http client is created, so a bad endpoint leaks nothing.
  static String _validatedBaseUrl(String endpoint) {
    final normalized = normalizeBaseUrl(endpoint);
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw ArgumentError.value(
          endpoint, 'endpoint', 'Must be an http(s) URL like https://host/v1');
    }
    return normalized;
  }

  final String baseUrl;
  final String _apiKey;
  final http.Client _http;
  final Duration _requestTimeout;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': 'Bearer $_apiKey',
      };

  Future<List<String>> listModels() async {
    final response = await _send(
      () => _http.get(_endpoint('models'), headers: _headers),
    );
    _throwIfNotOk(response);
    final decoded = _decodeJson(response);
    final List<dynamic> entries;
    if (decoded is List) {
      entries = decoded;
    } else if (decoded is Map && decoded['data'] is List) {
      entries = decoded['data'] as List;
    } else {
      throw ApiFailure(response.statusCode, 'Unexpected response shape',
          responseBody: response.body);
    }
    return [
      for (final entry in entries)
        if (entry is String && entry.isNotEmpty)
          entry
        else if (entry is Map &&
            entry['id'] is String &&
            (entry['id'] as String).isNotEmpty)
          entry['id'] as String,
    ];
  }

  Future<String> chatCompletion({
    required String model,
    required List<Map<String, String>> messages,
  }) async {
    final response = await _send(
      () => _http.post(
        _endpoint('chat/completions'),
        headers: _headers,
        body: jsonEncode({'model': model, 'messages': messages}),
      ),
    );
    _throwIfNotOk(response);
    final decoded = _decodeJson(response);
    final choices = decoded is Map ? decoded['choices'] : null;
    final firstChoice = choices is List && choices.isNotEmpty ? choices.first : null;
    final message = firstChoice is Map ? firstChoice['message'] : null;
    final content = message is Map ? message['content'] : null;
    if (content is! String) {
      throw ApiFailure(response.statusCode, 'Unexpected response shape',
          responseBody: response.body);
    }
    return content;
  }

  /// Tool-aware variant of [chatCompletion] for OpenAI-compatible tool
  /// calling. Parses content and tool_calls from the first choice.
  Future<ChatCompletionResult> chatCompletionWithTools({
    required String model,
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
  }) async {
    final response = await _send(
      () => _http.post(
        _endpoint('chat/completions'),
        headers: _headers,
        body: jsonEncode({
          'model': model,
          'messages': messages,
          'tools': tools,
        }),
      ),
    );
    _throwIfNotOk(response);
    final decoded = _decodeJson(response);
    final choices = decoded is Map ? decoded['choices'] : null;
    final firstChoice =
        choices is List && choices.isNotEmpty ? choices.first : null;
    final message = firstChoice is Map ? firstChoice['message'] : null;
    if (message is! Map) {
      throw ApiFailure(response.statusCode, 'Unexpected response shape',
          responseBody: response.body);
    }
    final rawToolCalls = message['tool_calls'];
    final content = message['content'];
    final toolCalls = <ToolCall>[];
    if (rawToolCalls is List) {
      for (final call in rawToolCalls) {
        if (call is! Map) continue;
        final function = call['function'];
        // Keep one entry per raw call, even a malformed one, so every echoed
        // tool_call gets a matching tool reply.
        toolCalls.add(ToolCall(
          id: call['id'] is String ? call['id'] as String : '',
          name: function is Map && function['name'] is String
              ? function['name'] as String
              : '',
          arguments: function is Map && function['arguments'] is String
              ? function['arguments'] as String
              : '',
        ));
      }
    }
    return ChatCompletionResult(
      content: content is String ? content : null,
      toolCalls: toolCalls,
      rawAssistantMessage: Map<String, dynamic>.from(message),
    );
  }

  void close() => _http.close();

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request().timeout(_requestTimeout);
    } on TimeoutException {
      throw ApiFailure(null, 'Network error: request timed out');
    } on http.ClientException catch (error) {
      throw ApiFailure(null, 'Network error: ${error.message}');
    } on ApiFailure {
      rethrow;
    } on Exception catch (error) {
      // IOClient wraps SocketException into ClientException; HandshakeException
      // and other IO errors land here, caught generically to keep web builds
      // free of dart:io.
      throw ApiFailure(null, 'Network error: $error');
    }
  }

  /// Builds a request URI, keeping any query or fragment from the base URL.
  Uri _endpoint(String path) {
    final base = Uri.parse(baseUrl);
    final root = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    return base.replace(path: '$root/$path');
  }

  dynamic _decodeJson(http.Response response) {
    try {
      return jsonDecode(response.body);
    } on FormatException {
      throw ApiFailure(response.statusCode, 'Unexpected response shape',
          responseBody: response.body);
    }
  }

  void _throwIfNotOk(http.Response response) {
    final status = response.statusCode;
    if (status >= 200 && status < 300) return;
    String? errorMessage;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map && error['message'] is String) {
          errorMessage = error['message'] as String;
        }
      }
    } on FormatException {
      // Body is not JSON; fall back to the raw body below.
    }
    final message =
        errorMessage ?? (response.body.isEmpty ? 'HTTP $status' : response.body);
    throw ApiFailure(status, message, responseBody: response.body);
  }
}
