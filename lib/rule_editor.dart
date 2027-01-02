import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'mail_content.dart';
import 'payment_mode.dart';
import 'payment_mode_field.dart';
import 'rules.dart';
import 'transaction_timestamp.dart';

bool _hasReadableSubject(MailHeader header) {
  final subject = header.subject.trim();
  return subject.isNotEmpty && subject != '(No subject)';
}

class MessagePage extends StatefulWidget {
  const MessagePage({
    required this.message,
    required this.rules,
    required this.categorySettings,
    required this.onSaveRule,
    required this.onSaveTransaction,
    this.onRuleCreated,
    super.key,
  });

  final MailMessage message;
  final List<MailRule> rules;
  final CategoryRuleSettings categorySettings;
  final Future<void> Function(MailRule rule) onSaveRule;
  final VoidCallback? onRuleCreated;
  final Future<bool> Function(
    MailRule rule,
    RuleValues values,
    CategoryMatch categoryMatch,
  )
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
    if (widget.onRuleCreated case final onCreated?) {
      onCreated();
      return;
    }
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
          categorySettings: widget.categorySettings,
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
        header.sender.isNotEmpty &&
        (_hasReadableSubject(header) || message.body.trim().isNotEmpty);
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

typedef _SampleSelection = ({RuleTextSource source, TextSelection range});

class _RuleEditorPageState extends State<RuleEditorPage> {
  late final _marks = [...widget.initialMarks];
  late final _configuredValues = <RuleField, String>{
    ...?widget.previous?.configuredValues,
  };
  late var _direction =
      widget.previous?.direction ?? TransactionDirection.debit;
  late var _paymentMode = widget.previous?.paymentMode ?? PaymentMode.others;
  late final _sentAt = widget.message.header.date ?? DateTime.now();
  late final _name = TextEditingController(
    text: widget.previous?.name ?? widget.message.header.subject,
  );
  final _nameFocus = FocusNode();
  final _sampleFocus = {
    for (final source in RuleTextSource.values)
      source: FocusNode(skipTraversal: true),
  };
  _SampleSelection? _selection;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final source in RuleTextSource.values) {
      _sampleFocus[source]!.addListener(() => _onSampleFocusChanged(source));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    for (final focus in _sampleFocus.values) {
      focus.dispose();
    }
    super.dispose();
  }

  void _onSampleFocusChanged(RuleTextSource source) {
    // SelectableText clears its range on blur without a selection callback.
    if (!_sampleFocus[source]!.hasFocus &&
        _selection?.source == source &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      setState(() => _selection = null);
    }
  }

  void _onSampleSelectionChanged(
    RuleTextSource source,
    TextSelection selection,
  ) {
    final active =
        selection.isValid &&
            !selection.isCollapsed &&
            selection.end <= source.textOf(widget.message).length
        ? (source: source, range: selection)
        : null;
    if (active == null && _selection?.source != source) return;
    if ((active == null) != (_selection == null)) {
      setState(() => _selection = active);
    } else {
      _selection = active;
    }
  }

  _SampleSelection? _takeSelection() {
    final selection = _selection;
    if (selection == null || _saving) return null;
    setState(() => _selection = null);
    _sampleFocus[selection.source]!.unfocus();
    return selection;
  }

  void _ignoreSelection() {
    final selection = _takeSelection();
    if (selection == null) return;
    AppLog.debug('rule.ignore_selection_requested', {
      'source': selection.source.name,
      'selectionLength': selection.range.end - selection.range.start,
      'labels': _marks.length,
    });
    _applyMark(selection, RuleField.ignore);
  }

  Future<void> _labelSelection() async {
    final selection = _takeSelection();
    if (selection == null) return;
    final field = await _openLabelDrawer({
      'source': selection.source.name,
      'selectionLength': selection.range.end - selection.range.start,
    });
    if (!mounted || field == null || _saving) return;
    _applyMark(selection, field);
  }

  Future<void> _addConfiguredValue() async {
    FocusScope.of(context).unfocus();
    final field = await _openLabelDrawer(
      {'mode': 'configured_value'},
      disabledReasons: {
        for (final field in RuleField.values)
          field: ?_configuredValueUnavailable(field),
      },
    );
    if (!mounted || field == null || _saving) return;

    setState(() {
      _configuredValues[field] = '';
      _error = null;
    });
    AppLog.info('rule.configured_value_added', {'field': field.name});
  }

  String? _configuredValueUnavailable(RuleField field) {
    if (_marks.any((mark) => mark.field == field)) {
      return 'Labeled in the email';
    }
    if (_configuredValues.containsKey(field)) return 'Value already added';
    if (!field.allowsConfiguredValue) return 'Value entry unavailable';
    return null;
  }

  List<String> get _configuredFieldNames => [
    for (final field in _configuredValues.keys) field.name,
  ];

  Future<RuleField?> _openLabelDrawer(
    Map<String, Object> metadata, {
    Map<RuleField, String> disabledReasons = const {},
  }) async {
    final details = {
      ...metadata,
      'labels': _marks.length,
      'configuredFields': _configuredFieldNames,
    };
    AppLog.debug('rule.label_selection_opened', details);
    try {
      return await showModalBottomSheet<RuleField>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        useSafeArea: true,
        builder: (context) => _labelDrawer(context, disabledReasons),
      );
    } catch (error, stack) {
      AppLog.error('rule.label_selection_failed', error, stack, details);
      if (mounted) setState(() => _error = 'Couldn’t open labels. Try again.');
      return null;
    }
  }

  static Widget _labelDrawer(
    BuildContext context,
    Map<RuleField, String> disabledReasons,
  ) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final field in RuleField.values)
            if (field != RuleField.ignore)
              _labelTile(context, field, disabledReasons[field]),
        ],
      ),
    ),
  );

  static Widget _labelTile(
    BuildContext context,
    RuleField field,
    String? disabledReason,
  ) {
    final subtitle =
        disabledReason ??
        switch (field) {
          RuleField.merchant => 'Optional. Who sent or received the payment',
          RuleField.instrument ||
          RuleField.description ||
          RuleField.transactionDate ||
          RuleField.transactionTime => 'Optional',
          RuleField.amount => 'Select only the number',
          RuleField.ignore => null,
        };
    final enabled = disabledReason == null;
    return ListTile(
      leading: Icon(_fieldIcon(field)),
      title: Text(field.label),
      subtitle: subtitle == null ? null : Text(subtitle),
      enabled: enabled,
      onTap: enabled ? () => Navigator.of(context).pop(field) : null,
    );
  }

  static Widget _sampleContextMenu(BuildContext _, EditableTextState editable) {
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: editable.contextMenuAnchors,
      buttonItems: [
        for (final item in editable.contextMenuButtonItems)
          if (item.kind == ContextMenuButtonKind.copy ||
              item.kind == ContextMenuButtonKind.selectAll)
            item,
      ],
    );
  }

  void _applyMark(_SampleSelection selection, RuleField field) {
    final (:source, :range) = selection;
    final selected = source
        .textOf(widget.message)
        .substring(range.start, range.end);
    if (selected.trim().isEmpty) {
      setState(() => _error = 'Select some text first.');
      return;
    }

    final value = field == RuleField.ignore ? selected : selected.trim();
    if (field == RuleField.amount && parseAmountMinor(value) == null) {
      setState(() => _error = amountSelectionError);
      return;
    }
    final start = range.start + selected.indexOf(value);
    final end = start + value.length;
    if (_marks.any(
      (mark) =>
          mark.source == source &&
          (field == RuleField.ignore || mark.field != field) &&
          start < mark.end &&
          end > mark.start,
    )) {
      setState(
        () => _error = 'Select text that does not overlap another label.',
      );
      return;
    }

    final replacesConfiguredValue = _configuredValues.containsKey(field);
    setState(() {
      if (field != RuleField.ignore) {
        _marks.removeWhere((mark) => mark.field == field);
        _configuredValues.remove(field);
      }
      _marks.add(TextMark(start, end, field, source: source));
      _marks.sort((a, b) {
        final bySource = a.source.index.compareTo(b.source.index);
        return bySource == 0 ? a.start.compareTo(b.start) : bySource;
      });
      _error = null;
    });
    AppLog.info('rule.label_applied', {
      'field': field.name,
      'source': source.name,
      'selectionLength': range.end - range.start,
      'labels': _marks.length,
      if (replacesConfiguredValue) 'replacedConfiguredValue': true,
    });
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    final name = _name.text.trim();
    final MailRule rule;
    try {
      rule = MailRule.fromSample(
        name: name,
        sample: widget.message,
        marks: _marks,
        direction: _direction,
        paymentMode: _paymentMode,
        previous: widget.previous,
        configuredValues: _configuredValues,
      );
    } on FormatException catch (error) {
      AppLog.debug('rule.validation_failed', {
        if (widget.previous case final previous?) ...{
          'ruleId': previous.id,
          'previousPaymentMode': previous.paymentMode.id,
        },
        if (name.isNotEmpty) 'ruleName': name,
        'paymentMode': _paymentMode.id,
        'labels': _marks.length,
        'markedSources': [
          for (final source in _marks.map((mark) => mark.source).toSet())
            source.name,
        ],
        'configuredFields': _configuredFieldNames,
      });
      setState(() => _error = error.message.toString());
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
        'paymentMode': rule.paymentMode.id,
        'merchantSource': rule.merchantSource,
        if (widget.previous case final previous?)
          'previousPaymentMode': previous.paymentMode.id,
        'labels': _marks.length,
        'markedSources': [for (final source in rule.markedSources) source.name],
        'configuredFields': [
          for (final field in rule.configuredValues.keys) field.name,
        ],
      });
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Couldn’t save the rule. Try again.';
        });
      }
    }
  }

  TextSpan _highlightedSample(RuleTextSource source) {
    final text = source.textOf(widget.message);
    final colors = Theme.of(context).colorScheme;
    final children = <TextSpan>[];
    var offset = 0;
    for (final mark in _marks) {
      if (mark.source != source) continue;
      if (offset < mark.start) {
        children.add(TextSpan(text: text.substring(offset, mark.start)));
      }
      final style = _fieldStyle(mark.field, colors);
      children.add(
        TextSpan(
          text: text.substring(mark.start, mark.end),
          // Flutter paints the active selection below the text background.
          style: style.copyWith(
            backgroundColor: style.backgroundColor?.withValues(alpha: 0.6),
          ),
        ),
      );
      offset = mark.end;
    }
    children.add(TextSpan(text: text.substring(offset)));
    return TextSpan(children: children);
  }

  Widget _samplePaper(RuleTextSource source, ThemeData theme) {
    final isSubject = source == RuleTextSource.subject;
    final canSelect = isSubject
        ? _hasReadableSubject(widget.message.header)
        : widget.message.body.trim().isNotEmpty;
    return _EmailPaper(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isSubject ? 'Subject' : 'Body',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          if (canSelect)
            SelectableText.rich(
              _highlightedSample(source),
              key: ValueKey('rule-sample-${source.name}'),
              focusNode: _sampleFocus[source],
              style: isSubject ? theme.textTheme.bodyLarge : _emailStyle,
              onSelectionChanged: (range, _) =>
                  _onSampleSelectionChanged(source, range),
              contextMenuBuilder: _sampleContextMenu,
            )
          else
            Text(isSubject ? '(No subject)' : 'No readable body text.'),
        ],
      ),
    );
  }

  Widget _labelChip(TextMark mark, ColorScheme colors) {
    final field = mark.field;
    final style = _fieldStyle(field, colors);
    final value = mark.source
        .textOf(widget.message)
        .substring(mark.start, mark.end);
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
          : () {
              if (_selection case final selection?) {
                _sampleFocus[selection.source]!.unfocus();
              }
              setState(() {
                _selection = null;
                _marks.remove(mark);
                _error = null;
              });
            },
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

  void _removeConfiguredValue(RuleField field) {
    setState(() {
      _configuredValues.remove(field);
      _error = null;
    });
    AppLog.info('rule.configured_value_removed', {'field': field.name});
  }

  Widget _configuredValueRow(RuleField field, ColorScheme colors) => Padding(
    key: ValueKey(field),
    padding: const EdgeInsets.only(top: 12),
    child: Dismissible(
      key: ValueKey('configured-value-row-${field.name}'),
      direction: _saving ? DismissDirection.none : DismissDirection.endToStart,
      onDismissed: (_) => _removeConfiguredValue(field),
      background: Container(
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsetsDirectional.only(end: 16),
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Icon(Icons.delete_outline, color: colors.onErrorContainer),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextFormField(
              key: ValueKey('configured-value-${field.name}'),
              initialValue: _configuredValues[field],
              enabled: !_saving,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: field.label,
                prefixIcon: Icon(_fieldIcon(field)),
              ),
              onChanged: (value) {
                _configuredValues[field] = value;
                if (_error != null) setState(() => _error = null);
              },
            ),
          ),
          IconButton(
            onPressed: _saving ? null : () => _removeConfiguredValue(field),
            icon: const Icon(Icons.close),
            tooltip: 'Remove ${field.label} value',
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final editing = widget.previous != null;
    final selecting = _selection != null && !_saving;
    final editor = Scaffold(
      appBar: AppBar(title: Text(editing ? 'Edit rule' : 'Create rule')),
      bottomNavigationBar: TextFieldTapRegion(
        enabled: selecting,
        child: _ActionBar(
          message: _error,
          children: [
            if (selecting) ...[
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _ignoreSelection,
                  icon: Icon(_fieldIcon(RuleField.ignore)),
                  label: Text(RuleField.ignore.label),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _labelSelection,
                  icon: const Icon(Icons.label_outline_rounded),
                  label: const Text('Label'),
                ),
              ),
            ] else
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
      ),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
          children: [
            TextFormField(
              controller: _name,
              focusNode: _nameFocus,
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
            LayoutBuilder(
              builder: (context, constraints) {
                final sideBySide =
                    constraints.maxWidth >= 320 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 18;
                final paymentMode = PaymentModeField(
                  mode: _paymentMode,
                  compact: sideBySide,
                  pill: true,
                  onChanged: _saving
                      ? null
                      : (mode) {
                          if (mode != null) setState(() => _paymentMode = mode);
                        },
                );
                final direction = SegmentedButton<TransactionDirection>(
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
                      : (selection) =>
                            setState(() => _direction = selection.single),
                );
                if (sideBySide) {
                  return Row(
                    children: [
                      Expanded(child: paymentMode),
                      const SizedBox(width: 12),
                      direction,
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [paymentMode, const SizedBox(height: 8), direction],
                );
              },
            ),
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
                    'Select the amount in the subject or body, then choose '
                    'Label. You can label the merchant, payment instrument, or '
                    'description, or enter a value below. These and the date '
                    'and time are optional. '
                    'Choose Ignore text for parts that can vary. '
                    'Unmarked sections must match exactly.',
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
            _samplePaper(RuleTextSource.subject, theme),
            const SizedBox(height: 8),
            _samplePaper(RuleTextSource.body, theme),
            for (final field in _configuredValues.keys)
              _configuredValueRow(field, theme.colorScheme),
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: _saving ? null : _addConfiguredValue,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Optional Label value'),
              ),
            ),
          ],
        ),
      ),
    );
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.dragDetails != null &&
            _nameFocus.hasFocus) {
          _nameFocus.unfocus();
        }
        return false;
      },
      child: editor,
    );
  }
}

class _RulePreviewPage extends StatefulWidget {
  const _RulePreviewPage({
    required this.message,
    required this.rules,
    required this.categorySettings,
    required this.skippedSenders,
    required this.onSave,
  });

  final MailMessage message;
  final List<MailRule> rules;
  final CategoryRuleSettings categorySettings;
  final int skippedSenders;
  final Future<bool> Function(
    MailRule rule,
    RuleValues values,
    CategoryMatch categoryMatch,
  )
  onSave;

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
      final context = {
        'run': run,
        'ruleId': rule.id,
        'ruleName': rule.name,
        'merchantSource': rule.merchantSource,
      };
      try {
        final values = rule.match(
          widget.message,
          trace: AppLog.debugEnabled
              ? (event, fields) =>
                    AppLog.debug('rules.test_$event', {...context, ...fields})
              : null,
        );
        final category = values == null
            ? null
            : widget.categorySettings.resolve(values, rule.direction);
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

  Future<void> _save(
    MailRule rule,
    RuleValues values,
    CategoryMatch categoryMatch,
  ) async {
    setState(() {
      _savingRule = rule.id;
      _notice = null;
    });
    try {
      final inserted = await widget.onSave(rule, values, categoryMatch);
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
        'merchantSource': rule.merchantSource,
        'dateCaptured': values.transactionDate != null,
        'timeCaptured': values.transactionTime != null,
        'hasDescription': values.description != null,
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
                          value: values.merchantDisplayName,
                        ),
                        if (values.instrument case final instrument?)
                          _ExtractedValue(
                            label: RuleField.instrument.label,
                            value: instrument,
                          ),
                        if (values.description case final description?)
                          _ExtractedValue(
                            label: RuleField.description.label,
                            value: description,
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
                          icon: CategoryIcon(category.category),
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonal(
                          onPressed: _alreadySaved || _savingRule != null
                              ? null
                              : () => _save(result.rule, values, category),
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
  const _ExtractedValue({required this.label, required this.value, this.icon});

  final String label;
  final String value;
  final Widget? icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          if (icon case final icon?)
            Row(
              children: [
                icon,
                const SizedBox(width: 12),
                Expanded(child: SelectableText(value)),
              ],
            )
          else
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
  RuleField.instrument =>
    colors.brightness == Brightness.dark
        ? const TextStyle(
            color: Color(0xffb8f0e8),
            backgroundColor: Color(0xff00504a),
          )
        : const TextStyle(
            color: Color(0xff00201d),
            backgroundColor: Color(0xffb8ede6),
          ),
  RuleField.description =>
    colors.brightness == Brightness.dark
        ? const TextStyle(
            color: Color(0xffffd9e5),
            backgroundColor: Color(0xff7b2950),
          )
        : const TextStyle(
            color: Color(0xff3e0021),
            backgroundColor: Color(0xffffd0e1),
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
  RuleField.description => Icons.notes_rounded,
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
