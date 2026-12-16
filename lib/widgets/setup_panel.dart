import 'package:flutter/material.dart';

import '../instruction_enhancer.dart';
import '../models.dart';
import '../theme.dart';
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
    this.scenarios = const [],
    this.onSaveScenario,
    this.onDeleteScenario,
    this.running = false,
  });

  final RunConfig? initialConfig;
  final List<String> modelIds;
  final List<TtsVoice> voices;
  final bool hasEndpoint;
  final VoidCallback onOpenSettings;
  final ValueChanged<RunConfig> onStart;

  /// Saved setups offered in the scenario bar.
  final List<SavedScenario> scenarios;
  final void Function(String name, RunConfig config)? onSaveScenario;
  final void Function(String id)? onDeleteScenario;

  /// Disables run-scoped actions while a simulation is live.
  final bool running;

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

/// Asks for the scenario name, pre-filled with the loaded one.
class _ScenarioNameDialog extends StatefulWidget {
  const _ScenarioNameDialog({required this.initialName});

  final String initialName;

  @override
  State<_ScenarioNameDialog> createState() => _ScenarioNameDialogState();
}

class _ScenarioNameDialogState extends State<_ScenarioNameDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Save scenario'),
      content: TextField(
        key: const ValueKey('scenario-name'),
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Name'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('Save'),
        ),
      ],
    );
  }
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
  SavedScenario? _loadedScenario;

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
    final loaded = _loadedScenario;
    if (loaded != null &&
        !widget.scenarios.any((scenario) => scenario.id == loaded.id)) {
      _loadedScenario = null; // deleted elsewhere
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
      // No catalog yet: keep the saved model/variant so a loaded scenario
      // reappears once models load. Start validation already blocks unusable
      // configs, and didUpdateWidget re-clamps when the catalog arrives.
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
    // No catalog to judge against: keep the saved variant instead of wiping it.
    if (catalog.baseModels.isEmpty) return row.variant;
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

  RunConfig _snapshotConfig() => RunConfig(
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
        waitBetweenCallsSeconds:
            int.tryParse(_waitController.text.trim()) ?? 0,
        webSearchEnabled: _webSearchEnabled,
      );

  void _start() {
    if (_validationError != null) return;
    widget.onStart(_snapshotConfig());
  }

  void _loadScenario(SavedScenario scenario) {
    setState(() {
      _loadedScenario = scenario;
      _applyConfig(scenario.config);
    });
  }

  /// Replaces the whole form with [config]. Old rows are disposed later: their
  /// TextFields still referenced the controllers this frame.
  void _applyConfig(RunConfig config) {
    _environmentController.text = config.environmentInstructions;
    _waitController.text = '${config.waitBetweenCallsSeconds}';
    _turnOrder = config.turnOrder;
    _webSearchEnabled = config.webSearchEnabled;
    _removedRows.addAll(_agents);
    _agents.clear();
    final catalog = _catalog;
    for (final agent in config.agents) {
      _agents.add(_restoreRow(agent, catalog));
    }
    if (_agents.isEmpty) _agents.add(_freshRow(catalog));
  }

  Future<void> _saveScenario() async {
    final save = widget.onSaveScenario;
    if (save == null) return;
    final name = await showDialog<String>(
      context: context,
      builder: (_) =>
          _ScenarioNameDialog(initialName: _loadedScenario?.name ?? ''),
    );
    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty) return;
    save(trimmed, _snapshotConfig());
  }

  void _deleteScenario() {
    final scenario = _loadedScenario;
    final delete = widget.onDeleteScenario;
    if (scenario == null || delete == null) return;
    delete(scenario.id);
    setState(() => _loadedScenario = null);
  }

  Widget _buildScenarioBar(ThemeData theme) {
    final scenarios = widget.scenarios;
    final loadedId = _loadedScenario?.id;
    final value = scenarios.any((scenario) => scenario.id == loadedId)
        ? loadedId
        : null;
    return Row(
      children: [
        Expanded(
          child: InputDecorator(
            decoration: const InputDecoration(
              labelText: 'Scenario',
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const ValueKey('scenario-dropdown'),
                isExpanded: true,
                value: value,
                hint: Text(
                  scenarios.isEmpty ? 'No saved scenarios' : 'Load a scenario',
                  overflow: TextOverflow.ellipsis,
                ),
                items: [
                  for (final scenario in scenarios)
                    DropdownMenuItem(
                      value: scenario.id,
                      child: Text(
                        scenario.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: scenarios.isEmpty || widget.running
                    ? null
                    : (id) {
                        if (id == null) return;
                        _loadScenario(
                          scenarios.firstWhere((scenario) => scenario.id == id),
                        );
                      },
              ),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('scenario-save'),
          tooltip: 'Save scenario',
          onPressed: widget.running || widget.onSaveScenario == null
              ? null
              : _saveScenario,
          icon: const Icon(Icons.save_outlined),
        ),
        IconButton(
          key: const ValueKey('scenario-delete'),
          tooltip: 'Delete scenario',
          onPressed: widget.running ||
                  _loadedScenario == null ||
                  widget.onDeleteScenario == null
              ? null
              : _deleteScenario,
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    );
  }

  Widget _section(
    ThemeData theme,
    String title, {
    Widget? trailing,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: AppColors.accentText(theme.brightness),
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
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
          _buildScenarioBar(theme),
          const SizedBox(height: 12),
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
          _section(
            theme,
            'Environment',
            trailing: _buildEnhanceButton(),
            children: [
              TextField(
                controller: _environmentController,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(
                  hintText: 'Shared instructions sent to every agent',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _section(
            theme,
            'Agents',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Add agent',
                  onPressed: _addAgent,
                  icon: const Icon(Icons.add),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Remove agent',
                  onPressed: _agents.length > 1 ? _removeAgent : null,
                  icon: const Icon(Icons.remove),
                ),
              ],
            ),
            children: [
              for (var i = 0; i < _agents.length; i++)
                _buildAgentCard(i, _agents[i], catalog),
            ],
          ),
          const SizedBox(height: 12),
          _section(
            theme,
            'Turn order and timing',
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final order = SegmentedButton<TurnOrder>(
                    segments: const [
                      ButtonSegment(
                        value: TurnOrder.sequential,
                        label: Text('Sequential'),
                      ),
                      ButtonSegment(
                        value: TurnOrder.random,
                        label: Text('Random'),
                      ),
                    ],
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    selected: {_turnOrder},
                    onSelectionChanged: (selection) =>
                        setState(() => _turnOrder = selection.first),
                  );
                  final wait = SizedBox(
                    width: 88,
                    child: TextField(
                      key: const ValueKey('wait-field'),
                      controller: _waitController,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Wait',
                        suffixText: 's',
                        isDense: true,
                        border: OutlineInputBorder(),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      ),
                    ),
                  );
                  // Narrow phones: the two segment labels would clip, so stack.
                  if (constraints.maxWidth < 340) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        order,
                        const SizedBox(height: 8),
                        Align(alignment: Alignment.centerRight, child: wait),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: order),
                      const SizedBox(width: 8),
                      wait,
                    ],
                  );
                },
              ),
              SwitchListTile(
                key: const ValueKey('web-search-toggle'),
                contentPadding: EdgeInsets.zero,
                dense: true,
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
            ],
          ),
          const SizedBox(height: 16),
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
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  key: ValueKey('agent-name-$index'),
                  controller: row.nameController,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Agent ${index + 1}',
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Model',
                    isDense: true,
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: ValueKey('agent-model-$index'),
                      isExpanded: true,
                      value: bases.contains(row.model) ? row.model : null,
                      hint: Text(
                        bases.isEmpty ? 'No models' : 'Select',
                        overflow: TextOverflow.ellipsis,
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
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (variants.isNotEmpty) ...[
                Expanded(
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Variant',
                      isDense: true,
                      border: OutlineInputBorder(),
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        key: ValueKey('agent-variant-$index'),
                        isExpanded: true,
                        value: selectedVariant ?? '',
                        items: [
                          if (catalog.baseListedAlone(row.model))
                            const DropdownMenuItem(
                                value: '', child: Text('None')),
                          for (final variant in variants)
                            DropdownMenuItem(
                                value: variant, child: Text(variant)),
                        ],
                        onChanged: (value) => setState(() {
                          row.variant =
                              (value == null || value.isEmpty) ? null : value;
                        }),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              SizedBox(
                width: 92,
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Speed',
                    isDense: true,
                    border: OutlineInputBorder(),
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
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
                visualDensity: VisualDensity.compact,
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
          const SizedBox(height: 8),
          if (widget.voices.isEmpty)
            Text(
              'No TTS voices found',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            )
          else
            InputDecorator(
              decoration: const InputDecoration(
                labelText: 'Voice',
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
        ],
      ),
    );
  }
}