import 'package:flutter/material.dart';

/// Compact single-select with an inline search field and filtered list.
/// Used for model and variant pickers where a plain dropdown does not scale.
class SearchableDropdown<T> extends StatefulWidget {
  const SearchableDropdown({
    super.key,
    required this.items,
    required this.labelOf,
    required this.selected,
    required this.onSelected,
    this.hintText = 'Select',
    this.searchHintText = 'Search...',
    this.noMatchText = 'No models match',
    this.enabled = true,
    this.fieldKey,
    this.optionKeyPrefix,
    this.searchTextOf,
    this.label,
  });

  /// Short label shown on the collapsed control (e.g. 'Model').
  final String? label;

  final List<T> items;
  final String Function(T item) labelOf;

  /// Extra text the filter matches against (defaults to the label), e.g. the
  /// full ids behind a base model.
  final String Function(T item)? searchTextOf;
  final T? selected;
  final ValueChanged<T> onSelected;
  final String hintText;
  final String searchHintText;
  final String noMatchText;
  final bool enabled;

  /// Key for the inline search field, for tests.
  final Key? fieldKey;

  /// Prefix for option keys: 'agent-model-0' -> 'agent-model-0-m1'.
  final String? optionKeyPrefix;

  @override
  State<SearchableDropdown<T>> createState() => _SearchableDropdownState<T>();
}

class _SearchableDropdownState<T> extends State<SearchableDropdown<T>> {
  bool _open = false;
  String _query = '';

  List<T> get _filtered {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return widget.items;
    final textOf = widget.searchTextOf ?? widget.labelOf;
    return [
      for (final item in widget.items)
        if (textOf(item).toLowerCase().contains(query)) item,
    ];
  }

  void _close() {
    if (!_open) return;
    setState(() {
      _open = false;
      _query = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!_open) {
      return InkWell(
        onTap: widget.enabled
            ? () => setState(() {
                  _open = true;
                  _query = '';
                })
            : null,
        borderRadius: BorderRadius.circular(8),
        child: InputDecorator(
          decoration: InputDecoration(
            isDense: true,
            labelText: widget.label,
            border: const OutlineInputBorder(),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            suffixIcon: Icon(
              Icons.arrow_drop_down,
              color: widget.enabled ? null : theme.disabledColor,
            ),
          ),
          child: Text(
            widget.selected == null
                ? widget.hintText
                : widget.labelOf(widget.selected as T),
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: widget.enabled ? null : theme.disabledColor,
            ),
          ),
        ),
      );
    }
    final filtered = _filtered;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: TapRegion(
        onTapOutside: (_) => _close(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: widget.fieldKey,
              autofocus: true,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                isDense: true,
                hintText: widget.searchHintText,
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: IconButton(
                  tooltip: 'Close',
                  onPressed: _close,
                  icon: const Icon(Icons.close, size: 18),
                ),
                border: const OutlineInputBorder(),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
            ),
            const SizedBox(height: 4),
            Container(
              constraints: const BoxConstraints(maxHeight: 200),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainer,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        widget.noMatchText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final item = filtered[index];
                        return InkWell(
                          key: widget.optionKeyPrefix == null
                              ? null
                              : ValueKey(
                                  '${widget.optionKeyPrefix}-${widget.labelOf(item)}'),
                          onTap: () {
                            widget.onSelected(item);
                            _close();
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            child: Text(
                              widget.labelOf(item),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
