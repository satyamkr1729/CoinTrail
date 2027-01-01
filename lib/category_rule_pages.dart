import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'floating_actions.dart';
import 'rules.dart';
import 'search_field.dart';
import 'transaction_category.dart';

class CategoryRulesPage extends StatefulWidget {
  const CategoryRulesPage({
    required this.settings,
    required this.onSave,
    super.key,
  });

  final CategoryRuleSettings settings;
  final Future<void> Function(CategoryRuleSettings settings) onSave;

  @override
  State<CategoryRulesPage> createState() => _CategoryRulesPageState();
}

class _CategoryRulesPageState extends State<CategoryRulesPage> {
  late var _settings = widget.settings;
  final _search = TextEditingController();
  final _selected = <String>{};
  // The unsaved rule order while reordering.
  List<CategoryRule>? _draftOrder;
  bool _saving = false;

  String get _searchQuery => _search.text.trim().toLowerCase();

  List<CategoryRule> get _visibleRules {
    final query = _searchQuery;
    return query.isEmpty
        ? _draftOrder ?? _settings.rules
        : [
            for (final rule in _settings.rules)
              if (rule.name.toLowerCase().contains(query)) rule,
          ];
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<bool> _persist(
    CategoryRuleSettings settings, {
    required String operation,
    String? ruleId,
    Map<String, Object> details = const {},
    bool announceFailure = true,
  }) async {
    if (_saving) return false;
    final fields = {
      'operation': operation,
      'ruleId': ?ruleId,
      ...details,
      'rules': settings.rules.length,
      'searchActive': _searchQuery.isNotEmpty,
    };
    AppLog.debug('category_rules.save_started', fields);
    setState(() => _saving = true);
    try {
      await widget.onSave(settings);
      if (mounted) setState(() => _settings = settings);
      return true;
    } catch (error, stack) {
      AppLog.error('category_rules.save_failed', error, stack, fields);
      if (mounted && announceFailure) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Couldn’t save category rules. Try again.'),
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _changeDefault(
    TransactionDirection direction,
    TransactionCategory? category,
  ) {
    if (category == null ||
        category == _settings.defaultForDirection(direction)) {
      return;
    }
    final settings = switch (direction) {
      TransactionDirection.debit => _settings.copyWith(debitDefault: category),
      TransactionDirection.credit => _settings.copyWith(
        creditDefault: category,
      ),
    };
    _persist(settings, operation: '${direction.name}_default');
  }

  void _edit(CategoryRule? previous) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => _CategoryRuleEditorPage(
          previous: previous,
          onSave: (rule) {
            final rules = [..._settings.rules];
            if (previous == null) {
              rules.add(rule);
            } else {
              rules[rules.indexWhere((existing) => existing.id == rule.id)] =
                  rule;
            }
            return _persist(
              _settings.copyWith(rules: rules),
              operation: previous == null ? 'create' : 'edit',
              ruleId: rule.id,
              announceFailure: false,
            );
          },
        ),
      ),
    );
    if (previous == null) {
      AppLog.debug('category_rules.create_opened', {
        'rules': _settings.rules.length,
      });
    } else if (_searchQuery.isNotEmpty) {
      AppLog.info('category_rules.search_result_opened', {
        'ruleId': previous.id,
      });
    }
  }

  void _toggleSelection(String id) {
    setState(() {
      if (!_selected.remove(id)) _selected.add(id);
    });
  }

  void _startReorder() {
    AppLog.debug('category_rules.reorder_started', {
      'rules': _settings.rules.length,
    });
    setState(() {
      _selected.clear();
      _draftOrder = [..._settings.rules];
    });
  }

  void _moveRule(int from, int to) {
    final draft = _draftOrder;
    // Screen-reader reorder actions stay available while saving.
    if (draft == null || _saving || from == to) return;
    final rule = draft[from];
    AppLog.debug('category_rules.rule_moved', {
      'ruleId': rule.id,
      'from': from + 1,
      'to': to + 1,
    });
    setState(() {
      draft
        ..removeAt(from)
        ..insert(to, rule);
    });
  }

  void _leaveReorder({required bool changed}) {
    AppLog.debug('category_rules.reorder_finished', {'changed': changed});
    setState(() => _draftOrder = null);
  }

  Future<void> _saveOrder() async {
    final draft = _draftOrder;
    if (draft == null || _saving) return;
    if (listEquals(draft, _settings.rules)) {
      _leaveReorder(changed: false);
      return;
    }
    final saved = await _persist(
      _settings.copyWith(rules: draft),
      operation: 'reorder',
    );
    if (!saved) return;
    AppLog.info('category_rules.reordered', {'rules': draft.length});
    if (mounted) setState(() => _draftOrder = null);
  }

  Future<void> _handleBack(bool didPop, Object? _) async {
    if (didPop || _saving) return;
    final draft = _draftOrder;
    if (draft == null) {
      AppLog.debug('category_rules.selection_cleared_by_back', {
        'selected': _selected.length,
      });
      setState(_selected.clear);
      return;
    }
    if (listEquals(draft, _settings.rules)) {
      _leaveReorder(changed: false);
      return;
    }
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save changes?'),
        content: const Text('The order of your category rules has changed.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Discard'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (save == null || !mounted) return;
    if (save) {
      await _saveOrder();
    } else {
      _leaveReorder(changed: true);
    }
  }

  Future<void> _delete(Set<String> ids) async {
    final count = ids.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          count == 1
              ? 'Delete category rule?'
              : 'Delete $count category rules?',
        ),
        content: Text(
          count == 1
              ? 'It will stop assigning a category to new transactions.'
              : 'They will stop assigning categories to new transactions.',
        ),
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
    final rules = [
      for (final rule in _settings.rules)
        if (!ids.contains(rule.id)) rule,
    ];
    final saved = await _persist(
      _settings.copyWith(rules: rules),
      operation: 'delete',
      details: {'deleted': count},
    );
    if (!saved) return;
    AppLog.info('category_rules.deleted', {
      'deleted': count,
      'rules': rules.length,
    });
    if (mounted) setState(_selected.clear);
  }

  Widget _defaultCategory(TransactionDirection direction) => InputDecorator(
    decoration: InputDecoration(
      border: const OutlineInputBorder(),
      labelText: 'Default ${direction.label.toLowerCase()} category',
    ),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<TransactionCategory>(
        value: _settings.defaultForDirection(direction),
        isExpanded: true,
        isDense: true,
        items: [
          for (final category in TransactionCategory.forDirection(direction))
            DropdownMenuItem(value: category, child: CategoryLabel(category)),
        ],
        onChanged: _saving || _draftOrder != null
            ? null
            : (category) => _changeDefault(direction, category),
      ),
    ),
  );

  void _searchChanged(String _) {
    setState(_selected.clear);
    AppLog.debug('category_rules.search_changed', {
      'searchActive': _searchQuery.isNotEmpty,
      'results': _visibleRules.length,
    });
  }

  Widget _ruleCard(CategoryRule rule, {Widget? handle}) {
    final selecting = _selected.isNotEmpty;
    final selected = _selected.contains(rule.id);
    final enabled = !_saving && _draftOrder == null;
    final canSwipe = enabled && !selecting;
    return Padding(
      key: ValueKey(rule.id),
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        container: true,
        customSemanticsActions: {
          if (canSwipe)
            const CustomSemanticsAction(label: 'Delete category rule'): () =>
                _delete({rule.id}),
        },
        child: Dismissible(
          key: ValueKey(rule.id),
          direction: canSwipe
              ? DismissDirection.endToStart
              : DismissDirection.none,
          confirmDismiss: (_) async {
            await _delete({rule.id});
            return false;
          },
          child: Card(
            margin: EdgeInsets.zero,
            child: Row(
              children: [
                Expanded(
                  child: ListTile(
                    selected: selected,
                    leading: selecting
                        ? Checkbox(
                            value: selected,
                            onChanged: enabled
                                ? (_) => _toggleSelection(rule.id)
                                : null,
                          )
                        : null,
                    title: Text(rule.name),
                    subtitle: CategoryLabel(rule.category),
                    onTap: !enabled
                        ? null
                        : selecting
                        ? () => _toggleSelection(rule.id)
                        : () => _edit(rule),
                    onLongPress: canSwipe
                        ? () => _toggleSelection(rule.id)
                        : null,
                  ),
                ),
                ?handle,
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _dragHandle(int index) => ReorderableDragStartListener(
    index: index,
    enabled: !_saving,
    // The transparent box makes the area around the icon draggable.
    child: ColoredBox(
      color: Colors.transparent,
      child: SizedBox.square(
        dimension: kMinInteractiveDimension,
        child: Icon(
          Icons.drag_handle,
          color: _saving
              ? Theme.of(context).disabledColor
              : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    ),
  );

  Widget _selectionActions() {
    final colors = Theme.of(context).colorScheme;
    final ids = {..._selected};
    final canReorder = _searchQuery.isEmpty && _settings.rules.length > 1;
    return FloatingActionPill(
      children: [
        IconButton(
          tooltip: 'Cancel',
          onPressed: _saving ? null : () => setState(_selected.clear),
          icon: const Icon(Icons.close),
        ),
        IconButton(
          tooltip: 'Reorder',
          onPressed: _saving || !canReorder ? null : _startReorder,
          icon: const Icon(Icons.drag_handle),
        ),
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
    );
  }

  Widget _reorderActions() => FloatingActionPill(
    children: [
      IconButton.filled(
        tooltip: 'Save order',
        onPressed: _saving ? null : _saveOrder,
        icon: const Icon(Icons.check),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final query = _searchQuery;
    final visibleRules = _visibleRules;
    final reordering = _draftOrder != null;
    final showPill = reordering || _selected.isNotEmpty;
    return PopScope(
      canPop: !showPill && !_saving,
      onPopInvokedWithResult: _handleBack,
      child: Scaffold(
        appBar: AppBar(title: const Text('Category rules')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: FloatingActions(
                centered: showPill,
                action: reordering
                    ? _reorderActions()
                    : showPill
                    ? _selectionActions()
                    : FloatingActionButton(
                        heroTag: null,
                        tooltip: 'Create category rule',
                        onPressed: _saving ? null : () => _edit(null),
                        child: const Icon(Icons.add),
                      ),
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SearchField(
                              controller: _search,
                              enabled: !reordering,
                              hintText: 'Search by name',
                              clearTooltip: 'Clear category rule search',
                              onChanged: _searchChanged,
                            ),
                            const SizedBox(height: 16),
                            for (final direction
                                in TransactionDirection.values) ...[
                              _defaultCategory(direction),
                              const SizedBox(height: 12),
                            ],
                            if (query.isNotEmpty && visibleRules.isEmpty)
                              Semantics(
                                liveRegion: true,
                                child: const Text(
                                  'No category rules match your search.',
                                ),
                              ),
                            if (query.isEmpty && visibleRules.isNotEmpty) ...[
                              const Text(
                                'The first matching rule assigns the category.',
                              ),
                              const SizedBox(height: 4),
                            ],
                          ],
                        ),
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        0,
                        20,
                        showPill ? 96 : 80,
                      ),
                      sliver: reordering
                          ? SliverReorderableList(
                              itemCount: visibleRules.length,
                              itemBuilder: (context, index) => _ruleCard(
                                visibleRules[index],
                                handle: _dragHandle(index),
                              ),
                              onReorderItem: _moveRule,
                              proxyDecorator: (child, index, animation) =>
                                  CardTheme(elevation: 6, child: child),
                            )
                          : SliverList.list(
                              children: [
                                for (final rule in visibleRules)
                                  _ruleCard(rule),
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CategoryRuleEditorPage extends StatefulWidget {
  const _CategoryRuleEditorPage({required this.previous, required this.onSave});

  final CategoryRule? previous;
  final Future<bool> Function(CategoryRule rule) onSave;

  @override
  State<_CategoryRuleEditorPage> createState() =>
      _CategoryRuleEditorPageState();
}

class _CategoryRuleEditorPageState extends State<_CategoryRuleEditorPage> {
  late final _id = widget.previous?.id ?? const Uuid().v4();
  late final _name = TextEditingController(text: widget.previous?.name);
  late var _category = widget.previous?.category;
  late final _conditions = [
    for (final condition
        in widget.previous?.conditions ?? const <CategoryCondition>[])
      _CategoryConditionDraft(
        operator: condition.operator,
        field: condition.field,
        value: condition.value ?? '',
        connector: condition.connector,
      ),
  ];
  static final _fields = [
    for (final field in RuleField.values)
      if (field != RuleField.ignore) field,
  ];

  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _update(VoidCallback update) {
    setState(() {
      update();
      _error = null;
    });
  }

  void _clearError(String _) {
    if (_error != null) setState(() => _error = null);
  }

  Future<bool> _removeCondition(_CategoryConditionDraft condition) async {
    _update(() {
      _conditions.remove(condition);
      if (_conditions.isNotEmpty) _conditions.first.connector = null;
    });
    return true;
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final CategoryRule rule;
    try {
      final category = _category;
      if (category == null) throw const FormatException('Choose a category.');
      rule = CategoryRule(
        id: _id,
        name: _name.text.trim(),
        category: category,
        conditions: [
          for (final condition in _conditions) condition.toCondition(),
        ],
      );
    } on FormatException catch (error) {
      AppLog.debug('category_rule.validation_failed', {
        if (widget.previous != null) 'ruleId': _id,
        'conditions': _conditions.length,
      });
      setState(() => _error = error.message.toString());
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await widget.onSave(rule);
    if (!mounted) return;
    if (saved) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error = 'Couldn’t save the category rule. Try again.';
      });
    }
  }

  Widget _conditionRow(_CategoryConditionDraft condition) {
    final field = condition.field;
    final operators = field == null
        ? const <CategoryOperator>[]
        : CategoryOperator.forField(field);
    return _CategoryDeleteTarget(
      key: ObjectKey(condition),
      label: 'Delete condition',
      onDelete: _saving ? null : () => _removeCondition(condition),
      builder: (onLongPress) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onLongPress: onLongPress,
        child: Padding(
          key: const ValueKey('category-condition-row'),
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
          child: condition.operator == CategoryOperator.always
              ? ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: double.infinity,
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: const Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text('Always'),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (condition != _conditions.first) ...[
                      _dropdown(
                        label: 'Join',
                        value: condition.connector,
                        options: CategoryConnector.values,
                        optionLabel: (connector) => connector.label,
                        onChanged: (value) =>
                            _update(() => condition.connector = value),
                      ),
                      const SizedBox(height: 8),
                    ],
                    _dropdown(
                      label: 'Field',
                      value: field,
                      options: _fields,
                      optionLabel: (field) => field.label,
                      onChanged: (value) => _update(() {
                        condition.field = value;
                        if (value != null &&
                            !CategoryOperator.forField(value)
                                .contains(condition.operator)) {
                          condition.operator = null;
                        }
                      }),
                    ),
                    const SizedBox(height: 8),
                    _dropdown(
                      label: 'Operator',
                      value: condition.operator,
                      options: operators,
                      optionLabel: (operator) => operator.label,
                      onChanged: (value) =>
                          _update(() => condition.operator = value),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      initialValue: condition.value,
                      enabled: !_saving,
                      keyboardType: field == RuleField.amount
                          ? const TextInputType.numberWithOptions(decimal: true)
                          : TextInputType.text,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        labelText: 'Value',
                      ),
                      onChanged: (value) {
                        condition.value = value;
                        _clearError(value);
                      },
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _dropdown<T>({
    required String label,
    required T? value,
    required List<T> options,
    required String Function(T) optionLabel,
    required ValueChanged<T?> onChanged,
    Widget Function(T)? optionBuilder,
  }) => DropdownButtonFormField<T>(
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(
      border: const OutlineInputBorder(),
      labelText: label,
    ),
    items: [
      for (final option in options)
        DropdownMenuItem<T>(
          value: option,
          child:
              optionBuilder?.call(option) ??
              Text(optionLabel(option), overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: _saving || options.isEmpty ? null : onChanged,
  );

  @override
  Widget build(BuildContext context) {
    final editing = widget.previous != null;
    final colors = Theme.of(context).colorScheme;
    final hasAlways =
        _conditions.firstOrNull?.operator == CategoryOperator.always;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(editing ? 'Edit category rule' : 'Create category rule'),
        ),
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  TextFormField(
                    controller: _name,
                    enabled: !_saving,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'Rule name',
                    ),
                    onChanged: _clearError,
                  ),
                  const SizedBox(height: 12),
                  _dropdown(
                    label: 'Category',
                    value: _category,
                    options: TransactionCategory.values,
                    optionLabel: (category) => category.label,
                    optionBuilder: CategoryLabel.new,
                    onChanged: (value) => _update(() => _category = value),
                  ),
                  if (_category != null) ...[
                    const SizedBox(height: 16),
                    Material(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(8),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final condition in _conditions)
                            _conditionRow(condition),
                          if (!hasAlways)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                              child: Wrap(
                                spacing: 8,
                                children: [
                                  Tooltip(
                                    message: 'Add condition',
                                    child: OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        minimumSize: const Size(48, 40),
                                        padding: EdgeInsets.zero,
                                      ),
                                      onPressed: _saving
                                          ? null
                                          : () => _update(
                                              () => _conditions.add(
                                                _CategoryConditionDraft(),
                                              ),
                                            ),
                                      child: const Icon(Icons.add),
                                    ),
                                  ),
                                  if (_conditions.isEmpty)
                                    OutlinedButton(
                                      onPressed: _saving
                                          ? null
                                          : () => _update(
                                              () => _conditions.add(
                                                _CategoryConditionDraft(
                                                  operator:
                                                      CategoryOperator.always,
                                                ),
                                              ),
                                            ),
                                      child: const Text('Always'),
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error case final error?)
                  Semantics(
                    liveRegion: true,
                    child: Text(error, style: TextStyle(color: colors.error)),
                  ),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(
                    _saving
                        ? 'Saving…'
                        : editing
                        ? 'Save changes'
                        : 'Save rule',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CategoryConditionDraft {
  _CategoryConditionDraft({
    this.operator,
    this.field,
    this.value = '',
    this.connector,
  });

  CategoryOperator? operator;
  RuleField? field;
  String value;
  CategoryConnector? connector;

  CategoryCondition toCondition() {
    final operator = this.operator;
    if (operator == null) {
      throw const FormatException(
        'Choose a field and operator for each condition.',
      );
    }
    return CategoryCondition(
      operator: operator,
      field: field,
      value: operator == CategoryOperator.always ? null : value.trim(),
      connector: connector,
    );
  }
}

class _CategoryDeleteTarget extends StatelessWidget {
  const _CategoryDeleteTarget({
    required super.key,
    required this.label,
    required this.onDelete,
    required this.builder,
  });

  final String label;
  final Future<bool> Function()? onDelete;
  final Widget Function(VoidCallback? onLongPress) builder;

  Future<bool> _confirm(BuildContext context) async {
    return await showModalBottomSheet<bool>(
          context: context,
          builder: (context) => SafeArea(
            child: ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(label),
              onTap: () => Navigator.of(context).pop(true),
            ),
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final delete = onDelete;
    if (delete == null) return builder(null);

    Future<void> openDelete(String interaction) async {
      if (await _confirm(context) && context.mounted && await delete()) {
        AppLog.debug('rule.category_delete_confirmed', {
          'label': label,
          'interaction': interaction,
        });
      }
    }

    void openContextAction() => openDelete('context_action');

    return Semantics(
      container: true,
      customSemanticsActions: {
        CustomSemanticsAction(label: label): openContextAction,
      },
      child: Dismissible(
        key: key!,
        direction: DismissDirection.endToStart,
        confirmDismiss: (_) async {
          await openDelete('swipe');
          return false;
        },
        child: builder(openContextAction),
      ),
    );
  }
}
