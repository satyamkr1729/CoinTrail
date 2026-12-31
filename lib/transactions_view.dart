import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'inbox_search.dart';
import 'rules.dart';
import 'search_field.dart';
import 'transaction_category.dart';
import 'workspace.dart';

enum TransactionPeriod {
  currentMonth('Current month'),
  lastMonth('Last month'),
  currentYear('Current year'),
  dateRange('Date range');

  const TransactionPeriod(this.label);
  final String label;
}

@immutable
class TransactionFilter {
  const TransactionFilter({
    this.period = TransactionPeriod.currentMonth,
    this.dates,
    this.direction,
    this.query = '',
  }) : assert((period == TransactionPeriod.dateRange) == (dates != null));

  final TransactionPeriod period;
  final DateTimeRange? dates;
  final TransactionDirection? direction;
  final String query;

  TransactionFilter withPeriod(
    TransactionPeriod period, [
    DateTimeRange? dates,
  ]) => TransactionFilter(
    period: period,
    dates: dates,
    direction: direction,
    query: query,
  );

  TransactionFilter withDirection(TransactionDirection? direction) =>
      TransactionFilter(
        period: period,
        dates: dates,
        direction: direction,
        query: query,
      );

  TransactionFilter withQuery(String query) => TransactionFilter(
    period: period,
    dates: dates,
    direction: direction,
    query: query,
  );

  bool includesDate(DateTime date, DateTime now) {
    final day = DateUtils.dateOnly(date.toLocal());
    return switch (period) {
      TransactionPeriod.currentMonth => DateUtils.isSameMonth(day, now),
      TransactionPeriod.lastMonth => DateUtils.isSameMonth(
        day,
        DateTime(now.year, now.month - 1),
      ),
      TransactionPeriod.currentYear => day.year == now.year,
      TransactionPeriod.dateRange =>
        !day.isBefore(dates!.start) && !day.isAfter(dates!.end),
    };
  }

  bool matches(SavedTransaction transaction) {
    if (direction != null && transaction.direction != direction) return false;
    final text = query.trim().toLowerCase();
    final values = transaction.values;
    return transaction.description.toLowerCase().contains(text) ||
        values.merchant.toLowerCase().contains(text) ||
        values.merchantDisplayName.toLowerCase().contains(text);
  }
}

// Match the debit and credit colors used by Android transaction notifications.
Color _directionColor(BuildContext context, TransactionDirection direction) {
  final isLight = Theme.of(context).brightness == Brightness.light;
  return switch (direction) {
    TransactionDirection.debit =>
      isLight ? const Color(0xffb3261e) : const Color(0xffffb4ab),
    TransactionDirection.credit =>
      isLight ? const Color(0xff1b5e20) : const Color(0xff8cd98e),
  };
}

String _total(
  Iterable<SavedTransaction> transactions,
  TransactionDirection direction,
) => formatAmountMinor(
  transactions
      .where((transaction) => transaction.direction == direction)
      .fold(
        BigInt.zero,
        (sum, transaction) => sum + BigInt.from(transaction.values.amountMinor),
      ),
);

class TransactionsView extends StatefulWidget {
  const TransactionsView({
    super.key,
    required this.transactions,
    required this.filter,
    required this.onFilterChanged,
    required this.onAddTransaction,
    required this.onOpenTransaction,
    required this.onChangeTransactionCategories,
    required this.onDeleteTransactions,
    this.onConnectMailbox,
    this.busy = false,
    this.storageError,
    this.now,
  });

  final List<SavedTransaction> transactions;
  final TransactionFilter filter;
  final ValueChanged<TransactionFilter> onFilterChanged;
  final VoidCallback onAddTransaction;
  final ValueChanged<SavedTransaction> onOpenTransaction;
  final Future<bool> Function(List<SavedTransaction>, TransactionCategory)
  onChangeTransactionCategories;
  final Future<bool> Function(List<SavedTransaction>) onDeleteTransactions;
  final VoidCallback? onConnectMailbox;
  final bool busy;
  final String? storageError;
  final DateTime? now;

  @override
  State<TransactionsView> createState() => _TransactionsViewState();
}

class _TransactionsViewState extends State<TransactionsView> {
  late final _search = TextEditingController(text: widget.filter.query);
  final _selected = <String>{};
  bool _actingOnSelection = false;

  bool get _busy => widget.busy || _actingOnSelection;
  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void didUpdateWidget(covariant TransactionsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.filter != oldWidget.filter) _selected.clear();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _toggleSelection(SavedTransaction transaction) {
    setState(() {
      if (!_selected.remove(transaction.hash)) _selected.add(transaction.hash);
    });
  }

  Future<void> _runSelectionAction(Future<bool> Function() action) async {
    if (_busy) return;
    setState(() => _actingOnSelection = true);
    try {
      if (await action() && mounted) _selected.clear();
    } finally {
      if (mounted) setState(() => _actingOnSelection = false);
    }
  }

  Future<bool> _changeSelectedCategory(List<SavedTransaction> selection) async {
    final directions = selection
        .map((transaction) => transaction.direction)
        .toSet();
    final categories = TransactionCategory.values.where(
      (category) => directions.every(category.supportsDirection),
    );
    FocusScope.of(context).unfocus();
    AppLog.debug('transactions.category_picker_opened', {
      'selected': selection.length,
      'directions': directions.length,
    });
    final category = await showModalBottomSheet<TransactionCategory>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Change category',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              for (final category in categories)
                ListTile(
                  leading: CategoryIcon(category),
                  title: Text(category.label),
                  onTap: () => Navigator.of(context).pop(category),
                ),
            ],
          ),
        ),
      ),
    );
    if (category == null || !mounted) return false;
    return widget.onChangeTransactionCategories(selection, category);
  }

  void _handleBack(bool didPop, Object? _) {
    if (didPop) return;
    final scaffold = Scaffold.maybeOf(context);
    if (scaffold?.isDrawerOpen ?? false) {
      scaffold!.closeDrawer();
      return;
    }
    if (_busy) return;
    AppLog.debug('transactions.selection_cleared_by_back', {
      'selected': _selected.length,
    });
    setState(_selected.clear);
  }

  void _changeFilter(TransactionFilter filter) {
    final now = _now;
    AppLog.debug('transactions.filter_changed', {
      'period': filter.period.name,
      'direction': filter.direction?.name ?? 'all',
      'searchActive': filter.query.trim().isNotEmpty,
      'results': widget.transactions
          .where((item) => filter.includesDate(item.date, now))
          .where(filter.matches)
          .length,
    });
    widget.onFilterChanged(filter);
  }

  void _changePeriod(TransactionPeriod period, [DateTimeRange? dates]) {
    final previous = widget.filter;
    _changeFilter(previous.withPeriod(period, dates));
    AppLog.info('transactions.date_filter_applied', {
      'period': period.name,
      'previousPeriod': previous.period.name,
    });
  }

  Future<void> _pickDateRange() async {
    final fields = {'replacingRange': widget.filter.dates != null};
    AppLog.debug('transactions.date_range_opened', fields);
    try {
      final dates = await showDateRangePicker(
        context: context,
        firstDate: DateTime(1),
        lastDate: DateTime(9999, 12, 31),
        currentDate: _now,
        initialDateRange: widget.filter.dates,
        helpText: 'Transaction date range',
        saveText: 'Apply',
        confirmText: 'Apply',
      );
      if (dates == null || !mounted) return;
      _changePeriod(TransactionPeriod.dateRange, dates);
    } catch (error, stack) {
      AppLog.error('transactions.date_range_failed', error, stack, fields);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Couldn’t apply the date range. Try again.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = _now;
    final inPeriod = widget.transactions
        .where((item) => widget.filter.includesDate(item.date, now))
        .toList();
    final listed = inPeriod.where(widget.filter.matches).toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    final selection = listed
        .where((transaction) => _selected.contains(transaction.hash))
        .toList();

    return PopScope(
      canPop: selection.isEmpty && !_actingOnSelection,
      onPopInvokedWithResult: _handleBack,
      child: LayoutBuilder(
        builder: (context, constraints) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Lets the search box scroll when a keyboard leaves too little height.
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: constraints.maxHeight),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                child: SearchField(
                  controller: _search,
                  hintText: 'Search description or merchant',
                  clearTooltip: 'Clear transaction search',
                  enabled: !_busy,
                  onChanged: (query) =>
                      _changeFilter(widget.filter.withQuery(query)),
                ),
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  _list(inPeriod, listed, selecting: selection.isNotEmpty),
                  if (selection.isNotEmpty)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: SafeArea(
                        top: false,
                        minimum: const EdgeInsets.all(16),
                        child: _selectionActions(selection),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filters() {
    final filter = widget.filter;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _FilterPill(
                icon: Icons.calendar_month_outlined,
                label: filter.dates == null
                    ? filter.period.label
                    : formatInboxDateRange(context, filter.dates!),
                tooltip: 'Filter by date',
                enabled: !_busy,
                options: [
                  for (final period in TransactionPeriod.values)
                    (
                      label: period.label,
                      selected: period == filter.period,
                      onSelected: period == TransactionPeriod.dateRange
                          ? _pickDateRange
                          : () => _changePeriod(period),
                    ),
                ],
              ),
              _FilterPill(
                icon: Icons.swap_vert,
                label: filter.direction?.label ?? 'All',
                tooltip: 'Filter by type',
                enabled: !_busy,
                options: [
                  for (final direction in [
                    null,
                    TransactionDirection.credit,
                    TransactionDirection.debit,
                  ])
                    (
                      label: direction?.label ?? 'All',
                      selected: direction == filter.direction,
                      onSelected: () =>
                          _changeFilter(filter.withDirection(direction)),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        IconButton.filledTonal(
          tooltip: 'Add transaction',
          style: IconButton.styleFrom(minimumSize: const Size.square(48)),
          onPressed: _busy || widget.storageError != null
              ? null
              : widget.onAddTransaction,
          icon: const Icon(Icons.add),
        ),
      ],
    );
  }

  Widget _list(
    List<SavedTransaction> inPeriod,
    List<SavedTransaction> listed, {
    required bool selecting,
  }) {
    final byDay = <DateTime, List<SavedTransaction>>{};
    for (final transaction in listed) {
      final day = DateUtils.dateOnly(transaction.date.toLocal());
      byDay.putIfAbsent(day, () => []).add(transaction);
    }
    final days = byDay.entries.toList();

    return CustomScrollView(
      // Start at the top whenever the filter changes.
      key: ObjectKey(widget.filter),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          sliver: SliverList.list(
            children: [
              if (widget.onConnectMailbox case final connect?) ...[
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: connect,
                    icon: const Icon(Icons.add),
                    label: const Text('Connect mailbox'),
                  ),
                ),
                const SizedBox(height: 10),
              ],
              _filters(),
              const SizedBox(height: 16),
              if (widget.storageError case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                )
              else ...[
                Row(
                  children: [
                    Expanded(
                      child: _SummaryCard(
                        label: 'Money in',
                        amount: _total(inPeriod, TransactionDirection.credit),
                        color: _directionColor(
                          context,
                          TransactionDirection.credit,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _SummaryCard(
                        label: 'Total Spends',
                        amount: _total(inPeriod, TransactionDirection.debit),
                        color: _directionColor(
                          context,
                          TransactionDirection.debit,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                if (listed.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 36),
                    child: Text(
                      inPeriod.isEmpty
                          ? 'No transactions for this period.'
                          : 'No transactions match your search or filter.',
                      textAlign: TextAlign.center,
                    ),
                  ),
              ],
            ],
          ),
        ),
        SliverList.builder(
          // Lets the pinned rows repaint whenever the list scrolls.
          addRepaintBoundaries: false,
          itemCount: days.length,
          itemBuilder: (context, index) => _TransactionDay(
            day: days[index].key,
            transactions: days[index].value,
            selectedHashes: selecting ? _selected : null,
            onActivate: _busy
                ? null
                : selecting
                ? _toggleSelection
                : widget.onOpenTransaction,
            onStartSelection: _busy || selecting ? null : _toggleSelection,
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.only(
            bottom:
                MediaQuery.paddingOf(context).bottom + (selecting ? 96 : 20),
          ),
        ),
      ],
    );
  }

  Widget _selectionActions(List<SavedTransaction> selection) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHigh,
      elevation: 6,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Cancel',
              onPressed: _busy ? null : () => setState(_selected.clear),
              icon: const Icon(Icons.close),
            ),
            const SizedBox(width: 6),
            IconButton(
              tooltip: 'Change category',
              onPressed: _busy
                  ? null
                  : () => _runSelectionAction(
                      () => _changeSelectedCategory(selection),
                    ),
              icon: const Icon(Icons.category_outlined),
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              tooltip: 'Delete',
              style: IconButton.styleFrom(
                backgroundColor: colors.error,
                foregroundColor: colors.onError,
              ),
              onPressed: _busy
                  ? null
                  : () => _runSelectionAction(
                      () => widget.onDeleteTransactions(selection),
                    ),
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.enabled,
    required this.options,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final bool enabled;
  final List<({String label, bool selected, VoidCallback onSelected})> options;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = enabled ? colors.onSurface : theme.disabledColor;
    return PopupMenuButton<void>(
      tooltip: tooltip,
      enabled: enabled,
      position: PopupMenuPosition.under,
      borderRadius: BorderRadius.circular(999),
      itemBuilder: (_) => [
        for (final option in options)
          CheckedPopupMenuItem(
            checked: option.selected,
            onTap: option.onSelected,
            child: Text(option.label),
          ),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        decoration: ShapeDecoration(
          shape: StadiumBorder(side: BorderSide(color: colors.outline)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: foreground),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                style: theme.textTheme.labelLarge?.copyWith(color: foreground),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.arrow_drop_down, size: 20, color: foreground),
          ],
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.label,
    required this.amount,
    required this.color,
  });

  final String label;
  final String amount;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      color: theme.colorScheme.surfaceContainerLow,
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall,
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                amount,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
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
    final amount = _total(transactions, TransactionDirection.debit);
    final hasDebits = transactions.any(
      (transaction) => transaction.direction == TransactionDirection.debit,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      // Paints and hit tests the pinned row above the cards.
      verticalDirection: VerticalDirection.up,
      children: [
        RepaintBoundary(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Column(
              children: [
                for (final transaction in transactions)
                  _TransactionCard(
                    transaction: transaction,
                    selected: selectedHashes?.contains(transaction.hash),
                    onTap: onActivate == null
                        ? null
                        : () => onActivate!(transaction),
                    onLongPress: onStartSelection == null
                        ? null
                        : () => onStartSelection!(transaction),
                  ),
              ],
            ),
          ),
        ),
        _StickyHeader(
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            // Hides the cards that scroll beneath the pinned row.
            child: ColoredBox(
              color: theme.scaffoldBackgroundColor,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        localizations.formatMediumDate(day),
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    if (hasDebits) ...[
                      const SizedBox(width: 12),
                      Text(
                        amount,
                        semanticsLabel: 'Daily expenditure $amount',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: _directionColor(
                            context,
                            TransactionDirection.debit,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Keeps [child] at the top of the viewport while its parent box is there.
class _StickyHeader extends SingleChildRenderObjectWidget {
  const _StickyHeader({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderStickyHeader();
}

/// Reads its position while painting, so nothing between it and the viewport
/// may be a repaint boundary.
class _RenderStickyHeader extends RenderProxyBox {
  Offset? _paintedShift;

  Offset get _shift {
    final top = localToGlobal(
      Offset.zero,
      ancestor: RenderAbstractViewport.of(this),
    ).dy;
    final room = (parent! as RenderBox).size.height - size.height;
    return Offset(0, (-top).clamp(0, room));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final shift = _shift;
    if (shift != _paintedShift) {
      _paintedShift = shift;
      markNeedsSemanticsUpdate();
    }
    super.paint(context, offset + shift);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final shift = _shift;
    transform.translateByDouble(shift.dx, shift.dy, 0, 1);
  }

  // The shifted child can lie outside this box.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hitTestChildren(result, position: position);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: _shift,
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final description = transaction.description.trim();
    final values = transaction.values;
    final merchant = values.merchantDisplayName;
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
        contentPadding: const EdgeInsets.symmetric(horizontal: 14),
        horizontalTitleGap: 10,
        minLeadingWidth: 22,
        leading: selected == null
            ? CategoryIcon(transaction.category, size: 22)
            : Checkbox(
                value: selected!,
                onChanged: onTap == null ? null : (_) => onTap!(),
              ),
        title: Text(
          description.isEmpty ? merchant : description,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
        ),
        subtitle: DefaultTextStyle.merge(
          style: const TextStyle(fontSize: 13),
          child: Wrap(
            children: [
              if (description.isNotEmpty) ...[
                Text(
                  values.merchant != RuleValues.unavailableMerchant &&
                          merchant.characters.length > 10
                      ? '${merchant.characters.take(10).string.trimRight()}…'
                      : merchant,
                  semanticsLabel: merchant,
                ),
                const Text(' · '),
              ],
              Text(
                transaction.category.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const Text(' · '),
              Text(time),
            ],
          ),
        ),
        trailing: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              transaction.values.amount,
              style: theme.textTheme.titleMedium?.copyWith(
                color: _directionColor(context, transaction.direction),
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
