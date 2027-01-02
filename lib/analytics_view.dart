import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'payment_mode.dart';
import 'payment_mode_field.dart';
import 'rules.dart';
import 'transaction_category.dart';
import 'transactions_view.dart';
import 'workspace.dart';

enum _ExpenseGrouping {
  category('Category', Icons.category_outlined),
  merchant('Merchant', Icons.storefront_outlined),
  paymentMode('Payment mode', Icons.payments_outlined),
  paymentInstrument('Payment instrument', Icons.credit_card_outlined);

  const _ExpenseGrouping(this.label, this.icon);

  final String label;
  final IconData icon;

  Map<String, Object> get logFields => {
    'grouping': name,
    'groupingIconCodePoint': icon.codePoint,
  };

  (Object?, String) groupFor(SavedTransaction transaction) => switch (this) {
    category => (transaction.category, transaction.category.label),
    merchant => _textGroup(
      transaction.values.merchant == RuleValues.unavailableMerchant
          ? null
          : transaction.values.merchant,
    ),
    paymentMode => (transaction.paymentMode, transaction.paymentMode.label),
    paymentInstrument => _textGroup(transaction.values.instrument),
  };

  static (String?, String) _textGroup(String? value) {
    final label = value?.trim();
    if (label == null || label.isEmpty) {
      return (null, RuleValues.unavailableMerchantDisplayName);
    }
    return (label.toLowerCase(), label);
  }
}

class _ExpenseGroup {
  _ExpenseGroup(this.key, this.label);

  final Object? key;
  final String label;
  BigInt amount = BigInt.zero;
}

typedef _ExpenseSummary = ({BigInt total, List<_ExpenseGroup> groups});

typedef _SummaryInput = ({
  ObjectKey transactions,
  _ExpenseGrouping grouping,
  DateTime start,
  DateTime endExclusive,
});

_ExpenseSummary _summarize(
  List<SavedTransaction> transactions,
  _SummaryInput input,
) {
  final groups = <Object?, _ExpenseGroup>{};
  var total = BigInt.zero;
  for (final transaction in transactions) {
    if (transaction.direction != TransactionDirection.debit ||
        transaction.date.isBefore(input.start) ||
        !transaction.date.isBefore(input.endExclusive)) {
      continue;
    }
    final (key, label) = input.grouping.groupFor(transaction);
    final group = groups.putIfAbsent(key, () => _ExpenseGroup(key, label));
    final amount = BigInt.from(transaction.values.amountMinor);
    group.amount += amount;
    total += amount;
  }
  return (
    total: total,
    groups: groups.values.toList()
      ..sort((first, second) {
        final byAmount = second.amount.compareTo(first.amount);
        return byAmount == 0 ? first.label.compareTo(second.label) : byAmount;
      }),
  );
}

class AnalyticsView extends StatefulWidget {
  const AnalyticsView({
    super.key,
    required this.transactions,
    required this.scrollController,
    required this.active,
    this.storageError,
    this.now,
  });

  final List<SavedTransaction> transactions;
  final ScrollController scrollController;
  final bool active;
  final String? storageError;
  final DateTime? now;

  @override
  State<AnalyticsView> createState() => _AnalyticsViewState();
}

class _AnalyticsViewState extends State<AnalyticsView> {
  static const _initialGroupCount = 5;

  var _dateFilter = const TransactionFilter();
  var _grouping = _ExpenseGrouping.category;
  var _showAll = false;
  var _reportedSummary = false;
  _SummaryInput? _summaryInput;
  _ExpenseSummary? _summary;

  _ExpenseSummary? _summaryFor(DateTime now) {
    final range = _dateFilter.dateBounds(now);
    final input = (
      transactions: ObjectKey(widget.transactions),
      grouping: _grouping,
      start: range.start,
      endExclusive: DateTime(
        range.end.year,
        range.end.month,
        range.end.day + 1,
      ),
    );
    if (_summaryInput == input) return _summary;
    _summaryInput = input;

    final fields = {'period': _dateFilter.period.name, ..._grouping.logFields};
    try {
      final summary = _summarize(widget.transactions, input);
      final resultFields = {...fields, 'groups': summary.groups.length};
      AppLog.debug('analytics.summary_recomputed', resultFields);
      if (!_reportedSummary) {
        AppLog.info('analytics.summary_ready', resultFields);
        _reportedSummary = true;
      }
      return _summary = summary;
    } catch (error, stack) {
      AppLog.error('analytics.summary_failed', error, stack, fields);
      return _summary = null;
    }
  }

  void _changeDate(TransactionPeriod period, DateTimeRange? dates) {
    if (period == _dateFilter.period && dates == _dateFilter.dates) return;
    setState(() {
      _dateFilter = _dateFilter.withPeriod(period, dates);
      _showAll = false;
    });
  }

  void _changeGrouping(_ExpenseGrouping grouping) {
    if (grouping == _grouping) return;
    AppLog.debug('analytics.grouping_requested', {
      'previousGrouping': _grouping.name,
      ...grouping.logFields,
    });
    setState(() {
      _grouping = grouping;
      _showAll = false;
    });
    AppLog.info('analytics.grouping_changed', grouping.logFields);
  }

  @override
  Widget build(BuildContext context) {
    final now = (widget.now ?? DateTime.now()).toLocal();
    final storageError = widget.storageError;
    final summary = storageError != null
        ? null
        : widget.active
        ? _summaryFor(now)
        : _summary;
    final error =
        storageError ??
        (widget.active && summary == null
            ? 'Expenses could not be calculated.'
            : null);
    final groupCount = summary?.groups.length ?? 0;
    final showMore = !_showAll && groupCount > _initialGroupCount;
    final visibleCount = showMore ? _initialGroupCount : groupCount;
    final theme = Theme.of(context);

    return CustomScrollView(
      controller: widget.scrollController,
      primary: false,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
          sliver: SliverList.list(
            children: [
              TransactionDateFilter(
                filter: _dateFilter,
                now: now,
                onChanged: _changeDate,
                enabled: storageError == null,
                logPrefix: 'analytics',
                helpText: 'Analytics date range',
              ),
              const SizedBox(height: 16),
              if (error != null)
                Text(error, style: TextStyle(color: theme.colorScheme.error)),
              if (summary != null) ...[
                _ExpenseCard(
                  children: [
                    Text('Total expenses', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 4),
                    Text(
                      formatAmountMinor(summary.total),
                      style: theme.textTheme.headlineSmall,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
              ],
              FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: 0.5,
                child: FilterPill(
                  icon: _grouping.icon,
                  label: _grouping.label,
                  tooltip: 'Group by',
                  enabled: storageError == null,
                  outlined: false,
                  singleLine: true,
                  options: [
                    for (final grouping in _ExpenseGrouping.values)
                      (
                        label: grouping.label,
                        selected: grouping == _grouping,
                        onSelected: () => _changeGrouping(grouping),
                      ),
                  ],
                ),
              ),
              if (summary != null && groupCount == 0)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Text(
                    'No expenses for this period.',
                    textAlign: TextAlign.center,
                  ),
                ),
            ],
          ),
        ),
        if (summary != null)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            sliver: SliverList.builder(
              itemCount: visibleCount,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _ExpenseGroupCard(
                  group: summary.groups[index],
                  total: summary.total,
                ),
              ),
            ),
          ),
        if (showMore)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Center(
                child: TextButton(
                  onPressed: () => setState(() => _showAll = true),
                  child: const Text('Show more'),
                ),
              ),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 20)),
      ],
    );
  }
}

class _ExpenseGroupCard extends StatelessWidget {
  const _ExpenseGroupCard({required this.group, required this.total});

  final _ExpenseGroup group;
  final BigInt total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final icon = switch (group.key) {
      TransactionCategory category => CategoryIcon(category, size: 32),
      PaymentMode mode => Icon(paymentModeIcon(mode), size: 32),
      _ => null,
    };
    final share = total == BigInt.zero
        ? 0.0
        : group.amount.toDouble() / total.toDouble();
    final percentage = '${(share * 100).toStringAsFixed(1)}%';
    return _ExpenseCard(
      leading: icon,
      children: [
        Text(group.label, style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          spacing: 8,
          overflowAlignment: OverflowBarAlignment.end,
          overflowSpacing: 4,
          children: [
            Text(
              formatAmountMinor(group.amount),
              style: theme.textTheme.titleMedium,
            ),
            Semantics(
              label: 'Share of total expenses',
              child: Text(percentage, style: theme.textTheme.labelLarge),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ExcludeSemantics(
          child: LinearProgressIndicator(
            value: share,
            minHeight: 6,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      ],
    );
  }
}

class _ExpenseCard extends StatelessWidget {
  const _ExpenseCard({required this.children, this.leading});

  final List<Widget> children;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      color: colors.surfaceContainerLow,
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            if (leading case final icon?) ...[icon, const SizedBox(width: 12)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
