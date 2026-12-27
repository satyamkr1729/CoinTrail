import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_details_page.dart';
import 'package:cointrail/transactions_view.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

SavedTransaction _transaction(
  String merchant,
  DateTime date,
  int amountMinor, {
  TransactionDirection direction = TransactionDirection.debit,
  String description = '',
}) => SavedTransaction(
  hash: merchant,
  subject: 'Receipt',
  sender: 'bank@example.test',
  ruleName: 'Bank transfers',
  values: RuleValues(amountMinor: amountMinor, merchant: merchant),
  date: date.toUtc(),
  direction: direction,
  description: description,
);

void main() {
  testWidgets('Groups transactions by local day and totals only debits', (
    tester,
  ) async {
    final now = DateTime.now();
    final month = DateTime(now.year, now.month - 1);
    final previousMonth = DateTime(now.year, now.month - 2);
    final newerDay = DateTime(month.year, month.month, 12);
    final olderDay = DateTime(month.year, month.month, 11);
    final transactions = [
      _transaction('Books', newerDay.add(const Duration(minutes: 15)), 10),
      _transaction('Lunch', newerDay.add(const Duration(hours: 15)), 20),
      _transaction(
        'Refund',
        newerDay.add(const Duration(hours: 23, minutes: 45)),
        100,
        direction: TransactionDirection.credit,
        description: 'Returned books',
      ),
      _transaction('Market', olderDay, 155),
      _transaction('Past receipt', previousMonth, 57),
    ];
    DateTime? selectedMonth;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => TransactionsView(
              transactions: transactions,
              selectedMonth: selectedMonth,
              onMonthSelected: (month) => setState(() => selectedMonth = month),
              onDeleteTransactions: (_) async => false,
              onOpenTransaction: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final dropdown = find.byType(DropdownMenu<DateTime>);
    final localizations = MaterialLocalizations.of(tester.element(dropdown));
    final newerHeading = find.text(localizations.formatFullDate(newerDay));
    final olderHeading = find.text(localizations.formatFullDate(olderDay));
    expect(
      tester.getTopLeft(newerHeading).dy,
      lessThan(tester.getTopLeft(olderHeading).dy),
    );
    expect(
      tester.getTopLeft(find.text('Returned books')).dy,
      lessThan(tester.getTopLeft(find.text('Lunch')).dy),
    );
    expect(find.text('0.30'), findsOneWidget);
    expect(find.text('1.00'), findsOneWidget);
    final refundCard = find.ancestor(
      of: find.text('Returned books'),
      matching: find.byType(Card),
    );
    final lunchCard = find.ancestor(
      of: find.text('Lunch'),
      matching: find.byType(Card),
    );
    expect(refundCard, findsOneWidget);
    expect(lunchCard, findsOneWidget);
    expect(tester.widget(refundCard), isNot(same(tester.widget(lunchCard))));
    final refundMerchant = find.descendant(
      of: refundCard,
      matching: find.text('Refund'),
    );
    final refundTime = find.descendant(
      of: refundCard,
      matching: find.text('11:45 PM'),
    );
    expect(
      tester.getTopLeft(refundMerchant).dx,
      lessThan(tester.getTopLeft(refundTime).dx),
    );
    final lunchTile = tester.widget<ListTile>(
      find.descendant(of: lunchCard, matching: find.byType(ListTile)),
    );
    expect((lunchTile.subtitle as Text).data, '3:00 PM');
    expect(find.textContaining('Bank transfers'), findsNothing);
    expect(find.textContaining('bank@example.test'), findsNothing);
    expect(find.text('Past receipt'), findsNothing);

    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(localizations.formatMonthYear(previousMonth)).last,
    );
    await tester.pumpAndSettle();
    expect(selectedMonth, previousMonth);
    expect(find.text('Past receipt'), findsOneWidget);
    expect(find.text('Books'), findsNothing);

    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(localizations.formatMonthYear(now)).last);
    await tester.pumpAndSettle();
    expect(find.text('No transactions for this month.'), findsOneWidget);
  });

  testWidgets('Selects rows for bulk deletion and keeps failed selections', (
    tester,
  ) async {
    final now = DateTime.now();
    final month = DateTime(now.year, now.month);
    final earlier = DateTime(now.year, now.month - 1);
    final transactions = [
      _transaction('Bakery', month, 100),
      _transaction('Grocer', month, 200),
      _transaction('Market', earlier, 300),
    ];
    final opened = <String>[];
    final attempts = <Set<String>>[];
    DateTime? selectedMonth;
    var canDelete = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => TransactionsView(
              transactions: transactions,
              selectedMonth: selectedMonth,
              onMonthSelected: (month) => setState(() => selectedMonth = month),
              onOpenTransaction: (transaction) => opened.add(transaction.hash),
              onDeleteTransactions: (selection) async {
                final hashes = selection.map((item) => item.hash).toSet();
                attempts.add(hashes);
                if (!canDelete) return false;
                setState(() {
                  transactions.removeWhere(
                    (item) => hashes.contains(item.hash),
                  );
                });
                return true;
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Bakery'));
    expect(opened, ['Bakery']);
    expect(find.text('Delete'), findsNothing);
    expect(find.text('Select'), findsNothing);
    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    await tester.tap(find.text('Bakery'));
    await tester.pumpAndSettle();
    expect(find.text('0 selected'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
    await tester.tap(find.text('Bakery'));
    await tester.tap(find.text('Grocer'));
    await tester.pumpAndSettle();
    expect(opened, ['Bakery']);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(attempts, [
      {'Bakery', 'Grocer'},
    ]);
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.textContaining('selected'), findsNothing);
    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();

    final dropdown = find.byType(DropdownMenu<DateTime>);
    final localizations = MaterialLocalizations.of(tester.element(dropdown));
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(localizations.formatMonthYear(earlier)).last);
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsNothing);
    expect(find.text('2 selected'), findsNothing);

    canDelete = true;
    await tester.longPress(find.text('Market'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(attempts.last, {'Market'});
    expect(find.text('Market'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('Bakery'), findsOneWidget);
    expect(find.text('Grocer'), findsOneWidget);
  });

  testWidgets('Keeps details editable when the source body fails to load', (
    tester,
  ) async {
    final captureDate = DateTime.utc(2026, 6, 17, 10, 48, 39, 256, 123);
    final saved = <SavedTransaction>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => TransactionDetailsPage(
                    transaction: _transaction('Bakery', captureDate, 100),
                    readEmailBody: () async => throw StateError('storage'),
                    onSave: (transaction) async {
                      saved.add(transaction);
                      return saved.length > 1;
                    },
                    onDelete: () async => false,
                  ),
                ),
              ),
              child: const Text('Open details'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open details'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(2), 'invalid');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.text('Enter an amount such as 1,250.50.'), findsOneWidget);

    await tester.enterText(fields.at(2), '4.25');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved.single.values.amountMinor, 425);
    expect(saved.single.date, captureDate);
    expect(
      find.text('The transaction could not be saved. Try again.'),
      findsOneWidget,
    );

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('4.25'), findsOneWidget);
    expect(find.text('Email body could not be loaded.'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Original Email'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Original Email'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Email body could not be loaded.'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Email body could not be loaded.'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, hasLength(2));
    expect(find.text('Open details'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets('Styles the Direction menu in ${brightness.name} mode', (
      tester,
    ) async {
      final colors = ColorScheme.fromSeed(
        seedColor: const Color(0xff12655c),
        brightness: brightness,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme: colors,
            scaffoldBackgroundColor: colors.surface,
          ),
          home: TransactionDetailsPage(
            transaction: _transaction('Bakery', DateTime(2026), 100),
            readEmailBody: () async => null,
            onSave: (_) async => true,
            onDelete: () async => true,
          ),
        ),
      );
      final field = find.byType(DropdownButtonFormField<TransactionDirection>);
      final dropdown = find.descendant(
        of: field,
        matching: find.byType(DropdownButton<TransactionDirection>),
      );
      final decoration = tester
          .widget<InputDecorator>(
            find.descendant(of: field, matching: find.byType(InputDecorator)),
          )
          .decoration;
      final popupColor = tester
          .widget<DropdownButton<TransactionDirection>>(dropdown)
          .dropdownColor;
      if (brightness == Brightness.dark) {
        expect(decoration.filled, isTrue);
        expect(decoration.fillColor, colors.surfaceContainerHighest);
        expect(
          decoration.fillColor!.computeLuminance(),
          greaterThan(colors.surface.computeLuminance()),
        );
        expect(popupColor, colors.surfaceContainerHighest);
      } else {
        expect(decoration.filled, isNot(isTrue));
        expect(popupColor, isNull);
      }
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      expect(find.text('Credit').hitTestable(), findsOneWidget);
    });
  }
}
