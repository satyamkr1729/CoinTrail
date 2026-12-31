import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'rules.dart';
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
  static const _toolbarControlHeight = 44.0;
  late var _settings = widget.settings;
  final _search = TextEditingController();
  bool _saving = false;

  String get _searchQuery => _search.text.trim().toLowerCase();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<bool> _persist(
    CategoryRuleSettings settings, {
    required String operation,
    String? ruleId,
    Map<String, Object> positions = const {},
    bool announceFailure = true,
  }) async {
    if (_saving) return false;
    final fields = {
      'operation': operation,
      'ruleId': ?ruleId,
      ...positions,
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
    if (previous != null && _searchQuery.isNotEmpty) {
      AppLog.info('category_rules.search_result_opened', {
        'ruleId': previous.id,
      });
    }
  }

  Future<void> _moveRule(int from, int to) async {
    // Screen-reader reorder actions stay available while saving.
    if (_saving || from == to) return;
    final previous = _settings;
    final rules = [...previous.rules];
    final rule = rules.removeAt(from);
    rules.insert(to, rule);
    final settings = previous.copyWith(rules: rules);
    final positions = {'from': from + 1, 'to': to + 1};
    setState(() => _settings = settings);
    final saved = await _persist(
      settings,
      operation: 'move',
      ruleId: rule.id,
      positions: positions,
    );
    if (saved) {
      AppLog.info('category_rules.reordered', {
        'ruleId': rule.id,
        ...positions,
        'rules': rules.length,
      });
    } else if (mounted) {
      setState(() => _settings = previous);
    }
  }

  Future<bool> _deleteRule(CategoryRule rule) => _persist(
    _settings.copyWith(
      rules: [
        for (final existing in _settings.rules)
          if (existing.id != rule.id) existing,
      ],
    ),
    operation: 'delete',
    ruleId: rule.id,
  );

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
        onChanged: _saving
            ? null
            : (category) => _changeDefault(direction, category),
      ),
    ),
  );

  Widget _searchField(int resultCount) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 224),
      child: TextField(
        controller: _search,
        style: Theme.of(context).textTheme.bodyMedium,
        textInputAction: TextInputAction.search,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => AppLog.debug('category_rules.search_submitted', {
          'results': resultCount,
        }),
        decoration: InputDecoration(
          border: const OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(24)),
          ),
          labelText: 'Search by name',
          floatingLabelBehavior: FloatingLabelBehavior.never,
          filled: true,
          fillColor: Theme.of(context).colorScheme.surfaceContainerLow,
          isDense: true,
          contentPadding: const EdgeInsetsDirectional.fromSTEB(0, 8, 12, 8),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 36,
            minHeight: _toolbarControlHeight,
          ),
          prefixIcon: const Icon(Icons.search, size: 18),
          suffixIcon: _search.text.isEmpty
              ? null
              : IconButton(
                  style: IconButton.styleFrom(
                    minimumSize: const Size(40, _toolbarControlHeight),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: EdgeInsets.zero,
                  ),
                  tooltip: 'Clear category rule search',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(_search.clear),
                ),
          suffixIconConstraints: const BoxConstraints(
            minWidth: 40,
            minHeight: _toolbarControlHeight,
          ),
        ),
      ),
    ),
  );

  Widget _ruleCard(CategoryRule rule, {Widget? handle}) => Padding(
    key: ValueKey(rule.id),
    padding: const EdgeInsets.only(top: 8),
    child: _CategoryDeleteTarget(
      key: ValueKey(rule.id),
      label: 'Delete category rule',
      onDelete: _saving ? null : () => _deleteRule(rule),
      builder: (onLongPress) => Card(
        margin: EdgeInsets.zero,
        child: Row(
          children: [
            Expanded(
              child: ListTile(
                title: Text(rule.name),
                subtitle: CategoryLabel(rule.category),
                onTap: _saving ? null : () => _edit(rule),
                onLongPress: onLongPress,
              ),
            ),
            ?handle,
          ],
        ),
      ),
    ),
  );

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

  @override
  Widget build(BuildContext context) {
    final query = _searchQuery;
    final visibleRules = query.isEmpty
        ? _settings.rules
        : [
            for (final rule in _settings.rules)
              if (rule.name.toLowerCase().contains(query)) rule,
          ];
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: const Text('Category rules')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(
                                    64,
                                    _toolbarControlHeight,
                                  ),
                                ),
                                onPressed: _saving ? null : () => _edit(null),
                                child: const Text('Create new +'),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: _searchField(visibleRules.length),
                              ),
                            ],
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
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    sliver: query.isEmpty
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
                              for (final rule in visibleRules) _ruleCard(rule),
                            ],
                          ),
                  ),
                ],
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
