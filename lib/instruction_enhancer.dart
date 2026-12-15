import 'api_client.dart';
import 'models.dart';

/// Enhancement could not produce a result (no models, or all of them failed).
class EnhanceFailure implements Exception {
  EnhanceFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class EnhanceResult {
  const EnhanceResult({required this.text, required this.model});

  final String text;
  final String model;
}

/// Rewrites environment instructions with the first candidate model that
/// answers; later models cover rate limits, outages and unsupported ids.
class InstructionEnhancer {
  InstructionEnhancer({
    required ApiClient Function() clientFactory,
    required List<String> candidateModels,
  })  : _clientFactory = clientFactory,
        _candidateModels = List<String>.of(candidateModels);

  final ApiClient Function() _clientFactory;
  final List<String> _candidateModels;

  Future<EnhanceResult> enhance({
    required String instructions,
    required List<String> agentNames,
    required TurnOrder turnOrder,
  }) async {
    if (_candidateModels.isEmpty) {
      throw EnhanceFailure('No models available to enhance with');
    }
    final client = _clientFactory();
    try {
      for (final model in _candidateModels) {
        try {
          final content = await client.chatCompletion(
            model: model,
            messages: _buildMessages(
              instructions: instructions,
              agentNames: agentNames,
              turnOrder: turnOrder,
            ),
          );
          final text = content.trim();
          // An empty answer would blank the field: try the next model.
          if (text.isEmpty) continue;
          return EnhanceResult(text: text, model: model);
        } on ApiFailure {
          continue; // 429, network, unsupported model, 5xx: next candidate
        }
      }
      throw EnhanceFailure('All models failed to enhance the instructions');
    } finally {
      client.close();
    }
  }

  List<Map<String, String>> _buildMessages({
    required String instructions,
    required List<String> agentNames,
    required TurnOrder turnOrder,
  }) {
    final current = instructions.trim();
    final names = agentNames.where((name) => name.isNotEmpty).join(', ');
    return [
      {
        'role': 'system',
        'content': 'You are a prompt engineer for a multi-agent AI conversation '
            'simulator. Rewrite the environment instructions so they are '
            'clearer and more effective, keeping the original intent. Return '
            'ONLY the improved instructions, no commentary.',
      },
      {
        'role': 'user',
        'content': 'Current environment instructions:\n'
            '${current.isEmpty ? '(empty - write sensible general instructions for the agents)' : current}\n\n'
            'Agents: ${names.isEmpty ? '(none configured yet)' : names}\n'
            'Turn order: ${turnOrder.name}\n\n'
            'Return the improved environment instructions only.',
      },
    ];
  }
}
