import 'package:cointrail/mail_content.dart';
import 'package:cointrail/rule_editor.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _sample = MailMessage(
  header: MailHeader(uid: 1, sender: 'bank@example.com', subject: 'Card alert'),
  body: 'Amount: 50\nPaid to: Acme\nRef: abc',
  hash: 'first',
);

const _secondMessage = MailMessage(
  header: MailHeader(
    uid: 2,
    sender: 'bank@example.com',
    subject: 'Second alert',
  ),
  body: 'Amount: 120\nPaid to: Cafe\nRef: xyz',
  hash: 'second',
);

const _categoryRuleMarks = [
  TextMark(8, 10, RuleField.amount),
  TextMark(20, 24, RuleField.merchant),
  TextMark(30, 33, RuleField.ignore),
];

Future<void> _labelWord(
  WidgetTester tester,
  String word,
  RuleField field, {
  bool exactRange = false,
}) async {
  final body = find.byType(SelectableText);
  if (body.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      body,
      100,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(body);
  await tester.pumpAndSettle();
  final selectable = find.descendant(
    of: body,
    matching: find.byType(EditableText),
  );
  final editable = tester.state<EditableTextState>(selectable);
  final offset = editable.textEditingValue.text.indexOf(word);
  final render = editable.renderEditable;
  final local = render.getLocalRectForCaret(TextPosition(offset: offset + 1));
  await tester.longPressAt(render.localToGlobal(local.center));
  await tester.pumpAndSettle();
  if (exactRange) {
    editable.hideToolbar();
    editable.userUpdateTextEditingValue(
      editable.textEditingValue.copyWith(
        selection: TextSelection(
          baseOffset: offset,
          extentOffset: offset + word.length,
        ),
      ),
      SelectionChangedCause.drag,
    );
    editable.showToolbar();
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text('Label selection'));
  await tester.pumpAndSettle();
  final label = find.descendant(
    of: find.byType(BottomSheet),
    matching: find.text(field.label),
  );
  await tester.ensureVisible(label);
  await tester.tap(label);
  await tester.pumpAndSettle();
}

void main() {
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
          header: MailHeader(uid: 4, sender: sender, subject: 'Private sample'),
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
          onSaveRule: (_) async {},
          onSaveTransaction: (_, _) async =>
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
    expect(
      logs.join('\n'),
      isNot(
        matches(
          RegExp(
            r'Private sample|Private skipped rule|Private transaction failure|'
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
          uid: 3,
          sender: 'bank@example.com',
          subject: 'Timed alert',
        ),
        body: 'Amount: 50\nPaid to: Acme\nCard: Visa\nDate: 2026-12-11\nTime: 17:40',
        hash: 'timed-with-card',
      );
      const selections = {
        RuleField.amount: '50',
        RuleField.merchant: 'Acme',
        RuleField.instrument: 'Visa',
        RuleField.transactionDate: '2026-12-11',
        RuleField.transactionTime: '17:40',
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
                seedColor: const Color(0xff12655c),
                brightness: brightness,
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

        final body = find.byType(SelectableText);
        await tester.scrollUntilVisible(
          body,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        final text = tester.widget<SelectableText>(body);
        final highlights = text.textSpan!.children!.whereType<TextSpan>();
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
          chipColors.add(background);

          expect(highlight.style?.backgroundColor, background);
          expect(highlight.style?.color, foreground);
          if (entry.key == RuleField.merchant) {
            final orange = HSLColor.fromColor(background);
            merchantColors[brightness] = orange;
            expect(orange.hue, inInclusiveRange(12.0, 35.0));
            expect(orange.saturation, greaterThan(0.55));
            final ratio =
                (foreground.computeLuminance() + 0.05) /
                (background.computeLuminance() + 0.05);
            expect(ratio < 1 ? 1 / ratio : ratio, greaterThanOrEqualTo(4.5));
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
    'labels message text and tests the resulting rule on another email',
    (tester) async {
      MailRule? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: MessagePage(
            message: _sample,
            rules: const [],
            onSaveRule: (rule) async => saved = rule,
            onSaveTransaction: (rule, values) async => false,
          ),
        ),
      );

      await tester.tap(find.text('Create rule'));
      await tester.pumpAndSettle();
      final instructions = tester.widget<Text>(
        find.textContaining('Select the amount and merchant in the email'),
      );
      expect(instructions.style?.fontStyle, FontStyle.italic);
      expect(
        instructions.style?.color,
        Theme.of(tester.element(find.text('Email sample')))
            .colorScheme
            .onSurfaceVariant,
      );
      expect(find.byIcon(Icons.pan_tool_alt_outlined), findsOneWidget);
      final subject = find.widgetWithText(Column, 'Subject');
      expect(
        find.descendant(
          of: subject,
          matching: find.text(_sample.header.subject),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Save rule'));
      expect(saved, isNull);
      await tester.pumpAndSettle();
      expect(find.text('Label the amount and the merchant.'), findsOneWidget);

      await _labelWord(tester, 'Acme', RuleField.amount);
      expect(find.text(amountSelectionError), findsOneWidget);
      expect(find.byTooltip('Remove Amount label'), findsNothing);
      await _labelWord(tester, '50', RuleField.amount);
      await _labelWord(tester, 'Acme', RuleField.merchant);
      await _labelWord(tester, 'abc', RuleField.ignore);
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved?.match(_secondMessage)?.amount, '120.00');
      expect(saved?.match(_secondMessage)?.merchant, 'Cafe');

      await tester.tap(find.text('Test rules'));
      await tester.pumpAndSettle();
      expect(find.text('Save transaction'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('labels and previews the optional transaction date and time', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 440);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const message = MailMessage(
      header: MailHeader(
        uid: 3,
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
          onSaveRule: (rule) async => saved = rule,
          onSaveTransaction: (_, _) async => false,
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
      header: MailHeader(uid: 1, sender: 'bank@example.com', subject: 'Alert'),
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
          onSaveRule: (rule) async => saved = rule,
          onSaveTransaction: (_, _) async => false,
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
          initialMarks: saved!.sample!.marks,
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

  testWidgets('adds an explicit Always category to a new mail rule', (
    tester,
  ) async {
    MailRule? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: RuleEditorPage(
          message: _sample,
          initialMarks: _categoryRuleMarks,
          onSave: (rule) async => saved = rule,
        ),
      ),
    );

    await tester.tap(find.text('Category rules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add category rule'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<TransactionCategory>));
    await tester.pumpAndSettle();
    final groceries = find.text('Groceries').last;
    await tester.ensureVisible(groceries);
    await tester.tap(groceries);
    await tester.pumpAndSettle();
    final addCondition = find.descendant(
      of: find.byTooltip('Add condition'),
      matching: find.byType(OutlinedButton),
    );
    final always = find.widgetWithText(OutlinedButton, 'Always');
    expect(addCondition, findsOneWidget);
    expect(always, findsOneWidget);
    expect(
      tester.getRect(addCondition).overlaps(tester.getRect(always)),
      isFalse,
    );
    await tester.tap(always);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save rule'));
    await tester.pumpAndSettle();

    final categoryRule = saved!.categoryRules.single;
    expect(categoryRule.category, TransactionCategory.groceries);
    expect(categoryRule.conditions.single.operator, CategoryOperator.always);
  });

  testWidgets(
    'preserves incompatible drafts and deletes only the selected item',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 1200);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final previous = MailRule.fromSample(
        name: 'Card payment',
        sample: _sample,
        marks: _categoryRuleMarks,
        categoryRules: [
          CategoryRule(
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
            category: TransactionCategory.others,
            conditions: const [
              CategoryCondition(operator: CategoryOperator.always),
            ],
          ),
        ],
      );
      MailRule? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: RuleEditorPage(
            message: _sample,
            previous: previous,
            initialMarks: _categoryRuleMarks,
            onSave: (rule) async => saved = rule,
          ),
        ),
      );

      final conditionRows = find.byKey(
        const ValueKey('category-condition-row'),
      );
      final joins = find.byType(DropdownButtonFormField<CategoryConnector>);
      final save = find.text('Save changes');
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Category rules'));
      expect(conditionRows, findsNWidgets(3));
      expect(joins, findsOneWidget);
      expect(find.text('Delete category rule'), findsNothing);
      expect(find.text('Delete condition'), findsNothing);
      await tap(find.text('Credit'));
      expect(
        find.text('Choose a category for credit transactions.'),
        findsOneWidget,
      );
      await tap(save);
      expect(saved, isNull);
      await tap(find.text('Debit'));
      expect(
        find.text('Choose a category for credit transactions.'),
        findsNothing,
      );

      final firstRow = tester.getRect(conditionRows.first);
      await tester.longPressAt(firstRow.topLeft + const Offset(6, 8));
      await tester.pumpAndSettle();
      expect(conditionRows, findsNWidgets(3));
      await tap(find.text('Delete condition'));
      expect(joins, findsNothing);
      expect(conditionRows, findsNWidgets(2));

      final remainingRow = tester.getRect(conditionRows.first);
      await tester.dragFrom(
        remainingRow.topRight + const Offset(-8, 6),
        const Offset(-260, 0),
      );
      await tester.pumpAndSettle();
      await tap(find.text('Delete condition'));
      await tap(save);
      expect(saved, isNull);
      expect(
        find.text('Category rule 1 needs a condition or Always.'),
        findsOneWidget,
      );
      await tap(find.widgetWithText(OutlinedButton, 'Always'));

      await tap(find.byTooltip('Move category rule down').first);
      expect(
        tester
            .widgetList<DropdownButtonFormField<TransactionCategory>>(
              find.byType(DropdownButtonFormField<TransactionCategory>),
            )
            .map((dropdown) => dropdown.initialValue),
        [TransactionCategory.others, TransactionCategory.groceries],
      );
      await tester.drag(find.text('Category rule 1'), const Offset(-260, 0));
      await tester.pumpAndSettle();
      await tap(find.text('Delete category rule'));
      await tap(save);
      expect(
        saved?.categoryRules.single.category,
        TransactionCategory.groceries,
      );
      expect(
        saved?.categoryRules.single.conditions.single.operator,
        CategoryOperator.always,
      );
      expect(previous.categoryRules, hasLength(2));
      expect(previous.categoryRules.first.conditions, hasLength(2));
    },
  );

  testWidgets('swipes the category card and Always condition independently', (
    tester,
  ) async {
    final previous = MailRule.fromSample(
      name: 'Card payment',
      sample: _sample,
      marks: _categoryRuleMarks,
      categoryRules: [
        CategoryRule(
          category: TransactionCategory.groceries,
          conditions: const [
            CategoryCondition(operator: CategoryOperator.always),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RuleEditorPage(
          message: _sample,
          previous: previous,
          initialMarks: _categoryRuleMarks,
          onSave: (_) async {},
        ),
      ),
    );
    await tester.tap(find.text('Category rules'));
    await tester.pumpAndSettle();

    final header = find.text('Category rule 1');
    final category = find.byType(DropdownButtonFormField<TransactionCategory>);
    final row = find.byKey(const ValueKey('category-condition-row'));
    final categoryLeft = tester.getTopLeft(category).dx;
    final rowLeft = tester.getTopLeft(row).dx;

    final headerDrag = await tester.startGesture(tester.getCenter(header));
    await headerDrag.moveBy(const Offset(-24, 0));
    await headerDrag.moveBy(const Offset(-80, 0));
    await tester.pump();
    final categoryOffset = tester.getTopLeft(category).dx - categoryLeft;
    final rowOffset = tester.getTopLeft(row).dx - rowLeft;
    expect(categoryOffset, lessThan(-40));
    expect(rowOffset, closeTo(categoryOffset, 1));
    await headerDrag.cancel();
    await tester.pumpAndSettle();

    final rowRect = tester.getRect(row);
    final start = Offset(
      tester.getRect(category).right - 20,
      rowRect.center.dy,
    );
    expect(start.dx, greaterThan(rowRect.center.dx));
    await tester.dragFrom(start, const Offset(-360, 0));
    await tester.pumpAndSettle();
    expect(find.text('Delete category rule'), findsNothing);
    expect(find.text('Delete condition'), findsOneWidget);
    await tester.tap(find.text('Delete condition'));
    await tester.pumpAndSettle();

    expect(row, findsNothing);
    expect(header, findsOneWidget);
    expect(
      tester
          .widget<DropdownButtonFormField<TransactionCategory>>(category)
          .initialValue,
      TransactionCategory.groceries,
    );
    expect(find.widgetWithText(OutlinedButton, 'Always'), findsOneWidget);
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
        categoryRules: [
          CategoryRule(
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
            category: TransactionCategory.foodAndDining,
            conditions: const [
              CategoryCondition(operator: CategoryOperator.always),
            ],
          ),
        ],
      );
      RuleValues? transaction;
      await tester.pumpWidget(
        MaterialApp(
          home: MessagePage(
            message: _secondMessage,
            rules: [rule],
            onSaveRule: (_) async {},
            onSaveTransaction: (_, values) async {
              transaction = values;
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
      expect(find.text('Transaction saved.'), findsOneWidget);
    },
  );
}
