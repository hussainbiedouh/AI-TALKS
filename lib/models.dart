
/// How the next speaker is chosen between turns.
enum TurnOrder { sequential, random }

class AgentConfig {
  String name;
  String model; // base model id
  String? variant; // variant suffix, if applicable
  String? voiceName; // TTS voice name, null = platform default
  String? voiceLocale; // locale paired with voiceName
  double voiceSpeed; // speech speed multiplier, 1.0 = normal

  AgentConfig({
    required this.name,
    required this.model,
    this.variant,
    this.voiceName,
    this.voiceLocale,
    this.voiceSpeed = 1.0,
  });

  static const Object _unset = Object();

  /// The model id as the API expects it: `model#variant` when a variant is set.
  String get wireModel =>
      (variant == null || variant!.isEmpty) ? model : '$model#$variant';

  Map<String, dynamic> toJson() => {
        'name': name,
        'model': model,
        if (variant != null && variant!.isNotEmpty) 'variant': variant,
        if (voiceName != null && voiceName!.isNotEmpty) 'voiceName': voiceName,
        if (voiceLocale != null && voiceLocale!.isNotEmpty)
          'voiceLocale': voiceLocale,
        if (voiceSpeed != 1.0) 'voiceSpeed': voiceSpeed,
      };

  factory AgentConfig.fromJson(Map<String, dynamic> json) => AgentConfig(
        name: json['name'] as String? ?? '',
        model: json['model'] as String? ?? '',
        variant: json['variant'] as String?,
        voiceName: json['voiceName'] as String?,
        voiceLocale: json['voiceLocale'] as String?,
        voiceSpeed: (json['voiceSpeed'] as num?)?.toDouble() ?? 1.0,
      );

  static T? _pick<T>(Object? value, T? current) =>
      identical(value, _unset) ? current : value as T?;

  /// Pass [variant], [voiceName] or [voiceLocale] as null to clear it, and
  /// [voiceSpeed] as null to reset it to 1.0; omit them to keep the value.
  AgentConfig copy({
    String? name,
    String? model,
    Object? variant = _unset,
    Object? voiceName = _unset,
    Object? voiceLocale = _unset,
    Object? voiceSpeed = _unset,
  }) =>
      AgentConfig(
        name: name ?? this.name,
        model: model ?? this.model,
        variant: _pick<String>(variant, this.variant),
        voiceName: _pick<String>(voiceName, this.voiceName),
        voiceLocale: _pick<String>(voiceLocale, this.voiceLocale),
        voiceSpeed: _pick<double>(voiceSpeed, this.voiceSpeed) ?? 1.0,
      );
}

class RunConfig {
  String environmentInstructions;
  List<AgentConfig> agents;
  TurnOrder turnOrder;
  int waitBetweenCallsSeconds;
  bool webSearchEnabled;

  RunConfig({
    this.environmentInstructions = '',
    List<AgentConfig>? agents,
    this.turnOrder = TurnOrder.sequential,
    this.waitBetweenCallsSeconds = 15,
    this.webSearchEnabled = false,
  }) : agents = agents ?? <AgentConfig>[];

  Map<String, dynamic> toJson() => {
        'environmentInstructions': environmentInstructions,
        'agents': agents.map((a) => a.toJson()).toList(),
        'turnOrder': turnOrder.name,
        'waitBetweenCallsSeconds': waitBetweenCallsSeconds,
        'webSearchEnabled': webSearchEnabled,
      };

  factory RunConfig.fromJson(Map<String, dynamic> json) => RunConfig(
        environmentInstructions:
            json['environmentInstructions'] as String? ?? '',
        agents: (json['agents'] as List?)
                ?.map((e) =>
                    AgentConfig.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList() ??
            <AgentConfig>[],
        turnOrder: TurnOrder.values.firstWhere(
          (value) => value.name == json['turnOrder'],
          orElse: () => TurnOrder.sequential,
        ),
        waitBetweenCallsSeconds:
            (json['waitBetweenCallsSeconds'] as num?)?.toInt() ?? 15,
        webSearchEnabled: json['webSearchEnabled'] as bool? ?? false,
      );
}

/// A named setup the user can reload from the setup panel.
class SavedScenario {
  const SavedScenario({
    required this.id,
    required this.name,
    required this.config,
  });

  final String id;
  final String name;
  final RunConfig config;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'config': config.toJson(),
      };

  factory SavedScenario.fromJson(Map<String, dynamic> json) => SavedScenario(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        config: json['config'] is Map
            ? RunConfig.fromJson(
                Map<String, dynamic>.from(json['config'] as Map))
            : RunConfig(),
      );
}

/// A saved chat history entry, updated while a run progresses.
class Conversation {
  Conversation({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    required this.config,
    required this.messages,
  });

  final String id;
  String title;
  final DateTime createdAt;
  DateTime updatedAt;
  RunConfig config;
  List<ChatMessage> messages;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'config': config.toJson(),
        'messages': [for (final message in messages) message.toJson()],
      };

  factory Conversation.fromJson(Map<String, dynamic> json) => Conversation(
        id: json['id'] as String? ?? '',
        title: json['title'] as String? ?? '',
        createdAt:
            DateTime.tryParse(json['createdAt'] as String? ?? '') ??
                DateTime.now(),
        updatedAt:
            DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
                DateTime.now(),
        config: json['config'] is Map
            ? RunConfig.fromJson(
                Map<String, dynamic>.from(json['config'] as Map))
            : RunConfig(),
        messages: [
          if (json['messages'] is List)
            for (final message in json['messages'] as List)
              if (message is Map)
                ChatMessage.fromJson(Map<String, dynamic>.from(message)),
        ],
      );
}

class ChatMessage {
  final String? agentName; // null = system/error line
  final String text;
  final DateTime at;
  final bool isError;

  /// A human directive injected mid-run: not an agent turn.
  final bool isSteer;

  /// The agent's private reasoning: shown to its owner only, never to other
  /// agents and never spoken.
  final String? innerThought;

  /// For steers: the single agent the directive is addressed to, if any.
  final String? targetedAgentName;

  ChatMessage({
    this.agentName,
    required this.text,
    DateTime? at,
    this.isError = false,
    this.isSteer = false,
    this.innerThought,
    this.targetedAgentName,
  }) : at = at ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        if (agentName != null) 'agentName': agentName,
        'text': text,
        'at': at.toIso8601String(),
        'isError': isError,
        'isSteer': isSteer,
        if (innerThought != null && innerThought!.isNotEmpty)
          'innerThought': innerThought,
        if (targetedAgentName != null)
          'targetedAgentName': targetedAgentName,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        agentName: json['agentName'] as String?,
        text: json['text'] as String? ?? '',
        at: DateTime.tryParse(json['at'] as String? ?? ''),
        isError: json['isError'] as bool? ?? false,
        isSteer: json['isSteer'] as bool? ?? false,
        innerThought: json['innerThought'] as String?,
        targetedAgentName: json['targetedAgentName'] as String?,
      );
}

/// Endpoints may list variants as separate ids like "foo#high".
class ModelCatalog {
  final List<String> ids;

  const ModelCatalog(this.ids);

  /// Unique base ids (split at first '#'), order preserved.
  List<String> get baseModels {
    final seen = <String>{};
    final result = <String>[];
    for (final id in ids) {
      final base = id.split('#').first;
      if (base.isNotEmpty && seen.add(base)) result.add(base);
    }
    return result;
  }

  /// Variant suffixes listed for [baseModel], e.g. ["high", "low"].
  List<String> variantsOf(String baseModel) {
    final prefix = '${baseModel.trim()}#';
    final seen = <String>{};
    final result = <String>[];
    for (final id in ids) {
      if (!id.startsWith(prefix)) continue;
      final suffix = id.substring(prefix.length);
      if (suffix.isNotEmpty && seen.add(suffix)) result.add(suffix);
    }
    return result;
  }

  /// Whether the catalog lists [baseModel] exactly, without a variant.
  bool baseListedAlone(String baseModel) => ids.contains(baseModel.trim());

  /// Reconstructs the exact id to send: `base` or `base#variant`.
  /// Returns null when [baseModel] is empty.
  String? resolve(String baseModel, String? variant) {
    final base = baseModel.trim();
    if (base.isEmpty) return null;
    final suffix = variant?.trim();
    return (suffix == null || suffix.isEmpty) ? base : '$base#$suffix';
  }
}

String _stripEndpointSuffix(String value) {
  var result = value;
  while (result.endsWith('/')) {
    result = result.substring(0, result.length - 1);
  }
  for (final suffix in const ['/chat/completions', '/models']) {
    if (result.endsWith(suffix)) {
      return result.substring(0, result.length - suffix.length);
    }
  }
  return result;
}

/// Trims whitespace, strips trailing '/', and strips a trailing
/// '/chat/completions' or '/models' so the result is the API root.
String normalizeBaseUrl(String endpoint) {
  final trimmed = endpoint.trim();
  final uri = Uri.tryParse(trimmed);
  // With a query/fragment the suffix is not at the end of the string; strip it
  // from the path part only so query parameters survive.
  if (uri != null && (uri.hasQuery || uri.hasFragment)) {
    final path = _stripEndpointSuffix(uri.path);
    return path == uri.path ? trimmed : uri.replace(path: path).toString();
  }
  return _stripEndpointSuffix(trimmed);
}
