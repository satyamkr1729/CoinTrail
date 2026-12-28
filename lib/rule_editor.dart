import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'mail_content.dart';
import 'rules.dart';
import 'transaction_category.dart';
import 'transaction_timestamp.dart';

class MessagePage extends StatefulWidget {
  const MessagePage({
    required this.message,
    required this.rules,
    required this.onSaveRule,
    required this.onSaveTransaction,
    super.key,
  });

  final MailMessage message;
  final List<MailRule> rules;
  final Future<void> Function(MailRule rule) onSaveRule;
  final Future<bool> Function(MailRule rule, RuleValues values)
  onSaveTransaction;

  @override
  State<MessagePage> createState() => _MessagePageState();
}

class _MessagePageState extends State<MessagePage> {
  final _addedRules = <MailRule>[];

  Future<void> _createRule() async {
    final rule = await Navigator.of(context).push<MailRule>(
      MaterialPageRoute(
        builder: (context) =>
            RuleEditorPage(message: widget.message, onSave: widget.onSaveRule),
      ),
    );
    if (!mounted || rule == null) return;
    setState(() => _addedRules.add(rule));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Rule saved. Open another email to test it.'),
      ),
    );
  }

  void _testRules() {
    final saved = {
      for (final rule in [...widget.rules, ..._addedRules]) rule.id: rule,
    }.values;
    final sender = widget.message.header.sender.trim().toLowerCase();
    final rules = saved.where((rule) => rule.sender == sender).toList();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => _RulePreviewPage(
          message: widget.message,
          rules: rules,
          skippedSenders: saved.length - rules.length,
          onSave: widget.onSaveTransaction,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final header = message.header;
    final canCreate =
        message.body.trim().isNotEmpty && header.sender.isNotEmpty;
    final theme = Theme.of(context);
    final date = header.date;
    return Scaffold(
      appBar: AppBar(title: const Text('Email')),
      bottomNavigationBar: _ActionBar(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _testRules,
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Test rules'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              onPressed: canCreate ? _createRule : null,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Create rule'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          children: [
            Text(header.subject, style: theme.textTheme.headlineSmall),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  header.sender.isEmpty ? 'Unknown sender' : header.sender,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (date != null)
                  Text(
                    MaterialLocalizations.of(context)
                        .formatMediumDate(date.toLocal()),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            _EmailPaper(
              child: message.body.trim().isEmpty
                  ? const Text('This message has no readable text.')
                  : SelectableText(message.body, style: _emailStyle),
            ),
          ],
        ),
      ),
    );
  }
}

class RuleEditorPage extends StatefulWidget {
  const RuleEditorPage({
    required this.message,
    required this.onSave,
    this.previous,
    this.initialMarks = const [],
    super.key,
  });

  final MailMessage message;
  final Future<void> Function(MailRule rule) onSave;
  final MailRule? previous;
  final List<TextMark> initialMarks;

  @override
  State<RuleEditorPage> createState() => _RuleEditorPageState();
}

class _RuleEditorPageState extends State<RuleEditorPage> {
  late final _marks = [...widget.initialMarks];
  late final _categoryRules = [
    for (final rule in widget.previous?.categoryRules ?? const <CategoryRule>[])
      _CategoryRuleDraft.fromRule(rule),
  ];
  late var _direction =
      widget.previous?.direction ?? TransactionDirection.debit;
  late final _sentAt = widget.message.header.date ?? DateTime.now();
  late final _name = TextEditingController(
    text: widget.previous?.name ?? widget.message.header.subject,
  );
  bool _categoryRulesExpanded = false;
  bool _saving = false;
  String? _error;

  List<RuleField> get _conditionFields => [
    for (final field in RuleField.values)
      if (field != RuleField.ignore &&
          _marks.any((mark) => mark.field == field))
        field,
  ];

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _labelSelection(TextSelection selection) async {
    final field = await showModalBottomSheet<RuleField>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final field in RuleField.values)
                ListTile(
                  leading: Icon(_fieldIcon(field)),
                  title: Text(field.label),
                  subtitle: switch (field) {
                    RuleField.merchant => const Text(
                      'Who sent or received the payment',
                    ),
                    RuleField.instrument ||
                    RuleField.transactionDate ||
                    RuleField.transactionTime => const Text('Optional'),
                    RuleField.ignore => const Text(
                      'Exclude this text from the rule',
                    ),
                    RuleField.amount => const Text('Select only the number'),
                  },
                  onTap: () => Navigator.of(context).pop(field),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || field == null || _saving) return;

    final selected = widget.message.body.substring(
      selection.start,
      selection.end,
    );
    if (selected.trim().isEmpty) {
      setState(() => _error = 'Select some text first.');
      return;
    }

    final value = field == RuleField.ignore ? selected : selected.trim();
    if (field == RuleField.amount && parseAmountMinor(value) == null) {
      setState(() => _error = amountSelectionError);
      return;
    }
    final start = selection.start + selected.indexOf(value);
    final end = start + value.length;
    if (_marks.any(
      (mark) =>
          (field == RuleField.ignore || mark.field != field) &&
          start < mark.end &&
          end > mark.start,
    )) {
      setState(
        () => _error = 'Select text that does not overlap another label.',
      );
      return;
    }

    setState(() {
      if (field != RuleField.ignore) {
        _marks.removeWhere((mark) => mark.field == field);
      }
      _marks.add(TextMark(start, end, field));
      _marks.sort((a, b) => a.start.compareTo(b.start));
      _error = null;
    });
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final name = _name.text.trim();
    final categoryError = _validateCategoryRules();
    final MailRule rule;
    try {
      if (categoryError != null) throw FormatException(categoryError);
      rule = MailRule.fromSample(
        name: name,
        sample: widget.message,
        marks: _marks,
        direction: _direction,
        categoryRules: [for (final draft in _categoryRules) draft.toRule()],
        previous: widget.previous,
      );
    } on FormatException catch (error) {
      AppLog.debug('rule.validation_failed', {
        if (widget.previous case final previous?) 'ruleId': previous.id,
        if (name.isNotEmpty) 'ruleName': name,
        'labels': _marks.length,
        'categoryRules': _categoryRules.length,
      });
      setState(() {
        if (categoryError != null) _categoryRulesExpanded = true;
        _error = error.message.toString();
      });
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(rule);
      if (mounted) Navigator.of(context).pop(rule);
    } catch (error, stack) {
      AppLog.error('rule.save_failed', error, stack, {
        'ruleId': rule.id,
        'ruleName': rule.name,
        ...rule.categoryRuleLogFields,
      });
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Couldn’t save the rule. Try again.';
        });
      }
    }
  }

  String? _validateCategoryRules() {
    final categories = TransactionCategory.forDirection(_direction);
    final fields = _conditionFields;
    for (final (index, draft) in _categoryRules.indexed) {
      final rule = 'Category rule ${index + 1}';
      if (!categories.contains(draft.category)) {
        return '$rule needs a category for ${_direction.label.toLowerCase()} '
            'transactions.';
      }
      if (draft.conditions.isEmpty) {
        return '$rule needs a condition or Always.';
      }
      for (final (index, condition) in draft.conditions.indexed) {
        if (condition.operator == CategoryOperator.always) continue;
        if (index != 0 && condition.connector == null) {
          return '$rule needs AND or OR between its conditions.';
        }
        if (!fields.contains(condition.field)) {
          return '$rule needs a labeled field for each condition.';
        }
        if (condition.operator == null || condition.value.trim().isEmpty) {
          return '$rule needs an operator and value for each condition.';
        }
        if (condition.field == RuleField.amount &&
            parseAmountMinor(condition.value) == null) {
          return '$rule needs a valid amount, for example 1,250.50.';
        }
      }
    }
    return null;
  }

  void _updateCategoryRules(VoidCallback update) {
    setState(() {
      update();
      _error = null;
    });
  }

  void _moveCategoryRule(int from, int to) {
    _updateCategoryRules(() {
      final draft = _categoryRules.removeAt(from);
      _categoryRules.insert(to, draft);
    });
  }

  void _removeCategoryCondition(
    _CategoryRuleDraft draft,
    _CategoryConditionDraft condition,
  ) {
    _updateCategoryRules(() {
      draft.conditions.remove(condition);
      if (draft.conditions.isNotEmpty) draft.conditions.first.connector = null;
    });
  }

  Widget _categoryRulesPanel(ColorScheme colors) {
    final categories = TransactionCategory.forDirection(_direction);
    final fields = _conditionFields;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('The first matching rule assigns the category.'),
          for (final (index, draft) in _categoryRules.indexed)
            _categoryRuleCard(draft, index, categories, fields, colors),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _saving
                ? null
                : () => _updateCategoryRules(
                    () => _categoryRules.add(_CategoryRuleDraft()),
                  ),
            icon: const Icon(Icons.add),
            label: const Text('Add category rule'),
          ),
        ],
      ),
    );
  }

  Widget _categoryRuleCard(
    _CategoryRuleDraft draft,
    int index,
    List<TransactionCategory> categories,
    List<RuleField> fields,
    ColorScheme colors,
  ) {
    final category = draft.category;
    final validCategory = categories.contains(category);
    final hasAlways =
        draft.conditions.firstOrNull?.operator == CategoryOperator.always;
    Widget card(VoidCallback? onLongPress) => Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _CategoryDeleteTarget.longPressTarget(
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
              child: Row(
                children: [
                  Expanded(child: Text('Category rule ${index + 1}')),
                  IconButton(
                    tooltip: 'Move category rule up',
                    onPressed: _saving || index == 0
                        ? null
                        : () => _moveCategoryRule(index, index - 1),
                    icon: const Icon(Icons.keyboard_arrow_up),
                  ),
                  IconButton(
                    tooltip: 'Move category rule down',
                    onPressed: _saving || index + 1 == _categoryRules.length
                        ? null
                        : () => _moveCategoryRule(index, index + 1),
                    icon: const Icon(Icons.keyboard_arrow_down),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: _conditionDropdown<TransactionCategory>(
              label: 'Category',
              value: validCategory ? category : null,
              hint: category?.label,
              error: category != null && !validCategory
                  ? 'Choose a category for ${_direction.label.toLowerCase()} transactions.'
                  : null,
              options: categories,
              optionLabel: (category) => category.label,
              onChanged: (value) =>
                  _updateCategoryRules(() => draft.category = value),
            ),
          ),
          for (final condition in draft.conditions)
            _conditionRow(draft, condition, fields),
          if (category != null && !hasAlways)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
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
                      onPressed: _saving || fields.isEmpty
                          ? null
                          : () => _updateCategoryRules(
                              () => draft.conditions.add(
                                _CategoryConditionDraft(),
                              ),
                            ),
                      child: const Icon(Icons.add),
                    ),
                  ),
                  if (draft.conditions.isEmpty)
                    OutlinedButton(
                      onPressed: _saving
                          ? null
                          : () => _updateCategoryRules(() {
                              draft.conditions.add(
                                _CategoryConditionDraft(
                                  operator: CategoryOperator.always,
                                ),
                              );
                            }),
                      child: const Text('Always'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
    return Padding(
      key: ObjectKey(draft),
      padding: const EdgeInsets.only(top: 12),
      child: _CategoryDeleteTarget(
        key: ObjectKey(draft),
        label: 'Delete category rule',
        onDelete: _saving
            ? null
            : () => _updateCategoryRules(() => _categoryRules.remove(draft)),
        builder: card,
      ),
    );
  }

  Widget _conditionRow(
    _CategoryRuleDraft draft,
    _CategoryConditionDraft condition,
    List<RuleField> fields,
  ) {
    final field = condition.field;
    final validField = fields.contains(field);
    final operators = field != null && validField
        ? CategoryOperator.forField(field)
        : const <CategoryOperator>[];
    final contents = Padding(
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
                if (condition != draft.conditions.first) ...[
                  _conditionDropdown<CategoryConnector>(
                    label: 'Join',
                    value: condition.connector,
                    options: CategoryConnector.values,
                    optionLabel: (connector) => connector.label,
                    onChanged: (value) =>
                        _updateCategoryRules(() => condition.connector = value),
                  ),
                  const SizedBox(height: 8),
                ],
                _conditionDropdown<RuleField>(
                  label: 'Field',
                  value: validField ? field : null,
                  hint: field?.label,
                  error: field != null && !validField
                      ? 'Label this field in the email sample or choose another.'
                      : null,
                  options: fields,
                  optionLabel: (field) => field.label,
                  onChanged: (value) => _updateCategoryRules(() {
                    condition.field = value;
                    if (value != null &&
                        !CategoryOperator.forField(value)
                            .contains(condition.operator)) {
                      condition.operator = null;
                    }
                  }),
                ),
                const SizedBox(height: 8),
                _conditionDropdown<CategoryOperator>(
                  label: 'Operator',
                  value: operators.contains(condition.operator)
                      ? condition.operator
                      : null,
                  hint: condition.operator?.label,
                  options: operators,
                  optionLabel: (operator) => operator.label,
                  onChanged: (value) =>
                      _updateCategoryRules(() => condition.operator = value),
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
                    if (_error != null) setState(() => _error = null);
                  },
                ),
              ],
            ),
    );
    return _CategoryDeleteTarget(
      key: ObjectKey(condition),
      label: 'Delete condition',
      onDelete: _saving
          ? null
          : () => _removeCategoryCondition(draft, condition),
      builder: (onLongPress) => _CategoryDeleteTarget.longPressTarget(
        onLongPress: onLongPress,
        child: contents,
      ),
    );
  }

  Widget _conditionDropdown<T>({
    required String label,
    required T? value,
    required Iterable<T> options,
    required String Function(T) optionLabel,
    required ValueChanged<T?> onChanged,
    String? hint,
    String? error,
  }) => DropdownButtonFormField<T>(
    initialValue: value,
    isExpanded: true,
    hint: hint == null ? null : Text(hint, overflow: TextOverflow.ellipsis),
    decoration: InputDecoration(
      border: const OutlineInputBorder(),
      labelText: label,
      errorText: error,
      errorMaxLines: 2,
    ),
    items: [
      for (final option in options)
        DropdownMenuItem<T>(
          value: option,
          child: Text(optionLabel(option), overflow: TextOverflow.ellipsis),
        ),
    ],
    onChanged: _saving || options.isEmpty ? null : onChanged,
  );

  TextSpan _highlightedBody() {
    final body = widget.message.body;
    final colors = Theme.of(context).colorScheme;
    final children = <TextSpan>[];
    var offset = 0;
    for (final mark in _marks) {
      if (offset < mark.start) {
        children.add(TextSpan(text: body.substring(offset, mark.start)));
      }
      children.add(
        TextSpan(
          text: body.substring(mark.start, mark.end),
          style: _fieldStyle(mark.field, colors),
        ),
      );
      offset = mark.end;
    }
    children.add(TextSpan(text: body.substring(offset)));
    return TextSpan(children: children);
  }

  Widget _labelChip(TextMark mark, ColorScheme colors) {
    final field = mark.field;
    final style = _fieldStyle(field, colors);
    final value = widget.message.body.substring(mark.start, mark.end);
    final warning = switch (field) {
      RuleField.transactionDate
          when !isValidTransactionDate(
            value,
            sentAt: _sentAt,
            sentOffsetMinutes: widget.message.header.sentOffsetMinutes,
          ) =>
        'Invalid date format',
      RuleField.transactionTime when !isValidTransactionTime(value) =>
        'Invalid time format',
      _ => null,
    };
    final chip = InputChip(
      backgroundColor: style.backgroundColor,
      labelStyle: TextStyle(color: style.color),
      avatar: Icon(
        warning == null ? _fieldIcon(field) : Icons.warning_amber_rounded,
        color: style.color,
        size: 17,
      ),
      label: Text(field.label),
      deleteIconColor: style.color,
      deleteButtonTooltipMessage: 'Remove ${field.label} label',
      onDeleted: _saving
          ? null
          : () => setState(() {
              _marks.remove(mark);
              _error = null;
            }),
    );
    if (warning == null) return chip;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        chip,
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Text(
            warning,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: colors.error),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final editing = widget.previous != null;
    return Scaffold(
      appBar: AppBar(title: Text(editing ? 'Edit rule' : 'Create rule')),
      bottomNavigationBar: _ActionBar(
        message: _error,
        children: [
          Expanded(
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(
                _saving
                    ? 'Saving…'
                    : editing
                    ? 'Save changes'
                    : 'Save rule',
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            TextFormField(
              controller: _name,
              enabled: !_saving,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: 'Rule name',
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            if (widget.previous case final rule?) ...[
              const SizedBox(height: 12),
              TextFormField(
                initialValue: rule.id,
                readOnly: true,
                maxLines: null,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Rule ID',
                ),
              ),
            ],
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Semantics(
                      expanded: _categoryRulesExpanded,
                      child: OutlinedButton(
                        onPressed: _saving
                            ? null
                            : () => setState(
                                () => _categoryRulesExpanded =
                                    !_categoryRulesExpanded,
                              ),
                        child: const Text('Category rules'),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SegmentedButton<TransactionDirection>(
                  segments: [
                    for (final direction in TransactionDirection.values)
                      ButtonSegment(
                        value: direction,
                        label: Text(direction.label),
                      ),
                  ],
                  selected: {_direction},
                  onSelectionChanged: _saving
                      ? null
                      : (selection) => _updateCategoryRules(
                          () => _direction = selection.single,
                        ),
                ),
              ],
            ),
            if (_categoryRulesExpanded) ...[
              const SizedBox(height: 8),
              _categoryRulesPanel(theme.colorScheme),
            ],
            const SizedBox(height: 18),
            Text('Email sample', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                RotatedBox(
                  quarterTurns: 1,
                  child: Icon(
                    Icons.pan_tool_alt_outlined,
                    color: theme.colorScheme.onSurfaceVariant,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Select the amount and merchant in the email, then choose '
                    'Label selection. Payment instrument, transaction date, and '
                    'transaction time are optional. Ignore text you want to skip '
                    'when matching.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
              ],
            ),
            if (_marks.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final mark in _marks)
                    _labelChip(mark, theme.colorScheme),
                ],
              ),
            ],
            const SizedBox(height: 12),
            _EmailPaper(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Subject',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.message.header.subject,
                    style: theme.textTheme.bodyLarge,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _EmailPaper(
              child: SelectableText.rich(
                _highlightedBody(),
                style: _emailStyle,
                contextMenuBuilder: (context, editable) {
                  final selection = editable.textEditingValue.selection;
                  if (_saving || !selection.isValid || selection.isCollapsed) {
                    return AdaptiveTextSelectionToolbar.editableText(
                      editableTextState: editable,
                    );
                  }
                  return AdaptiveTextSelectionToolbar.buttonItems(
                    anchors: editable.contextMenuAnchors,
                    buttonItems: [
                      ContextMenuButtonItem(
                        label: 'Label selection',
                        onPressed: () {
                          editable.hideToolbar();
                          _labelSelection(selection);
                        },
                      ),
                      ...editable.contextMenuButtonItems.where(
                        (item) =>
                            item.kind == ContextMenuButtonKind.copy ||
                            item.kind == ContextMenuButtonKind.selectAll,
                      ),
                    ],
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

class _CategoryRuleDraft {
  _CategoryRuleDraft() : conditions = [];

  _CategoryRuleDraft.fromRule(CategoryRule rule)
    : category = rule.category,
      conditions = [
        for (final condition in rule.conditions)
          _CategoryConditionDraft(
            operator: condition.operator,
            field: condition.field,
            value: condition.value ?? '',
            connector: condition.connector,
          ),
      ];

  TransactionCategory? category;
  final List<_CategoryConditionDraft> conditions;

  CategoryRule toRule() => CategoryRule(
    category: category!,
    conditions: [
      for (final condition in conditions)
        CategoryCondition(
          operator: condition.operator!,
          field: condition.field,
          value: condition.operator == CategoryOperator.always
              ? null
              : condition.value.trim(),
          connector: condition.connector,
        ),
    ],
  );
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
}

class _CategoryDeleteTarget extends StatelessWidget {
  const _CategoryDeleteTarget({
    required super.key,
    required this.label,
    required this.onDelete,
    required this.builder,
  });

  final String label;
  final VoidCallback? onDelete;
  final Widget Function(VoidCallback? onLongPress) builder;

  static Widget longPressTarget({
    required VoidCallback? onLongPress,
    required Widget child,
  }) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onLongPress: onLongPress,
    child: child,
  );

  Future<bool> _showDelete(BuildContext context) async {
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

    void deleteConfirmed(String interaction) {
      delete();
      AppLog.debug('rule.category_delete_confirmed', {
        'label': label,
        'interaction': interaction,
      });
    }

    Future<void> openDelete() async {
      if (await _showDelete(context) && context.mounted) {
        deleteConfirmed('context_action');
      }
    }

    return Semantics(
      container: true,
      customSemanticsActions: {CustomSemanticsAction(label: label): openDelete},
      child: Dismissible(
        key: key!,
        direction: DismissDirection.endToStart,
        resizeDuration: null,
        confirmDismiss: (_) => _showDelete(context),
        onDismissed: (_) => deleteConfirmed('swipe'),
        child: builder(openDelete),
      ),
    );
  }
}

class _RulePreviewPage extends StatefulWidget {
  const _RulePreviewPage({
    required this.message,
    required this.rules,
    required this.skippedSenders,
    required this.onSave,
  });

  final MailMessage message;
  final List<MailRule> rules;
  final int skippedSenders;
  final Future<bool> Function(MailRule rule, RuleValues values) onSave;

  @override
  State<_RulePreviewPage> createState() => _RulePreviewPageState();
}

class _RulePreviewPageState extends State<_RulePreviewPage> {
  static int _nextRun = 0;
  late final _results = _evaluateRules();
  String? _savingRule;
  bool _alreadySaved = false;
  String? _notice;

  List<({MailRule rule, RuleValues? values, CategoryMatch? category})>
  _evaluateRules() {
    final run = ++_nextRun;
    final elapsed = Stopwatch()..start();
    AppLog.info('rules.test_started', {
      'run': run,
      'candidates': widget.rules.length,
      'skippedOtherSenders': widget.skippedSenders,
    });
    final results =
        <({MailRule rule, RuleValues? values, CategoryMatch? category})>[];
    for (final rule in widget.rules) {
      final context = {'run': run, 'ruleId': rule.id, 'ruleName': rule.name};
      try {
        final values = rule.match(
          widget.message,
          trace: AppLog.debugEnabled
              ? (event, fields) =>
                    AppLog.debug('rules.test_$event', {...context, ...fields})
              : null,
        );
        final category = values == null ? null : rule.resolveCategory(values);
        AppLog.debug('rules.test_rule_completed', {
          ...context,
          'matched': values != null,
          ...?category?.logFields,
        });
        results.add((rule: rule, values: values, category: category));
      } catch (error, stack) {
        AppLog.error('rules.test_rule_failed', error, stack, context);
        rethrow;
      }
    }
    AppLog.info('rules.test_completed', {
      'run': run,
      'checked': results.length,
      'matched': results.where((result) => result.values != null).length,
      'elapsedMs': elapsed.elapsedMilliseconds,
    });
    return results;
  }

  Future<void> _save(MailRule rule, RuleValues values) async {
    setState(() {
      _savingRule = rule.id;
      _notice = null;
    });
    try {
      final inserted = await widget.onSave(rule, values);
      if (!mounted) return;
      setState(() {
        _alreadySaved = true;
        _notice = inserted
            ? 'Transaction saved.'
            : 'This email already has a saved transaction.';
      });
    } catch (error, stack) {
      AppLog.error('transaction.manual_save_failed', error, stack, {
        'ruleId': rule.id,
        'ruleName': rule.name,
      });
      if (mounted) {
        setState(() => _notice = 'Couldn’t save the transaction. Try again.');
      }
    } finally {
      if (mounted) setState(() => _savingRule = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Test rules')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          children: [
            Text(
              widget.message.header.subject,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              widget.message.header.sender,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            if (_results.isEmpty)
              const _EmailPaper(child: Text('No saved rules for this sender.')),
            if (_notice case final notice?)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Semantics(liveRegion: true, child: Text(notice)),
              ),
            for (final result in _results)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _EmailPaper(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        result.rule.name,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      if (result case (
                        :final values?,
                        :final category?,
                        rule: _,
                      )) ...[
                        _ExtractedValue(
                          label: RuleField.amount.label,
                          value: values.amount,
                        ),
                        _ExtractedValue(
                          label: RuleField.merchant.label,
                          value: values.merchant,
                        ),
                        if (values.instrument case final instrument?)
                          _ExtractedValue(
                            label: RuleField.instrument.label,
                            value: instrument,
                          ),
                        if (values.transactionDate case final date?)
                          _ExtractedValue(
                            label: RuleField.transactionDate.label,
                            value: date,
                          ),
                        if (values.transactionTime case final time?)
                          _ExtractedValue(
                            label: RuleField.transactionTime.label,
                            value: time,
                          ),
                        _ExtractedValue(
                          label: 'Category',
                          value: category.category.label,
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonal(
                          onPressed: _alreadySaved || _savingRule != null
                              ? null
                              : () => _save(result.rule, values),
                          child: Text(
                            _savingRule == result.rule.id
                                ? 'Saving…'
                                : 'Save transaction',
                          ),
                        ),
                      ] else
                        const Text(
                          'No match. The email text differs from this rule.',
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ExtractedValue extends StatelessWidget {
  const _ExtractedValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          SelectableText(value),
        ],
      ),
    );
  }
}

const _emailStyle = TextStyle(
  fontFamily: 'monospace',
  fontSize: 13,
  height: 1.55,
);

TextStyle _fieldStyle(RuleField field, ColorScheme colors) => switch (field) {
  RuleField.amount => TextStyle(
    color: colors.onPrimaryContainer,
    backgroundColor: colors.primaryContainer,
  ),
  RuleField.merchant =>
    colors.brightness == Brightness.dark
        ? const TextStyle(
            color: Color(0xffffdfc8),
            backgroundColor: Color(0xff79300c),
          )
        : const TextStyle(
            color: Color(0xff442000),
            backgroundColor: Color(0xffffbd94),
          ),
  RuleField.instrument => TextStyle(
    color: colors.onTertiaryContainer,
    backgroundColor: colors.tertiaryContainer,
  ),
  RuleField.transactionDate =>
    colors.brightness == Brightness.dark
        ? const TextStyle(
            color: Color(0xffffe3a7),
            backgroundColor: Color(0xff553d03),
          )
        : const TextStyle(
            color: Color(0xff392800),
            backgroundColor: Color(0xffffe3a7),
          ),
  RuleField.transactionTime =>
    colors.brightness == Brightness.dark
        ? const TextStyle(
            color: Color(0xffefdbff),
            backgroundColor: Color(0xff4f2c74),
          )
        : const TextStyle(
            color: Color(0xff321456),
            backgroundColor: Color(0xffefdbff),
          ),
  RuleField.ignore => TextStyle(
    color: colors.onSurfaceVariant,
    decoration: TextDecoration.lineThrough,
  ),
};

IconData _fieldIcon(RuleField field) => switch (field) {
  RuleField.amount => Icons.payments_outlined,
  RuleField.merchant => Icons.swap_horiz_rounded,
  RuleField.instrument => Icons.credit_card_outlined,
  RuleField.transactionDate => Icons.calendar_today_outlined,
  RuleField.transactionTime => Icons.schedule_outlined,
  RuleField.ignore => Icons.strikethrough_s_rounded,
};

class _EmailPaper extends StatelessWidget {
  const _EmailPaper({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLowest,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
  }
}

class _ActionBar extends StatelessWidget {
  const _ActionBar({required this.children, this.message});

  final List<Widget> children;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(20, 10, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (message case final error?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: colors.error)),
                ),
              ),
            Row(children: children),
          ],
        ),
      ),
    );
  }
}
