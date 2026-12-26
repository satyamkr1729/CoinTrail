import 'dart:convert';

import 'package:cointrail/demo_mail.dart';
import 'package:cointrail/main.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Pages through the demo inbox and opens a sample', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' || 'listTransactions' => <String>[],
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('Card payment at Northstar Coffee'), findsOneWidget);

    final next = find.byTooltip('Next page');
    await tester.scrollUntilVisible(
      next,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Page 1 of 2'), findsOneWidget);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 2'), findsOneWidget);
    expect(find.text('Card payment at Northstar Coffee'), findsNothing);

    await tester.tap(find.text('Card payment at River Books'));
    await tester.pumpAndSettle();
    expect(find.text('Create rule'), findsOneWidget);
    expect(find.text('Test rules'), findsOneWidget);
  });

  for (final legacy in [false, true]) {
    testWidgets(
      legacy
          ? 'Attaches the original email to an older rule'
          : 'Edits a saved rule in place using its original email',
      (tester) async {
        final sample = demoMessages.first;
        TextMark select(String text, RuleField field) {
          final start = sample.body.indexOf(text);
          return TextMark(start, start + text.length, field);
        }

        final rule = MailRule.fromSample(
          name: 'Card payments',
          sample: sample,
          marks: [
            select('INR 280.00', RuleField.amount),
            select('Northstar Coffee', RuleField.merchant),
            select('•• 4821', RuleField.instrument),
            select('HB-10494', RuleField.ignore),
          ],
        );
        final stored = rule.toJson();
        if (legacy) stored.remove('sample');
        final rows = {'rule/${rule.id}': jsonEncode(stored)};
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(CointrailStore.channel, (
          call,
        ) async {
          switch (call.method) {
            case 'listValues':
              final prefix = call.arguments['prefix'] as String;
              return [
                for (final row in rows.entries)
                  if (row.key.startsWith(prefix)) row.value,
              ];
            case 'listTransactions':
              return <String>[];
            case 'writeValue':
              rows[call.arguments['key'] as String] =
                  call.arguments['value'] as String;
              return null;
            default:
              throw StateError('Unexpected storage request: ${call.method}');
          }
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(CointrailStore.channel, null),
        );

        await tester.pumpWidget(const MyApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rules'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Edit Card payments'));
        await tester.pumpAndSettle();
        if (legacy) {
          final original = find.text(sample.header.subject);
          await tester.scrollUntilVisible(
            original,
            120,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(original);
          await tester.pumpAndSettle();
        }
        expect(find.text('Edit rule'), findsOneWidget);
        expect(find.text(sample.header.subject), findsOneWidget);
        expect(find.byTooltip('Remove Amount label'), findsOneWidget);
        expect(find.byTooltip('Remove Ignore text label'), findsOneWidget);
        final highlights = tester
            .widget<SelectableText>(find.byType(SelectableText))
            .textSpan!
            .children!
            .whereType<TextSpan>();
        for (final (field, value) in [
          (RuleField.amount, 'INR 280.00'),
          (RuleField.merchant, 'Northstar Coffee'),
          (RuleField.instrument, '•• 4821'),
        ]) {
          final chip = tester.widget<InputChip>(
            find.widgetWithText(InputChip, field.label),
          );
          final highlight = highlights.singleWhere(
            (span) => span.text == value,
          );
          expect(chip.backgroundColor, isNotNull);
          expect(chip.backgroundColor, highlight.style!.backgroundColor);
          expect(chip.labelStyle!.color, highlight.style!.color);
        }
        await tester.enterText(
          find.byType(TextFormField),
          'Updated card payments',
        );
        await tester.tap(find.text('Save changes'));
        await tester.pumpAndSettle();

        expect(find.text('Updated card payments'), findsOneWidget);
        expect(rows.keys, ['rule/${rule.id}']);
        final edited = MailRule.fromJson(
          jsonDecode(rows.values.single) as Map<String, dynamic>,
        );
        expect(edited.sample?.message.hash, sample.hash);
        expect(
          edited.sample?.marks.any((mark) => mark.field == RuleField.ignore),
          isTrue,
        );
      },
    );
  }
}
