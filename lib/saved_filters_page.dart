import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'app_log.dart';
import 'floating_actions.dart';
import 'saved_filters.dart';
import 'transaction_filter_options.dart';
import 'transaction_filter_sheet.dart';

class SavedFiltersPage extends StatefulWidget {
  const SavedFiltersPage({
    super.key,
    required this.settings,
    required this.onSave,
  });

  final SavedFilterSettings settings;
  final Future<void> Function(SavedFilterSettings) onSave;

  @override
  State<SavedFiltersPage> createState() => _SavedFiltersPageState();
}

class _SavedFiltersPageState extends State<SavedFiltersPage> {
  late var _settings = widget.settings;
  final _name = TextEditingController();
  final _selected = <String>{};
  // The applied filters waiting for a name.
  ({String id, TransactionFilterOptions options})? _draft;
  String? _nameError;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _persist(
    SavedFilterSettings settings, {
    required String successEvent,
    required Map<String, Object> fields,
  }) async {
    if (_saving) return;
    final logFields = {
      ...fields,
      'filters': settings.filters.length,
      'hasDefault': settings.defaultId != null,
    };
    AppLog.debug('saved_filters.save_started', logFields);
    setState(() => _saving = true);
    try {
      await widget.onSave(settings);
      AppLog.info(successEvent, logFields);
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _draft = null;
        _selected.clear();
      });
    } catch (error, stack) {
      AppLog.error('saved_filters.save_failed', error, stack, logFields);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Couldn’t save your filters. Try again.')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openFilters([SavedFilter? filter]) async {
    if (filter == null) {
      AppLog.debug('saved_filters.create_opened', {
        'filters': _settings.filters.length,
      });
    }
    TransactionFilterOptions? applied;
    await showTransactionFilterSheet(
      context,
      initial: filter?.options ?? const TransactionFilterOptions(),
      requireFilters: true,
      onApply: (options) async {
        applied = options;
        return true;
      },
    );
    final options = applied;
    if (options == null || !mounted) return;
    final id = filter?.id ?? const Uuid().v4();
    AppLog.debug('saved_filters.naming_started', {
      'filterId': id,
      'creating': filter == null,
    });
    setState(() {
      _draft = (id: id, options: options);
      _name.text = filter?.name ?? '';
      _nameError = null;
    });
  }

  Future<void> _saveDraft() async {
    final draft = _draft;
    if (draft == null || _saving) return;
    final error = _settings.nameError(_name.text, id: draft.id);
    if (error != null) {
      AppLog.debug('saved_filters.name_rejected', {'filterId': draft.id});
      setState(() => _nameError = error);
      return;
    }
    await _persist(
      _settings.withFilter(
        SavedFilter(id: draft.id, name: _name.text, options: draft.options),
      ),
      successEvent: _settings.byId(draft.id) == null
          ? 'saved_filters.created'
          : 'saved_filters.updated',
      fields: {'filterId': draft.id},
    );
  }

  Future<void> _toggleDefault(String id) {
    final isDefault = id == _settings.defaultId;
    return _persist(
      _settings.withDefault(isDefault ? null : id),
      successEvent: 'saved_filters.default_changed',
      fields: {'filterId': id},
    );
  }

  Future<void> _delete(Set<String> ids) async {
    final count = ids.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          count == 1 ? 'Delete saved filter?' : 'Delete $count saved filters?',
        ),
        content: const Text('Your transactions will not change.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _persist(
      _settings.without(ids),
      successEvent: 'saved_filters.deleted',
      fields: {'deleted': count},
    );
  }

  void _toggleSelection(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _handleBack(bool didPop, Object? _) {
    if (didPop || _saving) return;
    AppLog.debug('saved_filters.selection_cleared_by_back', {
      'selected': _selected.length,
    });
    setState(_selected.clear);
  }

  String _summary(TransactionFilterOptions options) {
    String labels(Iterable<String> values, String plural) =>
        values.length > 2 ? '${values.length} $plural' : values.join(', ');
    return [
      ?options.direction?.label,
      if (options.categories case final categories?)
        labels(categories.map((category) => category.label), 'categories'),
      if (options.paymentModes case final modes?)
        labels(modes.map((mode) => mode.label), 'payment modes'),
    ].join(' · ');
  }

  Widget _nameRow() => Card(
    key: const ValueKey('saved-filter-name'),
    margin: const EdgeInsets.only(bottom: 8),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _name,
              autofocus: true,
              enabled: !_saving,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              // Leaves room for the error below the field.
              scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 160),
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: 'Filter name',
                errorText: _nameError,
                errorMaxLines: 4,
              ),
              onChanged: (_) {
                if (_nameError != null) setState(() => _nameError = null);
              },
              // Unlike onSubmitted, this keeps focus when the name is rejected.
              onEditingComplete: _saveDraft,
            ),
          ),
          IconButton(
            tooltip: 'Save filter',
            onPressed: _saving ? null : _saveDraft,
            icon: const Icon(Icons.check),
          ),
          IconButton(
            tooltip: 'Cancel',
            onPressed: _saving ? null : () => setState(() => _draft = null),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    ),
  );

  Widget _swipeBackground(
    IconData icon, {
    required AlignmentDirectional alignment,
    required Color color,
    required Color iconColor,
  }) => Container(
    alignment: alignment,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Icon(icon, color: iconColor),
  );

  Widget _filterRow(SavedFilter filter) {
    final colors = Theme.of(context).colorScheme;
    final isDefault = filter.id == _settings.defaultId;
    final selecting = _selected.isNotEmpty;
    final selected = _selected.contains(filter.id);
    final enabled = !_saving && _draft == null;
    final canSwipe = enabled && !selecting;
    return Padding(
      key: ValueKey(filter.id),
      padding: const EdgeInsets.only(bottom: 8),
      child: Dismissible(
        key: ValueKey(filter.id),
        direction: canSwipe
            ? DismissDirection.horizontal
            : DismissDirection.none,
        background: _swipeBackground(
          isDefault ? Icons.star_outline : Icons.star,
          alignment: AlignmentDirectional.centerStart,
          color: colors.primaryContainer,
          iconColor: colors.onPrimaryContainer,
        ),
        secondaryBackground: _swipeBackground(
          Icons.delete_outline,
          alignment: AlignmentDirectional.centerEnd,
          color: colors.error,
          iconColor: colors.onError,
        ),
        confirmDismiss: (direction) async {
          await (direction == DismissDirection.endToStart
              ? _delete({filter.id})
              : _toggleDefault(filter.id));
          return false;
        },
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: Semantics(
            customSemanticsActions: {
              if (canSwipe) ...{
                const CustomSemanticsAction(label: 'Delete saved filter'): () =>
                    _delete({filter.id}),
                CustomSemanticsAction(
                  label: isDefault ? 'Remove default' : 'Set as default',
                ): () =>
                    _toggleDefault(filter.id),
              },
            },
            child: ListTile(
              selected: selected,
              leading: selecting
                  ? Checkbox(
                      value: selected,
                      onChanged: enabled
                          ? (_) => _toggleSelection(filter.id)
                          : null,
                    )
                  : null,
              title: Text(filter.name),
              subtitle: Text(_summary(filter.options)),
              trailing: isDefault
                  ? Icon(
                      Icons.star,
                      color: colors.primary,
                      semanticLabel: 'Default',
                    )
                  : null,
              onTap: !enabled
                  ? null
                  : selecting
                  ? () => _toggleSelection(filter.id)
                  : () => _openFilters(filter),
              onLongPress: canSwipe ? () => _toggleSelection(filter.id) : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _selectionActions() {
    final colors = Theme.of(context).colorScheme;
    final ids = {..._selected};
    final single = ids.length == 1 ? ids.single : null;
    final isDefault = single != null && single == _settings.defaultId;
    return Material(
      color: colors.surfaceContainerHigh,
      elevation: 6,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Cancel',
              onPressed: _saving ? null : () => setState(_selected.clear),
              icon: const Icon(Icons.close),
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: isDefault ? 'Remove default' : 'Set as default',
              onPressed: _saving || single == null
                  ? null
                  : () => _toggleDefault(single),
              icon: Icon(isDefault ? Icons.star : Icons.star_outline),
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              tooltip: 'Delete',
              style: IconButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: _saving ? null : () => _delete(ids),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filters = _settings.filters;
    final draft = _draft;
    final selecting = _selected.isNotEmpty;
    return PopScope(
      canPop: !selecting && !_saving,
      onPopInvokedWithResult: _handleBack,
      child: Scaffold(
        appBar: AppBar(title: const Text('Saved Filters')),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: FloatingActions(
                centered: selecting,
                action: selecting
                    ? _selectionActions()
                    : draft != null
                    ? null
                    : FloatingActionButton(
                        heroTag: null,
                        tooltip: 'Create saved filter',
                        onPressed: _saving ? null : _openFilters,
                        child: const Icon(Icons.add),
                      ),
                // Not lazy, so focusing a new name field can scroll to it.
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 96),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (filters.isEmpty && draft == null)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 36),
                          child: Text(
                            'No saved filters yet.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      for (final filter in filters)
                        filter.id == draft?.id
                            ? _nameRow()
                            : _filterRow(filter),
                      if (draft != null && _settings.byId(draft.id) == null)
                        _nameRow(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
