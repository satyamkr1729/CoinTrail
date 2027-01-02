import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'payment_mode.dart';
import 'payment_mode_field.dart';
import 'rules.dart' show formatAmountMinor;
import 'transaction_category.dart';
import 'transaction_filter_options.dart';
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
    paymentMode => (transaction.paymentMode, transaction.paymentMode.label),
    merchant || paymentInstrument => _searchField!.groupFor(transaction),
  };

  TransactionSearchField? get _searchField => switch (this) {
    merchant => TransactionSearchField.merchant,
    paymentInstrument => TransactionSearchField.paymentInstrument,
    category || paymentMode => null,
  };

  TransactionFilter transactionFilter(
    TransactionFilter dates,
    _ExpenseGroup group,
  ) {
    final key = group.key;
    final field = _searchField;
    return TransactionFilter(
      period: dates.period,
      dates: dates.dates,
      options: TransactionFilterOptions.selected(
        direction: TransactionDirection.debit,
        categories: key is TransactionCategory ? {key} : null,
        paymentModes: key is PaymentMode ? {key} : null,
      ),
      query: field == null ? '' : group.label,
      exactGroupSearch: field == null
          ? null
          : (field: field, key: key as String?),
    );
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
    required this.onOpenTransactions,
    this.storageError,
    this.now,
  });

  final List<SavedTransaction> transactions;
  final ScrollController scrollController;
  final bool active;
  final ValueChanged<TransactionFilter> onOpenTransactions;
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
  final _collapsedGroups = <Object?>{};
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
    final previous = _summaryInput;
    if (previous == input) return _summary;
    if (previous != null &&
        (previous.start != input.start ||
            previous.endExclusive != input.endExclusive)) {
      _collapsedGroups.clear();
    }
    _summaryInput = input;

    final fields = {
      'period': _dateFilter.period.name,
      ..._grouping.logFields,
      'collapsedGroups': _collapsedGroups.length,
    };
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
      _collapsedGroups.clear();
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
      _collapsedGroups.clear();
    });
    AppLog.info('analytics.grouping_changed', grouping.logFields);
  }

  void _openTransactions(_ExpenseGroup group) {
    final fields = {'period': _dateFilter.period.name, ..._grouping.logFields};
    AppLog.debug('analytics.group_transactions_requested', fields);
    try {
      widget.onOpenTransactions(
        _grouping.transactionFilter(_dateFilter, group),
      );
      AppLog.info('analytics.group_transactions_opened', fields);
    } catch (error, stack) {
      AppLog.error('analytics.group_transactions_failed', error, stack, fields);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Couldn’t open transactions. Try again.')),
      );
    }
  }

  void _setCollapsed(_ExpenseGroup group, bool collapsed) {
    if (_collapsedGroups.contains(group.key) == collapsed) return;
    final fields = {
      'period': _dateFilter.period.name,
      ..._grouping.logFields,
      'collapsed': collapsed,
    };
    AppLog.debug('analytics.group_collapse_requested', fields);
    setState(() {
      if (collapsed) {
        _collapsedGroups.add(group.key);
      } else {
        _collapsedGroups.remove(group.key);
      }
    });
    AppLog.info('analytics.group_collapse_changed', {
      ...fields,
      'collapsedGroups': _collapsedGroups.length,
    });
  }

  BigInt _totalAfterCollapse(_ExpenseSummary summary) {
    var total = summary.total;
    if (_collapsedGroups.isEmpty) return total;
    for (final group in summary.groups) {
      if (_collapsedGroups.contains(group.key)) total -= group.amount;
    }
    return total;
  }

  Widget _groupCard(_ExpenseGroup group, BigInt total) {
    final collapsed = _collapsedGroups.contains(group.key);
    final towardStart =
        collapsed == (Directionality.of(context) == TextDirection.rtl);
    final direction = towardStart
        ? DismissDirection.endToStart
        : DismissDirection.startToEnd;
    final marker = collapsed ? Icons.chevron_right : Icons.chevron_left;
    final colors = Theme.of(context).colorScheme;
    void toggle() => _setCollapsed(group, !collapsed);

    return Padding(
      key: ValueKey((_grouping, group.key)),
      padding: const EdgeInsets.only(top: 8),
      child: Dismissible(
        key: ValueKey((
          _grouping,
          _dateFilter,
          _summaryInput?.start,
          _summaryInput?.endExclusive,
          group.key,
          collapsed,
        )),
        direction: direction,
        resizeDuration: null,
        onDismissed: (_) => toggle(),
        background: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.primaryContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Align(
            alignment: collapsed ? Alignment.centerLeft : Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Icon(marker, color: colors.onPrimaryContainer),
            ),
          ),
        ),
        child: _ExpenseGroupCard(
          group: group,
          total: total,
          collapsed: collapsed,
          onTap: collapsed ? toggle : () => _openTransactions(group),
          marker: IconButton(
            tooltip: '${collapsed ? 'Restore' : 'Collapse'} ${group.label}',
            icon: Icon(marker),
            color: colors.primary,
            onPressed: toggle,
          ),
        ),
      ),
    );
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
    final total = summary == null ? BigInt.zero : _totalAfterCollapse(summary);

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
                      formatAmountMinor(total),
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
              itemBuilder: (context, index) =>
                  _groupCard(summary.groups[index], total),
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
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 20),
        ),
      ],
    );
  }
}

class _ExpenseGroupCard extends StatelessWidget {
  const _ExpenseGroupCard({
    required this.group,
    required this.total,
    required this.collapsed,
    required this.onTap,
    required this.marker,
  });

  final _ExpenseGroup group;
  final BigInt total;
  final bool collapsed;
  final VoidCallback onTap;
  final Widget marker;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = Text(group.label, style: theme.textTheme.titleSmall);
    if (collapsed) {
      return _ExpenseCard(leftAction: marker, onTap: onTap, children: [title]);
    }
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
      rightAction: marker,
      onTap: onTap,
      children: [
        title,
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
  const _ExpenseCard({
    required this.children,
    this.leading,
    this.leftAction,
    this.rightAction,
    this.onTap,
  });

  final List<Widget> children;
  final Widget? leading;
  final Widget? leftAction;
  final Widget? rightAction;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final details = Padding(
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
    );
    return Card(
      color: colors.surfaceContainerLow,
      margin: EdgeInsets.zero,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Row(
        textDirection: TextDirection.ltr,
        children: [
          ?leftAction,
          Expanded(
            child: onTap == null
                ? details
                : InkWell(onTap: onTap, child: details),
          ),
          ?rightAction,
        ],
      ),
    );
  }
}
