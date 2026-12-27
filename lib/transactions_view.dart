import 'package:material_ui/material_ui.dart';

import 'rules.dart';
import 'workspace.dart';

class TransactionsView extends StatelessWidget {
  const TransactionsView({
    super.key,
    required this.transactions,
    required this.selectedMonth,
    required this.onMonthSelected,
    required this.onDeleteTransaction,
    this.storageError,
  });

  final List<SavedTransaction> transactions;
  final DateTime? selectedMonth;
  final ValueChanged<DateTime> onMonthSelected;
  final ValueChanged<SavedTransaction>? onDeleteTransaction;
  final String? storageError;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final currentMonth = _month(DateTime.now());
    final populatedMonths = {
      for (final transaction in transactions) _month(transaction.date),
    };
    final months = {currentMonth, ...populatedMonths}.toList()
      ..sort((a, b) => b.compareTo(a));
    final month = switch (selectedMonth) {
      final selection? when months.contains(selection) => selection,
      _
          when populatedMonths.contains(currentMonth) ||
              populatedMonths.isEmpty =>
        currentMonth,
      _ => months.firstWhere(populatedMonths.contains),
    };

    final ordered =
        transactions
            .where((transaction) => _month(transaction.date) == month)
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));
    final byDay = <DateTime, List<SavedTransaction>>{};
    for (final transaction in ordered) {
      final local = transaction.date.toLocal();
      final day = DateTime(local.year, local.month, local.day);
      byDay.putIfAbsent(day, () => []).add(transaction);
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
      children: [
        Text(
          'Transactions',
          style: theme.textTheme.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 18),
        DropdownMenu<DateTime>(
          initialSelection: month,
          label: const Text('Month and year'),
          leadingIcon: const Icon(Icons.calendar_month_outlined),
          expandedInsets: EdgeInsets.zero,
          onSelected: (month) {
            if (month != null) onMonthSelected(month);
          },
          dropdownMenuEntries: [
            for (final month in months)
              DropdownMenuEntry(
                value: month,
                label: localizations.formatMonthYear(month),
              ),
          ],
        ),
        const SizedBox(height: 20),
        if (storageError case final error?)
          Text(error, style: TextStyle(color: theme.colorScheme.error))
        else if (byDay.isEmpty)
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 36),
              child: Text('No transactions for this month.'),
            ),
          ),
        for (final day in byDay.entries)
          _TransactionDay(
            day: day.key,
            transactions: day.value,
            onDeleteTransaction: onDeleteTransaction,
          ),
      ],
    );
  }

  static DateTime _month(DateTime date) {
    final local = date.toLocal();
    return DateTime(local.year, local.month);
  }
}

class _TransactionDay extends StatelessWidget {
  const _TransactionDay({
    required this.day,
    required this.transactions,
    required this.onDeleteTransaction,
  });

  final DateTime day;
  final List<SavedTransaction> transactions;
  final ValueChanged<SavedTransaction>? onDeleteTransaction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final use24HourFormat = MediaQuery.alwaysUse24HourFormatOf(context);
    final total = transactions
        .where(
          (transaction) => transaction.direction == TransactionDirection.debit,
        )
        .fold(
          BigInt.zero,
          (sum, transaction) =>
              sum + BigInt.from(transaction.values.amountMinor),
        );
    final amount = formatAmountMinor(total);

    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    localizations.formatFullDate(day),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    amount,
                    semanticsLabel: 'Daily expenditure $amount',
                    textAlign: TextAlign.end,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Card(
            color: theme.colorScheme.surfaceContainerLow,
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              children: [
                for (final (index, transaction) in transactions.indexed) ...[
                  if (index > 0)
                    const Divider(height: 1, indent: 52, endIndent: 12),
                  ListTile(
                    leading: const Icon(Icons.receipt_long_outlined),
                    title: Text(transaction.values.merchant),
                    isThreeLine: true,
                    subtitle: Text(
                      [
                        '${transaction.ruleName} · ${transaction.direction.label}',
                        transaction.values.instrument ?? transaction.sender,
                        localizations.formatTimeOfDay(
                          TimeOfDay.fromDateTime(transaction.date.toLocal()),
                          alwaysUse24HourFormat: use24HourFormat,
                        ),
                      ].join('\n'),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          transaction.values.amount,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        IconButton(
                          tooltip:
                              'Delete transaction for ${transaction.values.merchant}',
                          onPressed: onDeleteTransaction == null
                              ? null
                              : () => onDeleteTransaction!(transaction),
                          icon: const Icon(Icons.delete_outline),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
