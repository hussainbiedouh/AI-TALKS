import 'package:flutter/material.dart';

import '../instruction_enhancer.dart';
import '../models.dart';
import '../tts_service.dart';

class SetupPanel extends StatefulWidget {
  const SetupPanel({
    super.key,
    this.initialConfig,
    required this.modelIds,
    required this.hasEndpoint,
    required this.onOpenSettings,
    required this.onStart,
    this.voices = const [],
    this.onPreviewVoice,
    this.onEnhanceInstructions,
    this.webSearchAvailable = false,
  });

  final RunConfig? initialConfig;
  final List<String> modelIds;
  final List<TtsVoice> voices;
  final bool hasEndpoint;
  final VoidCallback onOpenSettings;
  final ValueChanged<RunConfig> onStart;

  /// Speaks a sample with the given voice and speed; null disables previews.
  final void Function(String? voiceName, String? voiceLocale, double speed)?
      onPreviewVoice;

  /// Rewrites the environment instructions; receives the panel's current
  /// agent names and turn order. Null result (or null callback) = failure.
  final Future<EnhanceResult?> Function(
    String instructions,
    List<String> agentNames,
    TurnOrder turnOrder,
  )? onEnhanceInstructions;

  /// Whether a Google API key + search engine id are configured.
  final bool webSearchAvailable;

  @override
  State<SetupPanel> createState() => _SetupPanelState();
}

const List<double> _speedPresets = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

String _speedLabel(double speed) {
  final value = speed == speed.roundToDouble()
      ? speed.toStringAsFixed(0)
      : speed.toString();
  return '${value}x';
}

class _AgentRow {
  _AgentRow({
    required String name,
    required this.model,
    this.variant,
    this.voice,
    this.speed = 1.0,
  }) : nameController = TextEditingController(text: name);

  final TextEditingController nameController;
  String model;
  String? variant;
  TtsVoice? voice;
  double speed;

  void dispose() {
    nameController.dispose();
  }
}

class _SetupPanelState extends State<SetupPanel> {
  late final TextEditingController _environmentController;
  late final TextEditingController _waitController;
  late final List<_AgentRow> _agents;
  final List<_AgentRow> _removedRows = [];
  TurnOrder _turnOrder = TurnOrder.sequential;
  bool _enhancing = false;
  bool _webSearchEnabled = false;

  ModelCatalog get _catalog => ModelCatalog(widget.modelIds);

  @override
  void initState() {
    super.initState();
    final initial = widget.initialConfig ?? RunConfig();
    _environmentController =
        TextEditingController(text: initial.environmentInstructions);
    _waitController =
        TextEditingController(text: '${initial.waitBetweenCallsSeconds}');
    _turnOrder = initial.turnOrder;
    _webSearchEnabled = initial.webSearchEnabled;
    final catalog = _catalog;
    _agents = [for (final agent in initial.agents) _restoreRow(agent, catalog)];
    if (_agents.isEmpty) _agents.add(_freshRow(catalog));
  }

  @override
  void dispose() {
    _environmentController.dispose();
    _waitController.dispose();
    for (final row in [..._agents, ..._removedRows]) {
      row.dispose();
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(SetupPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameList(oldWidget.modelIds, widget.modelIds)) {
      // A re-pulled catalog can invalidate the current model/variant selection.
      final catalog = _catalog;
      for (final row in _agents) {
        _clampRow(row, catalog);
      }
    }
    if (!_sameList(oldWidget.voices, widget.voices)) {
      // Voices arrive late; drop selections the platform no longer offers.
      for (final row in _agents) {
        _clampVoice(row);
      }
    }
  }

  bool _sameList<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  _AgentRow _restoreRow(AgentConfig agent, ModelCatalog catalog) {
    final row = _AgentRow(
      name: agent.name,
      model: agent.model,
      variant: agent.variant,
      voice: agent.voiceName == null
          ? null
          : TtsVoice(
              name: agent.voiceName!,
              locale: agent.voiceLocale ?? '',
            ),
      speed: agent.voiceSpeed,
    );
    _clampRow(row, catalog);
    _clampVoice(row);
    _clampSpeed(row);
    return row;
  }

  /// Only preset speeds are offered in the dropdown.
  void _clampSpeed(_AgentRow row) {
    if (!_speedPresets.contains(row.speed)) row.speed = 1.0;
  }

  /// Keeps [row]'s voice only while it is still offered. An empty [voices]
  /// list means the platform list is unknown yet, so nothing is dropped.
  void _clampVoice(_AgentRow row) {
    final voice = row.voice;
    if (voice == null || widget.voices.isEmpty) return;
    if (!widget.voices.contains(voice)) row.voice = null;
  }

  /// Keeps [row]'s model and variant valid for [catalog].
  void _clampRow(_AgentRow row, ModelCatalog catalog) {
    final bases = catalog.baseModels;
    if (bases.isEmpty) {
      row.model = '';
      row.variant = null;
      return;
    }
    if (!bases.contains(row.model)) row.model = bases.first;
    final variants = catalog.variantsOf(row.model);
    if (variants.isEmpty) {
      row.variant = null;
    } else if (!catalog.baseListedAlone(row.model)) {
      if (row.variant == null || !variants.contains(row.variant)) {
        row.variant = variants.first;
      }
    } else if (row.variant != null && !variants.contains(row.variant)) {
      row.variant = null;
    }
  }

  /// Variant actually shown and emitted: always valid for the catalog.
  String? _selectedVariant(_AgentRow row, ModelCatalog catalog) {
    final variants =
        row.model.isEmpty ? <String>[] : catalog.variantsOf(row.model);
    if (variants.isEmpty) return null;
    final current = row.variant;
    if (current != null && variants.contains(current)) return current;
    return catalog.baseListedAlone(row.model) ? null : variants.first;
  }

  _AgentRow _freshRow(ModelCatalog catalog) {
    final bases = catalog.baseModels;
    final model = bases.isEmpty ? '' : bases.first;
    String? variant;
    if (model.isNotEmpty && !catalog.baseListedAlone(model)) {
      final variants = catalog.variantsOf(model);
      if (variants.isNotEmpty) variant = variants.first;
    }
    return _AgentRow(
      name: 'Agent ${_agents.length + 1}',
      model: model,
      variant: variant,
    );
  }

  bool get _canEnhance =>
      !_enhancing &&
      widget.modelIds.isNotEmpty &&
      widget.onEnhanceInstructions != null;

  Widget _buildEnhanceButton() {
    return IconButton(
      key: const ValueKey('enhance-instructions'),
      tooltip: 'Enhance instructions',
      onPressed: _canEnhance ? _enhance : null,
      icon: _enhancing
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.auto_fix_high),
    );
  }

  Future<void> _enhance() async {
    final enhance = widget.onEnhanceInstructions;
    if (enhance == null || _enhancing) return;
    setState(() => _enhancing = true);
    EnhanceResult? result;
    try {
      result = await enhance(
        _environmentController.text,
        [for (final row in _agents) row.nameController.text.trim()],
        _turnOrder,
      );
    } catch (_) {
      result = null; // A failed enhancement must never break the panel.
    }
    if (!mounted) return;
    setState(() => _enhancing = false);
    final messenger = ScaffoldMessenger.of(context);
    if (result == null) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Could not enhance instructions - check endpoint and key'),
      ));
      return;
    }
    _environmentController.value = TextEditingValue(
      text: result.text,
      selection: TextSelection.collapsed(offset: result.text.length),
    );
    messenger.showSnackBar(
      SnackBar(content: Text('Enhanced with ${result.model}')),
    );
  }

  void _addAgent() {
    setState(() {
      _agents.add(_freshRow(_catalog));
    });
  }

  void _removeAgent() {
    if (_agents.length <= 1) return;
    setState(() {
      // Deferred disposal: the TextField still referenced the controller this frame.
      _removedRows.add(_agents.removeLast());
    });
  }

  void _onModelChanged(_AgentRow row, String model) {
    final catalog = _catalog;
    final variants = catalog.variantsOf(model);
    setState(() {
      row.model = model;
      if (variants.isEmpty) {
        row.variant = null;
      } else if (!catalog.baseListedAlone(model)) {
        row.variant = variants.first;
      } else {
        row.variant = null;
      }
    });
  }

  String? get _validationError {
    if (widget.modelIds.isEmpty) {
      return 'No models available - pull models in settings.';
    }
    final names = [for (final row in _agents) row.nameController.text.trim()];
    if (names.any((name) => name.isEmpty)) return 'Every agent needs a name.';
    if (names.toSet().length != names.length) return 'Agent names must be unique.';
    if (_agents.any((row) => row.model.isEmpty)) return 'Every agent needs a model.';
    final wait = int.tryParse(_waitController.text.trim());
    if (wait == null || wait < 0) {
      return 'Wait between calls must be 0 or more seconds.';
    }
    return null;
  }

  void _start() {
    final wait = int.tryParse(_waitController.text.trim());
    if (wait == null) return;
    widget.onStart(RunConfig(
      environmentInstructions: _environmentController.text,
      agents: [
        for (final row in _agents)
          AgentConfig(
            name: row.nameController.text.trim(),
            model: row.model,
            variant: _selectedVariant(row, _catalog),
            voiceName: row.voice?.name,
            voiceLocale: row.voice?.locale,
            voiceSpeed: row.speed,
          ),
      ],
      turnOrder: _turnOrder,
      waitBetweenCallsSeconds: wait,
      webSearchEnabled: _webSearchEnabled,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final catalog = _catalog;
    final error = _validationError;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.modelIds.isEmpty) ...[
            Card(
              color: theme.colorScheme.secondaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.hasEndpoint
                            ? 'No models yet - open settings, enter endpoint + API key, pull models'
                            : 'No endpoint yet - open settings, enter endpoint + API key, pull models',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: widget.onOpenSettings,
                      child: const Text('Open settings'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Row(
            children: [
              Text('Environment instructions',
                  style: theme.textTheme.titleSmall),
              const SizedBox(width: 4),
              _buildEnhanceButton(),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _environmentController,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(
              hintText: 'Shared system instructions sent to every agent',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Text('Agents (${_agents.length})',
                  style: theme.textTheme.titleMedium),
              const Spacer(),
              IconButton(
                tooltip: 'Add agent',
                onPressed: _addAgent,
                icon: const Icon(Icons.add),
              ),
              IconButton(
                tooltip: 'Remove agent',
                onPressed: _agents.length > 1 ? _removeAgent : null,
                icon: const Icon(Icons.remove),
              ),
            ],
          ),
          for (var i = 0; i < _agents.length; i++)
            _buildAgentCard(i, _agents[i], catalog),
          const SizedBox(height: 8),
          SwitchListTile(
            key: const ValueKey('web-search-toggle'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow agents to search the web'),
            subtitle: widget.webSearchAvailable
                ? null
                : const Text(
                    'Add a Google API key and search engine ID in settings'),
            value: _webSearchEnabled,
            onChanged: widget.webSearchAvailable
                ? (value) => setState(() => _webSearchEnabled = value)
                : null,
          ),
          const SizedBox(height: 16),
          Text('Turn order', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          SegmentedButton<TurnOrder>(
            segments: const [
              ButtonSegment(
                value: TurnOrder.sequential,
                label: Text('Sequential'),
                icon: Icon(Icons.format_list_numbered),
              ),
              ButtonSegment(
                value: TurnOrder.random,
                label: Text('Random'),
                icon: Icon(Icons.shuffle),
              ),
            ],
            selected: {_turnOrder},
            onSelectionChanged: (selection) =>
                setState(() => _turnOrder = selection.first),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _waitController,
            keyboardType: TextInputType.number,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Wait between calls',
              suffixText: 'sec',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: error == null ? _start : null,
              icon: const Icon(Icons.play_arrow),
              label: const Text('Start simulation'),
            ),
          ),
          if (error != null) ...[
            const SizedBox(height: 8),
            Text(
              error,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAgentCard(int index, _AgentRow row, ModelCatalog catalog) {
    final bases = catalog.baseModels;
    final variants = row.model.isEmpty ? <String>[] : catalog.variantsOf(row.model);
    final selectedVariant = _selectedVariant(row, catalog);

    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        children: [
          TextField(
            key: ValueKey('agent-name-$index'),
            controller: row.nameController,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Agent ${index + 1} name',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          InputDecorator(
            decoration: const InputDecoration(
              labelText: 'Model',
              border: OutlineInputBorder(),
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: ValueKey('agent-model-$index'),
                isExpanded: true,
                value: bases.contains(row.model) ? row.model : null,
                hint: Text(
                  bases.isEmpty
                      ? 'No models - pull them in settings'
                      : 'Select model',
                ),
                items: [
                  for (final base in bases)
                    DropdownMenuItem(
                      value: base,
                      child: Text(base, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: bases.isEmpty
                    ? null
                    : (value) {
                        if (value != null) _onModelChanged(row, value);
                      },
              ),
            ),
          ),
          if (variants.isNotEmpty) ...[
            const SizedBox(height: 8),
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Variant',
                border: OutlineInputBorder(),
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: ValueKey('agent-variant-$index'),
                  isExpanded: true,
                  value: selectedVariant ?? '',
                  items: [
                    if (catalog.baseListedAlone(row.model))
                      const DropdownMenuItem(value: '', child: Text('None')),
                    for (final variant in variants)
                      DropdownMenuItem(value: variant, child: Text(variant)),
                  ],
                  onChanged: (value) => setState(() {
                    row.variant =
                        (value == null || value.isEmpty) ? null : value;
                  }),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: widget.voices.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'No TTS voices found',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      )
                    : InputDecorator(
                        decoration: const InputDecoration(
                          labelText: 'Voice',
                          border: OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(
                              horizontal: 12, vertical: 4),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<TtsVoice?>(
                            key: ValueKey('agent-voice-$index'),
                            isExpanded: true,
                            value: row.voice,
                            items: [
                              const DropdownMenuItem<TtsVoice?>(
                                child: Text('Default'),
                              ),
                              for (final voice in widget.voices)
                                DropdownMenuItem<TtsVoice?>(
                                  value: voice,
                                  child: Text(
                                    '${voice.locale} - ${voice.name}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (value) =>
                                setState(() => row.voice = value),
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 96,
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Speed',
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<double>(
                      key: ValueKey('agent-speed-$index'),
                      isExpanded: true,
                      value: row.speed,
                      items: [
                        for (final speed in _speedPresets)
                          DropdownMenuItem(
                            value: speed,
                            child: Text(
                              _speedLabel(speed),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) =>
                          setState(() => row.speed = value ?? 1.0),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Preview voice',
                onPressed: widget.onPreviewVoice == null
                    ? null
                    : () => widget.onPreviewVoice!(
                          row.voice?.name,
                          row.voice?.locale,
                          row.speed,
                        ),
                icon: const Icon(Icons.volume_up),
              ),
            ],
          ),
        ],
      ),
    );
  }
}