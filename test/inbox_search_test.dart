import 'package:cointrail/inbox_search.dart';
import 'package:cointrail/mail_content.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'sent_date.dart';

void main() {
  testWidgets('shows the device-local sent day and a year only when needed', (
    tester,
  ) async {
    final now = DateTime(2026, 1, 2);
    final headers = [
      for (final date in [
        DateTime(2025, 12, 31, 23, 59, 59),
        DateTime(2026, 1, 1),
      ])
        for (final offset in [...sentOffsets, null])
          MailHeader(
            sender: 'sender@example.test',
            subject: 'Near midnight',
            date: date.toUtc(),
            sentOffsetMinutes: offset,
          ),
      const MailHeader(
        id: '3',
        sender: 'sender@example.test',
        subject: 'No date',
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Column(
            children: [
              for (final header in headers)
                Text(formatInboxDate(context, header, now: now)),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Jan 1'), findsNWidgets(4));
    expect(find.text('Dec 31, 2025'), findsNWidgets(4));
    expect(find.text('Date unavailable'), findsOneWidget);
  });

  testWidgets('requires a filter and validates the full sender address', (
    tester,
  ) async {
    InboxSearch? result;
    await _openSearch(tester, onResult: (search) => result = search);

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a sender, subject, or sent date.'), findsOneWidget);

    final sender = find.widgetWithText(TextFormField, 'Sender address');
    await tester.enterText(sender, 'example.test');
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a full email address.'), findsOneWidget);

    await tester.enterText(sender, 'Bank+Alert@Example.TEST ');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Subject contains'),
      ' Résumé ',
    );
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(result?.sender, 'bank+alert@example.test');
    expect(result?.subject, 'Résumé');
  });

  testWidgets('accepts a single sent day as a date-only search', (
    tester,
  ) async {
    InboxSearch? result;
    await _openSearch(tester, onResult: (search) => result = search);
    await tester.tap(find.text('Single date'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).last, '12/31/2025');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    expect(result?.dates?.start, DateTime(2025, 12, 31));
    expect(result?.dates?.end, DateTime(2025, 12, 31));
    expect(result?.sender, isEmpty);
    expect(result?.subject, isEmpty);
  });

  testWidgets('accepts both endpoints of a sent date range', (tester) async {
    InboxSearch? result;
    await _openSearch(tester, onResult: (search) => result = search);
    await tester.tap(find.text('Date range'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Switch to input'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Start Date'),
      '12/31/2025',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'End Date'),
      '01/02/2026',
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    expect(result?.dates?.start, DateTime(2025, 12, 31));
    expect(result?.dates?.end, DateTime(2026, 1, 2));
  });
}

Future<void> _openSearch(
  WidgetTester tester, {
  required void Function(InboxSearch?) onResult,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              onResult(await showInboxSearch(context, const InboxSearch()));
            },
            child: const Text('Open filters'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open filters'));
  await tester.pumpAndSettle();
}
