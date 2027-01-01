import 'dart:async';
import 'dart:convert';

import 'package:cointrail/category_rule_pages.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rule_editor.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _sample = MailMessage(
  header: MailHeader(
    id: '1',
    sender: 'bank@example.com',
    subject: 'Card alert',
  ),
  body: 'Amount: 50\nPaid to: Acme\nRef: abc',
  hash: 'first',
);

const _secondMessage = MailMessage(
  header: MailHeader(
    id: '2',
    sender: 'bank@example.com',
    subject: 'Card alert',
  ),
  body: 'Amount: 120\nPaid to: Cafe\nRef: xyz',
  hash: 'second',
);

const _categoryRuleMarks = [
  TextMark(8, 10, RuleField.amount),
  TextMark(20, 24, RuleField.merchant),
  TextMark(30, 33, RuleField.ignore),
];

Finder _sampleText(RuleTextSource source) =>
    find.byKey(ValueKey('rule-sample-${source.name}'));

Future<EditableTextState> _selectWord(
  WidgetTester tester,
  String word, {
  RuleTextSource source = RuleTextSource.body,
}) async {
  final sample = _sampleText(source);
  if (sample.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      sample,
      100,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(sample);
  await tester.pumpAndSettle();
  final selectable = find.descendant(
    of: sample,
    matching: find.byType(EditableText),
  );
  final editable = tester.state<EditableTextState>(selectable);
  final offset = editable.textEditingValue.text.indexOf(word);
  final render = editable.renderEditable;
  final local = render.getLocalRectForCaret(TextPosition(offset: offset + 1));
  await tester.longPressAt(render.localToGlobal(local.center));
  await tester.pumpAndSettle();
  return editable;
}

Future<void> _adjustSelection(
  WidgetTester tester,
  EditableTextState editable,
  TextSelection selection,
) async {
  editable.userUpdateTextEditingValue(
    editable.textEditingValue.copyWith(selection: selection),
    SelectionChangedCause.drag,
  );
  await tester.pumpAndSettle();
}

Future<void> _labelWord(
  WidgetTester tester,
  String word,
  RuleField field, {
  bool exactRange = false,
  RuleTextSource source = RuleTextSource.body,
}) async {
  final editable = await _selectWord(tester, word, source: source);
  if (exactRange) {
    final offset = editable.textEditingValue.text.indexOf(word);
    await _adjustSelection(
      tester,
      editable,
      TextSelection(baseOffset: offset, extentOffset: offset + word.length),
    );
  }
  await _markSelection(tester, field);
}

Future<void> _markSelection(WidgetTester tester, RuleField field) async {
  if (field == RuleField.ignore) {
    await tester.tap(find.text('Ignore text'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    return;
  }

  await tester.tap(find.text('Label'));
  await tester.pumpAndSettle();
  final label = find.descendant(
    of: find.byType(BottomSheet),
    matching: find.text(field.label),
  );
  await tester.ensureVisible(label);
  await tester.tap(label);
  await tester.pumpAndSettle();
}

Future<void> _openRuleEditor(
  WidgetTester tester, {
  required MailMessage message,
  required Future<void> Function(MailRule) onSave,
  MailRule? previous,
  List<TextMark> initialMarks = _categoryRuleMarks,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<MailRule>(
              MaterialPageRoute(
                builder: (_) => RuleEditorPage(
                  message: message,
                  initialMarks: previous?.sample.marks ?? initialMarks,
                  previous: previous,
                  onSave: onSave,
                ),
              ),
            ),
            child: const Text('Open rule editor'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open rule editor'));
  await tester.pumpAndSettle();
}

Future<void> _openConfiguredValueDrawer(WidgetTester tester) async {
  final add = find.text('Optional Label value');
  await _revealRuleEditorItem(tester, add);
  await tester.tap(add);
  await tester.pumpAndSettle();
}

Future<void> _revealRuleEditorItem(
  WidgetTester tester,
  Finder item, {
  double scrollDelta = 100,
}) async {
  if (item.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      item,
      scrollDelta,
      scrollable: find.byType(Scrollable).first,
    );
  } else {
    await tester.ensureVisible(item);
  }
  await tester.pumpAndSettle();
}

Finder _configuredValueOption(RuleField field) => find.descendant(
  of: find.byType(BottomSheet),
  matching: find.widgetWithText(ListTile, field.label),
);

const _ruleNames = ['Rule A', 'Rule B', 'Rule C', 'Rule D', 'Rule E'];

Future<void> _openCategoryRules(
  WidgetTester tester, {
  required Future<void> Function(CategoryRuleSettings) onSave,
  List<String> names = _ruleNames,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 1200);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      home: CategoryRulesPage(
        settings: CategoryRuleSettings(
          rules: [
            for (final name in names)
              CategoryRule(
                id: name,
                name: name,
                category: TransactionCategory.groceries,
                conditions: const [
                  CategoryCondition(operator: CategoryOperator.always),
                ],
              ),
          ],
        ),
        onSave: onSave,
      ),
    ),
  );
}

List<String> _ruleOrder(WidgetTester tester) {
  double top(String name) => tester.getTopLeft(find.text(name)).dy;
  return [..._ruleNames]..sort((a, b) => top(a).compareTo(top(b)));
}

Finder _ruleCard(String name) => find.widgetWithText(Card, name);

Finder _ruleHandle(String name) => find.descendant(
  of: _ruleCard(name),
  matching: find.byIcon(Icons.drag_handle),
);

Future<void> _dragRule(
  WidgetTester tester,
  String name, {
  required String to,
}) async {
  const steps = 8;
  final distance =
      tester.getCenter(_ruleCard(to)) - tester.getCenter(_ruleCard(name));
  final drag = await tester.startGesture(tester.getCenter(_ruleHandle(name)));
  for (var step = 0; step < steps; step++) {
    await drag.moveBy(distance / steps.toDouble());
    await tester.pump(const Duration(milliseconds: 50));
  }
  await drag.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Saves and restores a payment mode with labeled icons', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(600, 850);
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    MailRule? saved;
    Future<void> save(MailRule rule) async => saved = rule;
    final mode = find.byType(DropdownButtonFormField<PaymentMode>);
    final direction = find.byType(SegmentedButton<TransactionDirection>);

    void expectPill() {
      final decoration = tester
          .widget<DropdownButtonFormField<PaymentMode>>(mode)
          .decoration;
      expect(
        decoration.border,
        isA<OutlineInputBorder>().having(
          (border) => border.borderRadius.topLeft.x,
          'corner radius',
          greaterThanOrEqualTo(tester.getSize(mode).height / 2),
        ),
      );
    }

    await _openRuleEditor(tester, message: _sample, onSave: save);
    expectPill();
    expect(
      find.descendant(of: mode, matching: find.text('Others')),
      findsOneWidget,
    );
    expect(
      tester.getTopRight(mode).dx,
      lessThan(tester.getTopLeft(direction).dx),
    );
    await tester.tap(mode);
    await tester.pumpAndSettle();

    const labels = [
      'UPI',
      'UPI RuPay',
      'Credit card',
      'Debit card',
      'NetBanking',
      'Cash',
      'Wallet',
      'Others',
    ];
    final items = find.byType(DropdownMenuItem<PaymentMode>);
    expect(items, findsNWidgets(labels.length));
    final icons = <IconData?>{};
    for (final (index, label) in labels.indexed) {
      final item = items.at(index);
      expect(
        find.descendant(of: item, matching: find.text(label)),
        findsOneWidget,
      );
      final icon = find.descendant(of: item, matching: find.byType(Icon));
      icons.add(tester.widget<Icon>(icon).icon);
    }
    expect(icons, hasLength(labels.length));

    await tester.tap(find.text('UPI RuPay').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    expect(saved?.paymentMode, PaymentMode.upiRupay);

    tester.view.physicalSize = const Size(320, 800);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    await _openRuleEditor(
      tester,
      message: _sample,
      previous: MailRule.fromJson(saved!.toJson()),
      onSave: save,
    );
    expectPill();
    expect(
      find.descendant(of: mode, matching: find.text('UPI RuPay')),
      findsOneWidget,
    );
    expect(
      tester.getBottomLeft(mode).dy,
      lessThan(tester.getTopLeft(direction).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('configures an eligible label and edits its saved value', (
    tester,
  ) async {
    MailRule? saved;
    Future<void> save(MailRule rule) async => saved = rule;
    final field = find.byKey(const ValueKey('configured-value-instrument'));

    await _openRuleEditor(tester, message: _sample, onSave: save);
    await _openConfiguredValueDrawer(tester);
    for (final label in RuleField.values.where(
      (label) => label != RuleField.ignore,
    )) {
      final tile = tester.widget<ListTile>(_configuredValueOption(label));
      expect(
        tile.enabled,
        label == RuleField.instrument || label == RuleField.description,
        reason: label.label,
      );
    }
    expect(
      find.descendant(
        of: _configuredValueOption(RuleField.merchant),
        matching: find.text('Labeled in the email'),
      ),
      findsOneWidget,
    );
    await tester.tap(_configuredValueOption(RuleField.transactionDate));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(field, findsNothing);

    final instrument = _configuredValueOption(RuleField.instrument);
    await tester.tap(instrument);
    await tester.pumpAndSettle();
    await _revealRuleEditorItem(tester, field);
    await tester.enterText(field, '  Personal Visa  ');
    await _openConfiguredValueDrawer(tester);
    expect(tester.widget<ListTile>(instrument).enabled, isFalse);
    await tester.tapAt(const Offset(20, 50));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);

    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    final created = saved!;
    expect(created.configuredValues, {RuleField.instrument: 'Personal Visa'});

    final restored = MailRule.fromJson(created.toJson());
    await _openRuleEditor(
      tester,
      message: _sample,
      previous: restored,
      onSave: save,
    );
    await _revealRuleEditorItem(tester, field);
    expect(
      find.descendant(of: field, matching: find.text('Personal Visa')),
      findsOneWidget,
    );
    await tester.enterText(field, 'Travel card');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(saved!.id, created.id);
    expect(saved!.configuredValues, {RuleField.instrument: 'Travel card'});
  });

  testWidgets('removes configured values and switches to an email label', (
    tester,
  ) async {
    final message = MailMessage(
      header: _sample.header,
      body: '${_sample.body}\nCard: Visa',
      hash: 'email-card',
    );
    final previous = MailRule.fromSample(
      name: 'Card alert',
      sample: message,
      marks: _categoryRuleMarks,
      configuredValues: const {RuleField.instrument: 'Default card'},
    );
    MailRule? saved;
    await _openRuleEditor(
      tester,
      message: message,
      previous: previous,
      onSave: (rule) async => saved = rule,
    );
    final row = find.byKey(const ValueKey('configured-value-row-instrument'));
    final field = find.byKey(const ValueKey('configured-value-instrument'));
    final instrument = _configuredValueOption(RuleField.instrument);

    Future<void> addInstrument() async {
      await _openConfiguredValueDrawer(tester);
      expect(tester.widget<ListTile>(instrument).enabled, isTrue);
      await tester.tap(instrument);
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
    }

    final removeValue = find.byTooltip('Remove Payment instrument value');
    await _revealRuleEditorItem(tester, removeValue);
    await tester.tap(removeValue);
    await tester.pumpAndSettle();
    expect(row, findsNothing);

    await addInstrument();
    await _revealRuleEditorItem(tester, row);
    await tester.dragFrom(tester.getCenter(removeValue), const Offset(-440, 0));
    await tester.pumpAndSettle();
    expect(row, findsNothing);

    await addInstrument();
    await _revealRuleEditorItem(tester, field);
    await tester.enterText(field, 'Replacement card');
    await _labelWord(tester, 'Visa', RuleField.instrument);
    expect(row, findsNothing);
    final removeLabel = find.byTooltip('Remove Payment instrument label');
    expect(removeLabel, findsOneWidget);
    await _openConfiguredValueDrawer(tester);
    expect(tester.widget<ListTile>(instrument).enabled, isFalse);
    await tester.tapAt(const Offset(20, 50));
    await tester.pumpAndSettle();

    await _revealRuleEditorItem(tester, removeLabel, scrollDelta: -100);
    await tester.tap(removeLabel);
    await tester.pumpAndSettle();
    await _openConfiguredValueDrawer(tester);
    expect(tester.widget<ListTile>(instrument).enabled, isTrue);
    await tester.tapAt(const Offset(20, 50));
    await tester.pumpAndSettle();

    await _labelWord(tester, 'Visa', RuleField.instrument);
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(saved!.configuredValues, isEmpty);
    expect(saved!.match(message)?.instrument, 'Visa');
  });

  testWidgets('configures a merchant and replaces it with a capture', (
    tester,
  ) async {
    MailRule? saved;
    Future<void> save(MailRule rule) async => saved = rule;
    final merchant = _configuredValueOption(RuleField.merchant);
    final field = find.byKey(const ValueKey('configured-value-merchant'));

    await _openRuleEditor(
      tester,
      message: _sample,
      initialMarks: _categoryRuleMarks
          .where((mark) => mark.field != RuleField.merchant)
          .toList(),
      onSave: save,
    );
    await _openConfiguredValueDrawer(tester);
    for (final field in RuleField.values.where(
      (field) => field != RuleField.ignore,
    )) {
      final tile = tester.widget<ListTile>(_configuredValueOption(field));
      expect(
        tile.enabled,
        field == RuleField.merchant ||
            field == RuleField.instrument ||
            field == RuleField.description,
        reason: field.label,
      );
    }
    await tester.tap(merchant);
    await tester.pumpAndSettle();
    await _revealRuleEditorItem(tester, field);
    await tester.enterText(field, '  Market  ');
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();

    final configured = MailRule.fromJson(saved!.toJson());
    expect(configured.configuredValues, {RuleField.merchant: 'Market'});
    expect(configured.match(_sample)?.merchant, 'Market');

    await _openRuleEditor(
      tester,
      message: _sample,
      previous: configured,
      onSave: save,
    );
    await _revealRuleEditorItem(tester, field);
    expect(
      find.descendant(of: field, matching: find.text('Market')),
      findsOneWidget,
    );
    await _labelWord(tester, 'Acme', RuleField.merchant);
    expect(field, findsNothing);
    await _openConfiguredValueDrawer(tester);
    expect(tester.widget<ListTile>(merchant).enabled, isFalse);
    await tester.tapAt(const Offset(20, 50));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(saved!.id, configured.id);
    expect(saved!.configuredValues, isEmpty);
    expect(saved!.match(_secondMessage)?.merchant, 'Cafe');
  });

  testWidgets('saves a blank merchant value and previews the fallback', (
    tester,
  ) async {
    const message = MailMessage(
      header: MailHeader(
        id: '1',
        sender: 'bank@example.com',
        subject: 'Card alert',
      ),
      body: 'Amount: 50',
      hash: 'amount-only',
    );
    MailRule? saved;
    RuleValues? transaction;
    await tester.pumpWidget(
      MaterialApp(
        home: MessagePage(
          message: message,
          rules: const [],
          categorySettings: CategoryRuleSettings(),
          onSaveRule: (rule) async => saved = rule,
          onSaveTransaction: (_, values, _) async {
            transaction = values;
            return true;
          },
        ),
      ),
    );
    await tester.tap(find.text('Create rule'));
    await tester.pumpAndSettle();
    await _labelWord(tester, '50', RuleField.amount);
    await _openConfiguredValueDrawer(tester);
    await tester.tap(_configuredValueOption(RuleField.merchant));
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('configured-value-merchant'));
    await _revealRuleEditorItem(tester, field);
    await tester.enterText(field, '   ');
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();

    expect(saved!.configuredValues, isEmpty);
    await tester.tap(find.text('Test rules'));
    await tester.pumpAndSettle();
    expect(find.text('Not Available'), findsOneWidget);
    await tester.tap(find.text('Save transaction'));
    await tester.pumpAndSettle();
    expect(transaction?.merchant, RuleValues.unavailableMerchant);
    expect(transaction?.merchantDisplayName, 'Not Available');
  });

  testWidgets('labels a description and restores it when editing', (
    tester,
  ) async {
    MailMessage withNote(String note) => MailMessage(
      header: _sample.header,
      body: '${_sample.body}\nNote: $note',
      hash: note,
    );
    final message = withNote('Team lunch');
    MailRule? saved;
    Future<void> save(MailRule rule) async => saved = rule;

    await _openRuleEditor(tester, message: message, onSave: save);
    await _labelWord(
      tester,
      'Team lunch',
      RuleField.description,
      exactRange: true,
    );
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    final created = saved!;
    expect(created.match(message)?.description, 'Team lunch');

    await _openRuleEditor(
      tester,
      message: message,
      previous: MailRule.fromJson(created.toJson()),
      onSave: save,
    );
    expect(find.byTooltip('Remove Description label'), findsOneWidget);
    final body = _sampleText(RuleTextSource.body);
    await _revealRuleEditorItem(tester, body);
    final highlighted = tester
        .widget<SelectableText>(body)
        .textSpan!
        .children!
        .whereType<TextSpan>()
        .singleWhere((span) => span.text == 'Team lunch');
    expect(highlighted.style?.backgroundColor, isNotNull);
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(saved!.id, created.id);
    expect(
      saved!.match(withNote('Office snacks'))?.description,
      'Office snacks',
    );
  });

  testWidgets('keeps a typed description when editing', (tester) async {
    MailRule? saved;
    Future<void> save(MailRule rule) async => saved = rule;
    final field = find.byKey(const ValueKey('configured-value-description'));

    await _openRuleEditor(tester, message: _sample, onSave: save);
    await _openConfiguredValueDrawer(tester);
    await tester.tap(_configuredValueOption(RuleField.description));
    await tester.pumpAndSettle();
    await _revealRuleEditorItem(tester, field);
    await tester.enterText(field, '  Team lunch  ');
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    final created = saved!;
    expect(created.configuredValues, {RuleField.description: 'Team lunch'});

    await _openRuleEditor(
      tester,
      message: _sample,
      previous: MailRule.fromJson(created.toJson()),
      onSave: save,
    );
    await _revealRuleEditorItem(tester, field);
    expect(
      find.descendant(of: field, matching: find.text('Team lunch')),
      findsOneWidget,
    );
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(saved!.id, created.id);
    expect(saved!.configuredValues, created.configuredValues);
    expect(saved!.match(_secondMessage)?.description, 'Team lunch');
  });

  testWidgets('previews a description only when present without logging it', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);

    const description = 'Team lunch';
    final noted = MailMessage(
      header: _sample.header,
      body: '${_sample.body}\nNote: $description',
      hash: 'noted',
    );
    final start = noted.body.indexOf(description);
    final labeled = MailRule.fromSample(
      name: 'Labeled description',
      sample: noted,
      marks: [
        ..._categoryRuleMarks,
        TextMark(start, start + description.length, RuleField.description),
      ],
    );
    final typed = MailRule.fromSample(
      name: 'Typed description',
      sample: _sample,
      marks: _categoryRuleMarks,
      configuredValues: const {RuleField.description: description},
    );
    final absent = MailRule.fromSample(
      name: 'No description',
      sample: _sample,
      marks: _categoryRuleMarks,
    );

    for (final (message, rule, hasDescription) in [
      (noted, labeled, true),
      (_sample, typed, true),
      (_sample, absent, false),
    ]) {
      logs.clear();
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(rule.id),
          home: MessagePage(
            message: message,
            rules: [rule],
            categorySettings: CategoryRuleSettings(),
            onSaveRule: (_) async {},
            onSaveTransaction: (_, _, _) async => throw StateError('Failure'),
          ),
        ),
      );
      await tester.tap(find.text('Test rules'));
      await tester.pumpAndSettle();
      final matcher = hasDescription ? findsOneWidget : findsNothing;
      expect(find.text('Description'), matcher, reason: rule.name);
      expect(find.text(description), matcher, reason: rule.name);

      await tester.tap(find.text('Save transaction'));
      await tester.pumpAndSettle();
      expect(
        logs.singleWhere(
          (line) => line.contains('transaction.manual_save_failed '),
        ),
        contains('"hasDescription":$hasDescription'),
      );
      expect(logs.join('\n'), isNot(contains(description)));
    }
  });

  testWidgets('Identifies rules in traces without logging captured values', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);

    MailRule makeRule(String name, String sender, String body, {String? date}) {
      TextMark mark(String value, RuleField field) {
        final start = body.indexOf(value);
        return TextMark(start, start + value.length, field);
      }

      return MailRule.fromSample(
        name: name,
        sample: MailMessage(
          header: MailHeader(
            id: '4',
            sender: sender,
            subject: _sample.header.subject,
          ),
          body: body,
          hash: name,
        ),
        marks: [
          mark('50', RuleField.amount),
          mark('Acme', RuleField.merchant),
          mark('abc', RuleField.ignore),
          if (date != null) mark(date, RuleField.transactionDate),
        ],
      );
    }

    final rules = [
      makeRule(
        'Private fallback rule',
        'bank@example.com',
        '${_sample.body}\nDate: 2026-12-11',
        date: '2026-12-11',
      ),
      makeRule(
        'Private mismatching rule',
        'bank@example.com',
        _sample.body.replaceFirst('Paid to:', 'Merchant account:'),
      ),
      makeRule('Private skipped rule', 'other@example.com', _sample.body),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: MessagePage(
          message: _secondMessage,
          rules: rules,
          categorySettings: CategoryRuleSettings(),
          onSaveRule: (_) async {},
          onSaveTransaction: (_, _, _) async =>
              throw StateError('Private transaction failure'),
        ),
      ),
    );
    await tester.tap(find.text('Test rules'));
    await tester.pumpAndSettle();

    String entry(String event, {MailRule? rule}) => logs.singleWhere(
      (line) =>
          line.contains('rules.test_$event ') &&
          (rule == null || line.contains('"ruleId":"${rule.id}"')),
    );
    expect(entry('started'), contains('"skippedOtherSenders":1'));
    expect(entry('block_failed', rule: rules[0]), contains('"block":2'));
    expect(
      entry('timestamp_fallback_started', rule: rules[0]),
      contains('transactionDate'),
    );
    final mismatch = entry('block_failed', rule: rules[1]);
    expect(mismatch, contains(r'"expected":"\nMerchant account: "'));
    expect(mismatch, contains('"afterField":"amount"'));
    expect(mismatch, contains('"beforeField":"merchant"'));
    expect(mismatch, contains('"ruleName":"${rules[1].name}"'));
    final match = entry('rule_completed', rule: rules[0]);
    expect(match, contains('"ruleName":"${rules[0].name}"'));
    expect(match, contains('"matched":true'));
    expect(match, contains('"categoryId":"others"'));
    expect(match, contains('"categoryFallback":true'));
    expect(
      entry('rule_completed', rule: rules[1]),
      contains('"matched":false'),
    );
    expect(entry('completed'), contains('"matched":1'));
    expect(find.text('Save transaction'), findsOneWidget);

    await tester.tap(find.text('Save transaction'));
    await tester.pumpAndSettle();
    final saveFailure = logs.singleWhere(
      (line) => line.contains('transaction.manual_save_failed '),
    );
    expect(saveFailure, contains('"ruleId":"${rules[0].id}"'));
    expect(saveFailure, contains('"ruleName":"${rules[0].name}"'));
    expect(saveFailure, contains('"merchantSource":"captured"'));
    expect(
      logs.join('\n'),
      isNot(
        matches(
          RegExp(
            r'Card alert|Private skipped rule|Private transaction failure|'
            r'bank@example\.com|Cafe|Amount: 120|120\.00|"rule":',
          ),
        ),
      ),
    );
  });

  testWidgets(
    'uses distinct field colors and readable orange Merchant labels',
    (tester) async {
      const message = MailMessage(
        header: MailHeader(
          id: '3',
          sender: 'bank@example.com',
          subject: 'Timed alert',
        ),
        body:
            'Amount: 50\nPaid to: Acme\nCard: Visa\nDate: 2026-12-11\n'
            'Time: 17:40\nNote: Lunch',
        hash: 'timed-with-card',
      );
      const selections = {
        RuleField.amount: '50',
        RuleField.merchant: 'Acme',
        RuleField.instrument: 'Visa',
        RuleField.transactionDate: '2026-12-11',
        RuleField.transactionTime: '17:40',
        RuleField.description: 'Lunch',
      };
      final marks = [
        for (final entry in selections.entries)
          TextMark(
            message.body.indexOf(entry.value),
            message.body.indexOf(entry.value) + entry.value.length,
            entry.key,
          ),
      ];
      final merchantColors = <Brightness, HSLColor>{};
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: const Color(0xff1565c0),
                brightness: brightness,
                dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
              ),
            ),
            home: RuleEditorPage(
              message: message,
              initialMarks: marks,
              onSave: (_) async {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final body = _sampleText(RuleTextSource.body);
        await tester.scrollUntilVisible(
          body,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        final text = tester.widget<SelectableText>(body);
        final highlights = text.textSpan!.children!.whereType<TextSpan>();
        final surface = Theme.of(tester.element(body))
            .colorScheme
            .surfaceContainerLowest;
        final chipColors = <Color>{};
        for (final entry in selections.entries) {
          final chip = tester.widget<InputChip>(
            find.widgetWithText(InputChip, entry.key.label),
          );
          final highlight = highlights.singleWhere(
            (span) => span.text == entry.value,
          );
          final background = chip.backgroundColor!;
          final foreground = chip.labelStyle!.color!;
          final tint = highlight.style!.backgroundColor!;
          chipColors.add(background);

          expect(tint, background.withValues(alpha: 0.6));
          expect(highlight.style?.color, foreground);
          final labelBackground = Color.alphaBlend(tint, surface);
          final ratio =
              (foreground.computeLuminance() + 0.05) /
              (labelBackground.computeLuminance() + 0.05);
          expect(ratio < 1 ? 1 / ratio : ratio, greaterThanOrEqualTo(4.5));
          if (entry.key == RuleField.merchant) {
            final orange = HSLColor.fromColor(background);
            merchantColors[brightness] = orange;
            expect(orange.hue, inInclusiveRange(12.0, 35.0));
            expect(orange.saturation, greaterThan(0.55));
          }
        }
        expect(
          chipColors,
          hasLength(selections.length),
          reason: brightness.name,
        );
      }
      expect(
        merchantColors[Brightness.light]!.lightness,
        greaterThan(merchantColors[Brightness.dark]!.lightness),
      );
    },
  );

  testWidgets(
    'keeps a reselected email label visibly selected while scrolling',
    (tester) async {
      final message = MailMessage(
        header: _sample.header,
        body: '${_sample.body}\n${List.filled(35, 'More details').join('\n')}',
        hash: _sample.hash,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RuleEditorPage(message: message, onSave: (_) async {}),
        ),
      );
      await tester.pumpAndSettle();
      await _labelWord(tester, 'Acme', RuleField.merchant);

      final body = _sampleText(RuleTextSource.body);
      final editable = tester.state<EditableTextState>(
        find.descendant(of: body, matching: find.byType(EditableText)),
      );

      Offset wordPoint(String word) {
        final render = editable.renderEditable;
        final offset = message.body.indexOf(word) + 1;
        final caret = render.getLocalRectForCaret(TextPosition(offset: offset));
        return render.localToGlobal(caret.center);
      }

      await tester.ensureVisible(body);
      await tester.pumpAndSettle();
      await tester.tapAt(wordPoint('Ref'));
      await tester.pumpAndSettle();
      await tester.longPressAt(wordPoint('Acme'));
      await tester.pumpAndSettle();
      final selected = editable.textEditingValue.selection;
      expect(selected.textInside(message.body), 'Acme');
      expect(find.text('Label'), findsOneWidget);
      expect(find.text('Ignore text'), findsOneWidget);
      expect(find.text('Save rule'), findsNothing);
      final toolbar = tester.widget<AdaptiveTextSelectionToolbar>(
        find.byType(AdaptiveTextSelectionToolbar),
      );
      expect(toolbar.buttonItems!.map((item) => item.kind), [
        ContextMenuButtonKind.copy,
        if (Theme.of(editable.context).platform == TargetPlatform.android)
          ContextMenuButtonKind.selectAll,
      ]);

      final mark = tester
          .widget<SelectableText>(body)
          .textSpan!
          .children!
          .whereType<TextSpan>()
          .singleWhere((span) => span.text == 'Acme');
      final tint = mark.style!.backgroundColor!;
      final surface = Theme.of(tester.element(body))
          .colorScheme
          .surfaceContainerLowest;
      final nativeSelection = editable.renderEditable.selectionColor!;
      expect(
        Color.alphaBlend(tint, Color.alphaBlend(nativeSelection, surface)),
        isNot(Color.alphaBlend(tint, surface)),
      );

      final list = find.byType(ListView);
      final scroll = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      final originalOffset = scroll.pixels;
      await tester.dragFrom(
        tester.getBottomRight(list) - const Offset(45, 65),
        const Offset(0, -110),
      );
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(originalOffset));
      expect(editable.textEditingValue.selection, selected);

      scroll.jumpTo(originalOffset);
      await tester.pumpAndSettle();
      await tester.tapAt(wordPoint('Ref'));
      await tester.pumpAndSettle();
      expect(editable.textEditingValue.selection.isCollapsed, isTrue);
      expect(find.text('Label'), findsNothing);
      expect(find.text('Save rule'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'labels message text and tests the resulting rule on another email',
    (tester) async {
      final message = MailMessage(
        header: _sample.header,
        body: 'Merchant profile: Acme\n${_sample.body}',
        hash: _sample.hash,
      );
      final secondMessage = MailMessage(
        header: _secondMessage.header,
        body: 'Merchant profile: Acme\n${_secondMessage.body}',
        hash: _secondMessage.hash,
      );
      String? copiedText;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<Object?, Object?>)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      MailRule? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: MessagePage(
            message: message,
            rules: const [],
            categorySettings: CategoryRuleSettings(),
            onSaveRule: (rule) async => saved = rule,
            onSaveTransaction: (rule, values, category) async => false,
          ),
        ),
      );

      await tester.tap(find.text('Create rule'));
      await tester.pumpAndSettle();
      final instructions = tester.widget<Text>(
        find.textContaining('Select the amount in the subject or body'),
      );
      expect(instructions.style?.fontStyle, FontStyle.italic);
      expect(
        instructions.style?.color,
        Theme.of(tester.element(find.text('Email sample')))
            .colorScheme
            .onSurfaceVariant,
      );
      expect(find.byIcon(Icons.pan_tool_alt_outlined), findsOneWidget);
      expect(
        tester
            .widget<SelectableText>(_sampleText(RuleTextSource.subject))
            .textSpan!
            .toPlainText(),
        _sample.header.subject,
      );
      await tester.tap(find.text('Save rule'));
      expect(saved, isNull);
      await tester.pumpAndSettle();
      expect(find.text('Label the amount.'), findsOneWidget);

      await _selectWord(tester, 'Acme');
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(copiedText, 'Acme');

      final editable = await _selectWord(tester, 'Acme');
      if (Theme.of(editable.context).platform == TargetPlatform.iOS) {
        // iOS offers Select All only when the selection is collapsed.
        editable.hideToolbar();
        await _adjustSelection(
          tester,
          editable,
          const TextSelection.collapsed(offset: 0),
        );
        editable.showToolbar();
        await tester.pumpAndSettle();
      }
      await tester.tap(
        find.textContaining(RegExp(r'^Select all$', caseSensitive: false)),
      );
      await tester.pumpAndSettle();
      expect(
        editable.textEditingValue.selection.textInside(message.body),
        message.body,
      );
      await tester.tap(find.text('Label'));
      await tester.pumpAndSettle();
      final drawer = find.byType(BottomSheet);
      expect(drawer, findsOneWidget);
      expect(
        find.descendant(of: drawer, matching: find.text('Ignore text')),
        findsNothing,
      );
      await tester.tapAt(const Offset(20, 50));
      await tester.pumpAndSettle();
      expect(drawer, findsNothing);
      expect(find.byType(InputChip), findsNothing);
      expect(find.text('Save rule'), findsOneWidget);

      await _labelWord(tester, 'Acme', RuleField.amount);
      expect(find.text(amountSelectionError), findsOneWidget);
      expect(find.byTooltip('Remove Amount label'), findsNothing);
      expect(find.text('Save rule'), findsOneWidget);
      await _labelWord(tester, '50', RuleField.amount);

      final merchantStart = message.body.lastIndexOf('Acme');
      await _adjustSelection(
        tester,
        await _selectWord(tester, 'Acme'),
        TextSelection(
          baseOffset: merchantStart + 4,
          extentOffset: merchantStart - 1,
        ),
      );
      await _markSelection(tester, RuleField.merchant);

      final ignoredStart = message.body.indexOf(' abc');
      await _adjustSelection(
        tester,
        await _selectWord(tester, 'abc'),
        TextSelection(baseOffset: ignoredStart, extentOffset: ignoredStart + 4),
      );
      await _markSelection(tester, RuleField.ignore);
      expect(find.byTooltip('Remove Ignore text label'), findsOneWidget);
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(
        saved!.sample.marks.map((mark) => (mark.start, mark.end, mark.field)),
        [
          (
            message.body.indexOf('50'),
            message.body.indexOf('50') + 2,
            RuleField.amount,
          ),
          (merchantStart, merchantStart + 4, RuleField.merchant),
          (ignoredStart, ignoredStart + 4, RuleField.ignore),
        ],
      );
      expect(saved?.match(secondMessage)?.amount, '120.00');
      expect(saved?.match(secondMessage)?.merchant, 'Cafe');

      await tester.tap(find.text('Test rules'));
      await tester.pumpAndSettle();
      expect(find.text('Save transaction'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('creates and previews a subject rule for an empty-body email', (
    tester,
  ) async {
    const subject = RuleTextSource.subject;
    const message = MailMessage(
      header: MailHeader(
        id: '1',
        sender: 'bank@example.com',
        subject: 'Paid 50 to Acme. Reference abcd',
      ),
      body: '',
      hash: 'subject-first',
    );
    const next = MailMessage(
      header: MailHeader(
        id: '2',
        sender: 'bank@example.com',
        subject: 'Paid 120 to Cafe. Reference wxyz',
      ),
      body: '',
      hash: 'subject-second',
    );
    MailRule? saved;
    Widget page(MailMessage sample, List<MailRule> rules) => MaterialApp(
      key: ValueKey(sample.hash),
      home: MessagePage(
        message: sample,
        rules: rules,
        categorySettings: CategoryRuleSettings(),
        onSaveRule: (rule) async => saved = rule,
        onSaveTransaction: (_, _, _) async => false,
      ),
    );

    await tester.pumpWidget(page(message, []));
    await tester.tap(find.text('Create rule'));
    await tester.pumpAndSettle();
    expect(find.text('No readable body text.'), findsOneWidget);
    await _labelWord(tester, '50', RuleField.amount, source: subject);
    await _labelWord(tester, 'Acme', RuleField.merchant, source: subject);
    await _labelWord(tester, 'abcd', RuleField.ignore, source: subject);
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();

    expect(saved!.sample.marks.map((mark) => mark.source), [
      subject,
      subject,
      subject,
    ]);
    await tester.pumpWidget(page(next, [saved!]));
    await tester.tap(find.text('Test rules'));
    await tester.pumpAndSettle();
    expect(find.text('Save transaction'), findsOneWidget);
    expect(find.text('Cafe'), findsOneWidget);
  });

  testWidgets('moves a label across sources and restores both when editing', (
    tester,
  ) async {
    const subject = RuleTextSource.subject;
    const body = RuleTextSource.body;
    const message = MailMessage(
      header: MailHeader(
        id: '1',
        sender: 'bank@example.com',
        subject: 'Amount: 50 / Merchant: Cafe',
      ),
      body: 'Amount: 50 / Merchant: Acme',
      hash: 'mixed-sample',
    );
    MailRule? saved;
    Future<void> save(MailRule rule) async => saved = rule;
    await tester.pumpWidget(
      MaterialApp(
        home: MessagePage(
          message: message,
          rules: const [],
          categorySettings: CategoryRuleSettings(),
          onSaveRule: save,
          onSaveTransaction: (_, _, _) async => false,
        ),
      ),
    );
    await tester.tap(find.text('Create rule'));
    await tester.pumpAndSettle();

    await _labelWord(tester, '50', RuleField.amount);
    await _labelWord(tester, 'Acme', RuleField.merchant);
    await _labelWord(tester, '50', RuleField.amount, source: subject);
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();

    final rule = saved!;
    expect(
      {for (final mark in rule.sample.marks) mark.field: mark.source},
      {RuleField.amount: subject, RuleField.merchant: body},
    );
    await tester.tap(find.text('Test rules'));
    await tester.pumpAndSettle();
    expect(find.text('Save transaction'), findsOneWidget);
    expect(find.text('Acme'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _openRuleEditor(
      tester,
      message: message,
      previous: rule,
      onSave: save,
    );
    for (final (source, value) in [(subject, '50'), (body, 'Acme')]) {
      final pane = _sampleText(source);
      await _revealRuleEditorItem(tester, pane);
      final spans = tester.widget<SelectableText>(pane).textSpan!.children!;
      final highlighted = spans.whereType<TextSpan>().singleWhere(
        (span) => span.text == value,
      );
      expect(highlighted.style?.backgroundColor, isNotNull);
    }
  });

  testWidgets('labels and previews the optional transaction date and time', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 440);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const message = MailMessage(
      header: MailHeader(
        id: '3',
        sender: 'bank@example.com',
        subject: 'Timed alert',
      ),
      body: 'Amount: 50\nPaid to: Acme\nDate: 2026-12-11\nTime: 17:40',
      hash: 'timed',
    );
    MailRule? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: MessagePage(
          message: message,
          rules: const [],
          categorySettings: CategoryRuleSettings(),
          onSaveRule: (rule) async => saved = rule,
          onSaveTransaction: (_, _, _) async => false,
        ),
      ),
    );
    await tester.tap(find.text('Create rule'));
    await tester.pumpAndSettle();
    await _labelWord(tester, '50', RuleField.amount);
    await _labelWord(tester, 'Acme', RuleField.merchant);
    await _labelWord(
      tester,
      '2026-12-11',
      RuleField.transactionDate,
      exactRange: true,
    );
    await _labelWord(
      tester,
      '17:40',
      RuleField.transactionTime,
      exactRange: true,
    );
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);

    await tester.tap(find.text('Test rules'));
    await tester.pumpAndSettle();
    expect(find.text('Transaction date'), findsOneWidget);
    expect(find.text('2026-12-11'), findsOneWidget);
    expect(find.text('Transaction time'), findsOneWidget);
    expect(find.text('17:40'), findsOneWidget);
  });

  testWidgets('Warns about invalid date and time without blocking rule save', (
    tester,
  ) async {
    const message = MailMessage(
      header: MailHeader(id: '1', sender: 'bank@example.com', subject: 'Alert'),
      body:
          'Amount: 50\nPaid to: Acme\nDate: invalid 2026-12-11\nTime: unknown',
      hash: 'invalid-timestamps',
    );
    MailRule? saved;

    await tester.pumpWidget(
      MaterialApp(
        home: MessagePage(
          message: message,
          rules: const [],
          categorySettings: CategoryRuleSettings(),
          onSaveRule: (rule) async => saved = rule,
          onSaveTransaction: (_, _, _) async => false,
        ),
      ),
    );
    await tester.tap(find.text('Create rule'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Credit'));
    await tester.pumpAndSettle();
    await _labelWord(tester, '50', RuleField.amount);
    await _labelWord(tester, 'Acme', RuleField.merchant);
    await _labelWord(tester, 'invalid', RuleField.transactionDate);
    await _labelWord(tester, 'unknown', RuleField.transactionTime);
    expect(find.text('Invalid date format'), findsOneWidget);
    expect(find.text('Invalid time format'), findsOneWidget);
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    expect(saved?.direction, TransactionDirection.credit);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        home: RuleEditorPage(
          message: message,
          previous: saved,
          initialMarks: saved!.sample.marks,
          onSave: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Invalid date format'), findsOneWidget);
    expect(find.text('Invalid time format'), findsOneWidget);
    expect(
      tester
          .widget<SegmentedButton<TransactionDirection>>(
            find.byType(SegmentedButton<TransactionDirection>),
          )
          .selected,
      {TransactionDirection.credit},
    );
    await _labelWord(
      tester,
      '2026-12-11',
      RuleField.transactionDate,
      exactRange: true,
    );
    expect(find.text('Invalid date format'), findsNothing);
    await tester.tap(find.byTooltip('Remove Transaction time label'));
    await tester.pumpAndSettle();
    expect(find.text('Invalid time format'), findsNothing);
  });

  testWidgets('creates a named standalone rule with an explicit Always', (
    tester,
  ) async {
    final initial = CategoryRuleSettings();
    CategoryRuleSettings? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: CategoryRulesPage(
          settings: initial,
          onSave: (settings) async => saved = settings,
        ),
      ),
    );

    await tester.tap(find.byTooltip('Create category rule'));
    await tester.pumpAndSettle();
    expect(find.text('Email sample'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Rule name'),
      '  Salary payments  ',
    );
    await tester.tap(find.byType(DropdownButtonFormField<TransactionCategory>));
    await tester.pumpAndSettle();
    final salaryOptions = find.text('Salary');
    if (salaryOptions.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        salaryOptions,
        160,
        scrollable: find.byType(Scrollable).last,
      );
    }
    final salary = salaryOptions.last;
    await tester.ensureVisible(salary);
    await tester.tap(salary);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(find.text('Add a condition or choose Always.'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Always'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Add condition'), findsNothing);
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();

    final rule = saved!.rules.single;
    expect(rule.name, 'Salary payments');
    expect(rule.category, TransactionCategory.salary);
    expect(rule.conditions.single.operator, CategoryOperator.always);
    expect(find.text(rule.name), findsOneWidget);
    expect(initial.rules, isEmpty);
  });

  testWidgets(
    'saves direction defaults and restores the saved value on failure',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final initial = CategoryRuleSettings();
      CategoryRuleSettings? saved;
      var reject = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: CategoryRulesPage(
            settings: initial,
            onSave: (settings) async {
              if (reject) throw StateError('Storage failure');
              saved = settings;
            },
          ),
        ),
      );

      final defaults = find.byType(DropdownButton<TransactionCategory>);
      final debit = defaults.first;
      final credit = defaults.last;
      expect(
        tester.widget<DropdownButton<TransactionCategory>>(debit).value,
        TransactionCategory.others,
      );
      expect(
        tester.widget<DropdownButton<TransactionCategory>>(credit).value,
        TransactionCategory.others,
      );

      await tester.tap(debit);
      await tester.pumpAndSettle();
      expect(find.text('Salary'), findsNothing);
      final groceries = find.text('Groceries').hitTestable();
      await tester.scrollUntilVisible(
        groceries,
        -160,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(groceries);
      await tester.pumpAndSettle();
      expect(saved?.debitDefault, TransactionCategory.groceries);
      expect(saved?.creditDefault, TransactionCategory.others);

      reject = true;
      await tester.tap(credit);
      await tester.pumpAndSettle();
      expect(find.text('Salary'), findsOneWidget);
      await tester.tap(find.text('Salary'));
      await tester.pumpAndSettle();
      expect(
        find.text('Couldn’t save category rules. Try again.'),
        findsOneWidget,
      );
      expect(
        tester.widget<DropdownButton<TransactionCategory>>(credit).value,
        TransactionCategory.others,
      );
      expect(saved?.creditDefault, TransactionCategory.others);
    },
  );

  testWidgets('filters category rules by name without changing priority', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final settings = CategoryRuleSettings(
      rules: [
        for (final name in ['Local Market', 'Weekly shop', 'MARKET delivery'])
          CategoryRule(
            id: name,
            name: name,
            category: TransactionCategory.groceries,
            conditions: const [
              CategoryCondition(operator: CategoryOperator.always),
            ],
          ),
      ],
    );
    final saves = <CategoryRuleSettings>[];
    await tester.pumpWidget(
      MaterialApp(
        home: CategoryRulesPage(
          settings: settings,
          onSave: (next) async => saves.add(next),
        ),
      ),
    );

    final search = find.widgetWithText(TextField, 'Search by name');
    final create = find.byTooltip('Create category rule');
    final clear = find.byTooltip('Clear category rule search');
    final first = find.text('Local Market');
    final middle = find.text('Weekly shop');
    final last = find.text('MARKET delivery');
    final noResults = find.text('No category rules match your search.');
    final searchBounds = tester.getRect(search);
    expect(searchBounds.width, 320);
    final decoration = tester.widget<TextField>(search).decoration!;
    expect(
      decoration.enabledBorder ?? decoration.border,
      isA<OutlineInputBorder>().having(
        (border) => border.borderRadius.topLeft.x,
        'corner radius',
        greaterThanOrEqualTo(20),
      ),
    );
    expect(noResults, findsNothing);
    expect(clear, findsNothing);

    await tester.enterText(search, '  mArKeT  ');
    await tester.pumpAndSettle();
    expect(tester.getSize(search).height, closeTo(searchBounds.height, 1));
    expect(first, findsOneWidget);
    expect(middle, findsNothing);
    expect(last, findsOneWidget);
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(last).dy));
    expect(create, findsOneWidget);
    expect(find.text('Default debit category'), findsOneWidget);
    expect(find.text('Default credit category'), findsOneWidget);

    await tester.enterText(search, 'Groceries');
    await tester.pumpAndSettle();
    expect(noResults, findsOneWidget);
    expect(find.byType(ListTile), findsNothing);

    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(clear, findsNothing);
    expect(noResults, findsNothing);
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(middle).dy));
    expect(tester.getTopLeft(middle).dy, lessThan(tester.getTopLeft(last).dy));
    expect(saves, isEmpty);

    tester.view.physicalSize = const Size(900, 800);
    await tester.pumpAndSettle();
    expect(tester.getSize(search).width, 720);
  });

  testWidgets('keeps the create button clear of the last category rule', (
    tester,
  ) async {
    await _openCategoryRules(
      tester,
      names: [for (var index = 1; index <= 20; index++) 'Rule $index'],
      onSave: (_) async {},
    );
    final create = find.byType(FloatingActionButton);

    for (final (size, columnRight) in [
      (const Size(360, 800), 360.0),
      (const Size(900, 800), 830.0),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final button = tester.getRect(create);
      expect(button.bottomRight, Offset(columnRight - 16, size.height - 16));

      final scroll = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Rule 20'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      scroll.jumpTo(scroll.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(tester.getRect(create), button);
      expect(
        tester.getRect(_ruleCard('Rule 20')).bottom,
        lessThanOrEqualTo(button.top),
      );
      expect(_ruleHandle('Rule 20').hitTestable(), findsOneWidget);
    }
  });

  testWidgets(
    'edits conditions and deletes the selected rule from the ordered list',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 1200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final original = CategoryRuleSettings(
        rules: [
          CategoryRule(
            id: 'groceries',
            name: 'Groceries over 30',
            category: TransactionCategory.groceries,
            conditions: const [
              CategoryCondition(
                operator: CategoryOperator.greaterThan,
                field: RuleField.amount,
                value: '30',
              ),
              CategoryCondition(
                connector: CategoryConnector.and,
                operator: CategoryOperator.equals,
                field: RuleField.merchant,
                value: 'Acme',
              ),
            ],
          ),
          CategoryRule(
            id: 'other',
            name: 'Everything else',
            category: TransactionCategory.others,
            conditions: const [
              CategoryCondition(operator: CategoryOperator.always),
            ],
          ),
        ],
      );
      CategoryRuleSettings? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: CategoryRulesPage(
            settings: original,
            onSave: (settings) async => saved = settings,
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Groceries over 30'));
      final rows = find.byKey(const ValueKey('category-condition-row'));
      final joins = find.byType(DropdownButtonFormField<CategoryConnector>);
      expect(rows, findsNWidgets(2));
      expect(joins, findsOneWidget);
      expect(find.text('Delete condition'), findsNothing);

      final firstRow = tester.getRect(rows.first);
      await tester.longPressAt(firstRow.topLeft + const Offset(6, 8));
      await tester.pumpAndSettle();
      await tap(find.text('Delete condition'));
      expect(rows, findsOneWidget);
      expect(joins, findsNothing);

      final secondRow = tester.getRect(rows);
      await tester.dragFrom(
        secondRow.topRight + const Offset(-12, 9),
        const Offset(-320, 0),
      );
      await tester.pumpAndSettle();
      await tap(find.text('Delete condition'));
      await tap(find.text('Save changes'));
      expect(saved, isNull);
      expect(find.text('Add a condition or choose Always.'), findsOneWidget);
      await tap(find.widgetWithText(OutlinedButton, 'Always'));

      final always = tester.getRect(rows);
      await tester.dragFrom(
        always.centerRight - const Offset(14, 0),
        const Offset(-320, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('Delete category rule'), findsNothing);
      await tap(find.text('Delete condition'));
      expect(rows, findsNothing);
      await tap(find.widgetWithText(OutlinedButton, 'Always'));
      await tap(find.text('Save changes'));
      expect(saved?.rules.first.id, 'groceries');
      expect(
        saved?.rules.first.conditions.single.operator,
        CategoryOperator.always,
      );

      await _dragRule(tester, 'Groceries over 30', to: 'Everything else');
      expect(saved?.rules.map((rule) => rule.id), ['other', 'groceries']);
      expect(find.text('Delete category rule'), findsNothing);

      final firstRule = find.text('Everything else');
      final subtitle = find.text('Others').last;
      final firstRuleLeft = tester.getTopLeft(firstRule).dx;
      final subtitleLeft = tester.getTopLeft(subtitle).dx;
      final swipe = await tester.startGesture(tester.getCenter(firstRule));
      await swipe.moveBy(const Offset(-24, 0));
      await swipe.moveBy(const Offset(-80, 0));
      await tester.pump();
      final nameDelta = tester.getTopLeft(firstRule).dx - firstRuleLeft;
      expect(nameDelta, lessThan(-40));
      expect(
        tester.getTopLeft(subtitle).dx - subtitleLeft,
        closeTo(nameDelta, 1),
      );
      await swipe.cancel();
      await tester.pumpAndSettle();

      await tester.drag(firstRule, const Offset(-320, 0));
      await tester.pumpAndSettle();
      await tap(find.text('Delete category rule'));
      expect(saved?.rules.single.id, 'groceries');
      expect(original.rules, hasLength(2));
      expect(original.rules.first.conditions, hasLength(2));
    },
  );

  testWidgets('drags a category rule several positions down and back up', (
    tester,
  ) async {
    final saves = <CategoryRuleSettings>[];
    await _openCategoryRules(tester, onSave: (next) async => saves.add(next));

    await _dragRule(tester, 'Rule A', to: 'Rule D');
    const moved = ['Rule B', 'Rule C', 'Rule D', 'Rule A', 'Rule E'];
    expect(saves.single.rules.map((rule) => rule.id), moved);
    expect(_ruleOrder(tester), moved);

    await _dragRule(tester, 'Rule A', to: 'Rule B');
    expect(saves, hasLength(2));
    expect(saves.last.rules.map((rule) => rule.id), _ruleNames);
    expect(_ruleOrder(tester), _ruleNames);
  });

  testWidgets('disables creating a category rule during a save', (
    tester,
  ) async {
    final pending = Completer<void>();
    await _openCategoryRules(tester, onSave: (_) => pending.future);
    VoidCallback? onCreate() => tester
        .widget<FloatingActionButton>(find.byType(FloatingActionButton))
        .onPressed;
    expect(onCreate(), isNotNull);

    await _dragRule(tester, 'Rule A', to: 'Rule C');
    expect(onCreate(), isNull);

    pending.complete();
    await tester.pumpAndSettle();
    expect(onCreate(), isNotNull);
  });

  testWidgets('shows the new rule order and ignores drags during a save', (
    tester,
  ) async {
    final pending = Completer<void>();
    final saves = <CategoryRuleSettings>[];
    await _openCategoryRules(
      tester,
      onSave: (next) {
        saves.add(next);
        return pending.future;
      },
    );

    await _dragRule(tester, 'Rule A', to: 'Rule C');
    const moved = ['Rule B', 'Rule C', 'Rule A', 'Rule D', 'Rule E'];
    expect(_ruleOrder(tester), moved);

    await _dragRule(tester, 'Rule E', to: 'Rule B');
    expect(saves, hasLength(1));
    expect(_ruleOrder(tester), moved);

    pending.complete();
    await tester.pumpAndSettle();
    expect(_ruleOrder(tester), moved);

    await _dragRule(tester, 'Rule E', to: 'Rule B');
    expect(saves, hasLength(2));
    expect(_ruleOrder(tester).first, 'Rule E');
  });

  testWidgets('restores the rule order when saving a move fails', (
    tester,
  ) async {
    final pending = Completer<void>();
    await _openCategoryRules(tester, onSave: (_) => pending.future);

    await _dragRule(tester, 'Rule D', to: 'Rule B');
    expect(_ruleOrder(tester), [
      'Rule A',
      'Rule D',
      'Rule B',
      'Rule C',
      'Rule E',
    ]);

    pending.completeError(StateError('save failed'));
    await tester.pumpAndSettle();
    expect(_ruleOrder(tester), _ruleNames);
    expect(
      find.widgetWithText(SnackBar, 'Couldn’t save category rules. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('hides the rule drag handles while searching', (tester) async {
    await _openCategoryRules(tester, onSave: (_) async {});
    void expectHandles(Matcher matcher) {
      for (final name in _ruleNames) {
        expect(_ruleHandle(name), matcher);
      }
    }

    expectHandles(findsOneWidget);
    expect(find.byTooltip('Move category rule up'), findsNothing);
    expect(find.byTooltip('Move category rule down'), findsNothing);

    await tester.enterText(find.byType(TextField), 'rule');
    await tester.pumpAndSettle();
    expect(_ruleOrder(tester), _ruleNames);
    expect(find.byIcon(Icons.drag_handle), findsNothing);

    await tester.tap(find.byTooltip('Clear category rule search'));
    await tester.pumpAndSettle();
    expectHandles(findsOneWidget);
  });

  testWidgets('opens rule actions from the card but not its drag handle', (
    tester,
  ) async {
    await _openCategoryRules(tester, onSave: (_) async {});

    await tester.longPress(_ruleHandle('Rule B'));
    await tester.pumpAndSettle();
    expect(find.text('Delete category rule'), findsNothing);

    await tester.tap(_ruleHandle('Rule B'));
    await tester.pumpAndSettle();
    expect(find.text('Save changes'), findsNothing);
    expect(_ruleOrder(tester), _ruleNames);

    await tester.longPress(find.text('Rule B'));
    await tester.pumpAndSettle();
    expect(find.text('Delete category rule'), findsOneWidget);
  });

  testWidgets('logs category rule moves and their failures', (tester) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    Map<String, dynamic> fields(String event) {
      final line = logs.singleWhere((line) => line.contains(' $event '));
      return jsonDecode(line.substring(line.indexOf('{')))
          as Map<String, dynamic>;
    }

    Matcher containsFields(Map<String, Object> expected) => allOf([
      for (final MapEntry(:key, :value) in expected.entries)
        containsPair(key, value),
    ]);

    var fail = false;
    await _openCategoryRules(
      tester,
      onSave: (_) async {
        if (fail) throw StateError('save failed');
      },
    );

    await _dragRule(tester, 'Rule A', to: 'Rule C');
    const move = {'ruleId': 'Rule A', 'from': 1, 'to': 3};
    expect(
      fields('DEBUG category_rules.save_started'),
      containsFields({'operation': 'move', ...move}),
    );
    expect(
      fields('INFO category_rules.reordered'),
      containsFields({...move, 'rules': 5}),
    );
    expect(logs.join(), isNot(contains('category_rules.save_failed')));

    logs.clear();
    fail = true;
    await _dragRule(tester, 'Rule E', to: 'Rule B');
    const failedMove = {
      'operation': 'move',
      'ruleId': 'Rule E',
      'from': 5,
      'to': 1,
    };
    expect(
      fields('DEBUG category_rules.save_started'),
      containsFields(failedMove),
    );
    expect(
      fields('ERROR category_rules.save_failed'),
      containsFields(failedMove),
    );
    expect(logs.join(), isNot(contains('category_rules.reordered')));
  });

  testWidgets('logs category rule searches and the create editor opening', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    await _openCategoryRules(tester, onSave: (_) async {});

    await tester.enterText(find.byType(TextField), 'rule c');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Clear category rule search'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Create category rule'));
    await tester.pumpAndSettle();
    expect(find.text('Save rule'), findsOneWidget);

    expect(logs.where((line) => line.contains(' category_rules.')), [
      endsWith(
        'DEBUG category_rules.search_changed '
        '{"searchActive":true,"results":1}',
      ),
      endsWith(
        'DEBUG category_rules.search_changed '
        '{"searchActive":false,"results":5}',
      ),
      endsWith('DEBUG category_rules.create_opened {"rules":5}'),
    ]);
    expect(logs.join('\n').toLowerCase(), isNot(contains('rule c')));
  });

  testWidgets(
    'previews an existing match and writes only after explicit save',
    (tester) async {
      final logs = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = previousDebugPrint);
      final rule = MailRule.fromSample(
        name: 'Card payment',
        sample: _sample,
        marks: _categoryRuleMarks,
      );
      final categorySettings = CategoryRuleSettings(
        rules: [
          CategoryRule(
            id: 'groceries',
            name: 'Market',
            category: TransactionCategory.groceries,
            conditions: const [
              CategoryCondition(
                operator: CategoryOperator.equals,
                field: RuleField.merchant,
                value: 'Market',
              ),
            ],
          ),
          CategoryRule(
            id: 'dining',
            name: 'Dining',
            category: TransactionCategory.foodAndDining,
            conditions: const [
              CategoryCondition(operator: CategoryOperator.always),
            ],
          ),
        ],
      );
      RuleValues? transaction;
      CategoryMatch? savedCategory;
      await tester.pumpWidget(
        MaterialApp(
          home: MessagePage(
            message: _secondMessage,
            rules: [rule],
            categorySettings: categorySettings,
            onSaveRule: (_) async {},
            onSaveTransaction: (_, values, category) async {
              transaction = values;
              savedCategory = category;
              return true;
            },
          ),
        ),
      );
      await tester.tap(find.text('Test rules'));
      await tester.pumpAndSettle();
      expect(transaction, isNull);
      expect(find.text('120.00'), findsOneWidget);
      expect(find.text('Cafe'), findsOneWidget);
      expect(find.text('Category'), findsOneWidget);
      expect(find.text('Food & Dining'), findsOneWidget);
      final match = logs.singleWhere(
        (line) => line.contains('rules.test_rule_completed '),
      );
      expect(match, contains('"categoryId":"food_and_dining"'));
      expect(match, contains('"categoryRulePosition":2'));
      await tester.tap(find.text('Save transaction'));
      await tester.pumpAndSettle();
      expect(transaction?.merchant, 'Cafe');
      expect(savedCategory?.ruleId, 'dining');
      expect(savedCategory?.category, TransactionCategory.foodAndDining);
      expect(find.text('Transaction saved.'), findsOneWidget);
    },
  );
}
