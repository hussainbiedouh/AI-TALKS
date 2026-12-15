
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

class ChatMessage {
  final String? agentName; // null = system/error line
  final String text;
  final DateTime at;
  final bool isError;

  /// A human directive injected mid-run: not an agent turn.
  final bool isSteer;

  ChatMessage({
    this.agentName,
    required this.text,
    DateTime? at,
    this.isError = false,
    this.isSteer = false,
  }) : at = at ?? DateTime.now();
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
