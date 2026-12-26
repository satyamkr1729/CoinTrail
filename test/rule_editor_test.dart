import 'package:cointrail/mail_content.dart';
import 'package:cointrail/rule_editor.dart';
import 'package:cointrail/rules.dart';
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

Future<void> _labelWord(
  WidgetTester tester,
  String word,
  RuleField field,
) async {
  final selectable = find.descendant(
    of: find.byType(SelectableText),
    matching: find.byType(EditableText),
  );
  final editable = tester.state<EditableTextState>(selectable);
  final offset = editable.textEditingValue.text.indexOf(word) + 1;
  final render = editable.renderEditable;
  final local = render.getLocalRectForCaret(TextPosition(offset: offset));
  await tester.longPressAt(render.localToGlobal(local.center));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Label selection'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(field.label).last);
  await tester.pumpAndSettle();
}

void main() {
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
      await tester.tap(find.text('Save rule'));
      expect(saved, isNull);
      await tester.pumpAndSettle();
      expect(find.text('Label the amount and the merchant.'), findsOneWidget);

      await _labelWord(tester, '50', RuleField.amount);
      await _labelWord(tester, 'Acme', RuleField.merchant);
      await _labelWord(tester, 'abc', RuleField.ignore);
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved?.match(_secondMessage)?.amount, '120');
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

  testWidgets(
    'previews an existing match and writes only after explicit save',
    (tester) async {
      final rule = MailRule.fromSample(
        name: 'Card payment',
        sample: _sample,
        marks: const [
          TextMark(8, 10, RuleField.amount),
          TextMark(20, 24, RuleField.merchant),
          TextMark(30, 33, RuleField.ignore),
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
      expect(find.text('120'), findsOneWidget);
      expect(find.text('Cafe'), findsOneWidget);
      await tester.tap(find.text('Save transaction'));
      await tester.pumpAndSettle();
      expect(transaction?.merchant, 'Cafe');
      expect(find.text('Transaction saved.'), findsOneWidget);
    },
  );
}
