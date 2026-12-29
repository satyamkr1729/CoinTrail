import 'package:material_ui/material_ui.dart';

import 'rules.dart';
import 'workspace.dart';

class TransactionsView extends StatefulWidget {
  const TransactionsView({
    super.key,
    required this.transactions,
    required this.selectedMonth,
    required this.onMonthSelected,
    required this.onOpenTransaction,
    required this.onDeleteTransactions,
    this.onConnectMailbox,
    this.busy = false,
    this.storageError,
  });

  final List<SavedTransaction> transactions;
  final DateTime? selectedMonth;
  final ValueChanged<DateTime> onMonthSelected;
  final ValueChanged<SavedTransaction> onOpenTransaction;
  final Future<bool> Function(List<SavedTransaction>) onDeleteTransactions;
  final VoidCallback? onConnectMailbox;
  final bool busy;
  final String? storageError;

  @override
  State<TransactionsView> createState() => _TransactionsViewState();
}

class _TransactionsViewState extends State<TransactionsView> {
  final _selected = <String>{};
  bool _selecting = false;
  bool _deleting = false;

  bool get _busy => widget.busy || _deleting;

  @override
  void didUpdateWidget(covariant TransactionsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedMonth != oldWidget.selectedMonth) _clearSelection();
  }

  void _clearSelection() {
    _selecting = false;
    _selected.clear();
  }

  void _activate(SavedTransaction transaction) {
    if (!_selecting) {
      widget.onOpenTransaction(transaction);
      return;
    }
    setState(() {
      if (!_selected.remove(transaction.hash)) _selected.add(transaction.hash);
    });
  }

  void _startSelection(SavedTransaction transaction) {
    setState(() {
      _selecting = true;
      _selected.add(transaction.hash);
    });
  }

  Future<void> _deleteSelected(List<SavedTransaction> transactions) async {
    setState(() => _deleting = true);
    try {
      if (await widget.onDeleteTransactions(transactions) && mounted) {
        _clearSelection();
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final currentMonth = _month(DateTime.now());
    final populatedMonths = {
      for (final transaction in widget.transactions) _month(transaction.date),
    };
    final months = {currentMonth, ...populatedMonths}.toList()
      ..sort((a, b) => b.compareTo(a));
    final month = switch (widget.selectedMonth) {
      final selection? when months.contains(selection) => selection,
      _
          when populatedMonths.contains(currentMonth) ||
              populatedMonths.isEmpty =>
        currentMonth,
      _ => months.firstWhere(populatedMonths.contains),
    };

    final ordered =
        widget.transactions
            .where((transaction) => _month(transaction.date) == month)
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));
    final byDay = <DateTime, List<SavedTransaction>>{};
    for (final transaction in ordered) {
      final local = transaction.date.toLocal();
      final day = DateTime(local.year, local.month, local.day);
      byDay.putIfAbsent(day, () => []).add(transaction);
    }
    final selection = ordered
        .where((transaction) => _selected.contains(transaction.hash))
        .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Transactions',
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            if (widget.onConnectMailbox case final connect?)
              FilledButton.tonalIcon(
                onPressed: connect,
                icon: const Icon(Icons.add),
                label: const Text('Connect mailbox'),
              ),
          ],
        ),
        const SizedBox(height: 18),
        DropdownMenu<DateTime>(
          key: ValueKey(month),
          initialSelection: month,
          label: const Text('Month and year'),
          leadingIcon: const Icon(Icons.calendar_month_outlined),
          expandedInsets: EdgeInsets.zero,
          enabled: !_busy,
          onSelected: (month) {
            if (month == null || _busy) return;
            setState(_clearSelection);
            widget.onMonthSelected(month);
          },
          dropdownMenuEntries: [
            for (final month in months)
              DropdownMenuEntry(
                value: month,
                label: localizations.formatMonthYear(month),
              ),
          ],
        ),
        if (_selecting)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text('${selection.length} selected'),
                if (selection.isNotEmpty)
                  TextButton.icon(
                    onPressed: _busy ? null : () => _deleteSelected(selection),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Delete'),
                  ),
                TextButton(
                  onPressed: _busy ? null : () => setState(_clearSelection),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 20),
        if (widget.storageError case final error?)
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
            selectedHashes: _selecting ? _selected : null,
            onActivate: _busy ? null : _activate,
            onStartSelection: _busy || _selecting ? null : _startSelection,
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
    required this.selectedHashes,
    required this.onActivate,
    required this.onStartSelection,
  });

  final DateTime day;
  final List<SavedTransaction> transactions;
  final Set<String>? selectedHashes;
  final ValueChanged<SavedTransaction>? onActivate;
  final ValueChanged<SavedTransaction>? onStartSelection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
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
      padding: const EdgeInsets.only(bottom: 14),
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
          for (final transaction in transactions)
            _TransactionCard(
              transaction: transaction,
              selected: selectedHashes?.contains(transaction.hash),
              onTap: onActivate == null ? null : () => onActivate!(transaction),
              onLongPress: onStartSelection == null
                  ? null
                  : () => onStartSelection!(transaction),
            ),
        ],
      ),
    );
  }
}

class _TransactionCard extends StatelessWidget {
  const _TransactionCard({
    required this.transaction,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final SavedTransaction transaction;
  final bool? selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final description = transaction.description.trim();
    final merchant = transaction.values.merchant;
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(transaction.date.toLocal()),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );

    return Card(
      color: colors.surfaceContainerLow,
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: ListTile(
        key: ValueKey(transaction.hash),
        onTap: onTap,
        onLongPress: onLongPress,
        selected: selected ?? false,
        leading: selected == null
            ? null
            : Checkbox(
                value: selected!,
                onChanged: onTap == null ? null : (_) => onTap!(),
              ),
        title: Text(
          description.isEmpty ? merchant : description,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Row(
          children: [
            if (description.isNotEmpty) ...[
              Flexible(
                child: Text(
                  merchant,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Text(' · '),
            ],
            Flexible(
              flex: 2,
              child: Text(
                transaction.category.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Text(' · '),
            Text(time),
          ],
        ),
        trailing: Text(
          transaction.values.amount,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}
