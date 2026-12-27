import 'package:cointrail/rules.dart';
import 'package:cointrail/transactions_view.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

SavedTransaction _transaction(
  String merchant,
  DateTime date,
  int amountMinor, {
  TransactionDirection direction = TransactionDirection.debit,
}) => SavedTransaction(
  hash: merchant,
  subject: 'Receipt',
  sender: 'bank@example.test',
  ruleName: 'Bank transfers',
  values: RuleValues(amountMinor: amountMinor, merchant: merchant),
  date: date.toUtc(),
  direction: direction,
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
              onDeleteTransaction: null,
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
      tester.getTopLeft(find.text('Refund')).dy,
      lessThan(tester.getTopLeft(find.text('Lunch')).dy),
    );
    expect(find.text('0.30'), findsOneWidget);
    expect(find.text('1.00'), findsOneWidget);
    expect(
      find.text('Bank transfers · Credit\nbank@example.test\n11:45 PM'),
      findsOneWidget,
    );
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
}
