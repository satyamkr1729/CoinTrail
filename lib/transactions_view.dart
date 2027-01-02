import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'floating_actions.dart';
import 'inbox_search.dart';
import 'rules.dart';
import 'saved_filters.dart';
import 'search_field.dart';
import 'transaction_category.dart';
import 'transaction_filter_options.dart';
import 'transaction_filter_sheet.dart';
import 'transaction_rows.dart';
import 'workspace.dart';

enum TransactionPeriod {
  currentMonth('Current month'),
  lastMonth('Last month'),
  currentYear('Current year'),
  dateRange('Date range');

  const TransactionPeriod(this.label);
  final String label;
}

enum TransactionSearchField {
  merchant,
  paymentInstrument;

  (String?, String) groupFor(SavedTransaction transaction) {
    final values = transaction.values;
    final value = switch (this) {
      merchant =>
        values.merchant == RuleValues.unavailableMerchant
            ? null
            : values.merchant,
      paymentInstrument => values.instrument,
    };
    final label = value?.trim();
    if (label == null || label.isEmpty) {
      return (null, RuleValues.unavailableMerchantDisplayName);
    }
    return (label.toLowerCase(), label);
  }
}

@immutable
class TransactionFilter {
  const TransactionFilter({
    this.period = TransactionPeriod.currentMonth,
    this.dates,
    this.options = const TransactionFilterOptions(),
    this.query = '',
    this.exactGroupSearch,
    this.savedFilterId,
  }) : assert((period == TransactionPeriod.dateRange) == (dates != null));

  final TransactionPeriod period;
  final DateTimeRange? dates;
  final TransactionFilterOptions options;
  final String query;

  /// The analytics group to search for while [query] shows its display label.
  final ({TransactionSearchField field, String? key})? exactGroupSearch;

  /// The saved filter that [options] came from, until they are changed by hand.
  final String? savedFilterId;

  TransactionFilter withPeriod(
    TransactionPeriod period, [
    DateTimeRange? dates,
  ]) => TransactionFilter(
    period: period,
    dates: dates,
    options: options,
    query: query,
    exactGroupSearch: exactGroupSearch,
    savedFilterId: savedFilterId,
  );

  TransactionFilter withOptions(
    TransactionFilterOptions options, {
    String? savedFilterId,
  }) => TransactionFilter(
    period: period,
    dates: dates,
    options: options,
    query: query,
    exactGroupSearch: exactGroupSearch,
    savedFilterId: savedFilterId,
  );

  TransactionFilter withSavedFilter(SavedFilter? saved) => withOptions(
    saved?.options ?? const TransactionFilterOptions(),
    savedFilterId: saved?.id,
  );

  TransactionFilter withQuery(String query) => TransactionFilter(
    period: period,
    dates: dates,
    options: options,
    query: query,
    savedFilterId: savedFilterId,
  );

  bool includesDate(DateTime date, DateTime now) {
    final day = DateUtils.dateOnly(date.toLocal());
    final range = dateBounds(now);
    return !day.isBefore(range.start) && !day.isAfter(range.end);
  }

  /// Inclusive local calendar dates for the selected period.
  ({DateTime start, DateTime end}) dateBounds(DateTime now) => switch (period) {
    TransactionPeriod.currentMonth => (
      start: DateTime(now.year, now.month),
      end: DateTime(now.year, now.month + 1, 0),
    ),
    TransactionPeriod.lastMonth => (
      start: DateTime(now.year, now.month - 1),
      end: DateTime(now.year, now.month, 0),
    ),
    TransactionPeriod.currentYear => (
      start: DateTime(now.year),
      end: DateTime(now.year, 12, 31),
    ),
    TransactionPeriod.dateRange => (start: dates!.start, end: dates!.end),
  };

  bool matches(SavedTransaction transaction) =>
      _matcher(query.trim().toLowerCase())(transaction);

  bool Function(SavedTransaction) _matcher(String text) {
    final direction = options.direction;
    final categories = options.categories;
    final paymentModes = options.paymentModes;
    final exactGroup = exactGroupSearch;
    final unavailable = RuleValues.unavailableMerchantDisplayName.toLowerCase();
    return (transaction) {
      if (direction != null && direction != transaction.direction ||
          categories != null && !categories.contains(transaction.category) ||
          paymentModes != null &&
              !paymentModes.contains(transaction.paymentMode)) {
        return false;
      }
      if (exactGroup != null) {
        return exactGroup.field.groupFor(transaction).$1 == exactGroup.key;
      }
      if (text.isEmpty) return true;
      final merchant = transaction.values.merchant;
      return transaction.description.toLowerCase().contains(text) ||
          merchant.toLowerCase().contains(text) ||
          merchant == RuleValues.unavailableMerchant &&
              unavailable.contains(text);
    };
  }
}

// Match the debit and credit colors used by Android transaction notifications.
Color directionColor(BuildContext context, TransactionDirection direction) {
  final isLight = Theme.of(context).brightness == Brightness.light;
  return switch (direction) {
    TransactionDirection.debit =>
      isLight ? const Color(0xffb3261e) : const Color(0xffffb4ab),
    TransactionDirection.credit =>
      isLight ? const Color(0xff1b5e20) : const Color(0xff8cd98e),
  };
}

typedef _DatedTransaction = ({DateTime day, SavedTransaction transaction});

class _TransactionResults {
  _TransactionResults(this.filter, this.today, this.ordered) {
    final range = filter.dateBounds(today);
    final text = filter.query.trim().toLowerCase();
    searchActive = text.isNotEmpty || filter.exactGroupSearch != null;
    final matches = filter._matcher(text);
    var credit = BigInt.zero;
    var debit = BigInt.zero;
    DateTime? day;
    BigInt? dayDebit;

    void finishDay() {
      if (day case final date?) {
        rows[dayRowIndices.last] = TransactionDayRow(date, dayDebit);
        if (dayDebit case final total?) debit += total;
      }
    }

    for (
      var index = _firstDayAtOrBefore(range.end);
      index < ordered.length;
      index++
    ) {
      final entry = ordered[index];
      if (entry.day.isBefore(range.start)) break;
      hasTransactionsInPeriod = true;
      final transaction = entry.transaction;
      if (!matches(transaction)) continue;
      if (day != entry.day) {
        finishDay();
        day = entry.day;
        dayDebit = null;
        dayRowIndices.add(rows.length);
        rows.add(TransactionDayRow(entry.day, null));
      }
      final amount = BigInt.from(transaction.values.amountMinor);
      if (transaction.direction == TransactionDirection.credit) {
        credit += amount;
      } else {
        dayDebit = (dayDebit ?? BigInt.zero) + amount;
      }
      rows.add(TransactionCardRow(transaction));
      count++;
    }
    finishDay();
    moneyIn = formatAmountMinor(credit);
    spends = formatAmountMinor(debit);
    final net = credit - debit;
    netFlow = formatAmountMinor(net.abs());
    netFlowIsNegative = net.isNegative;
  }

  final TransactionFilter filter;
  final DateTime today;
  final List<_DatedTransaction> ordered;
  final rows = <TransactionListRow>[];
  final dayRowIndices = <int>[];
  bool hasTransactionsInPeriod = false;
  int count = 0;
  late final bool searchActive;
  late final String moneyIn;
  late final String spends;
  late final String netFlow;
  late final bool netFlowIsNegative;

  int _firstDayAtOrBefore(DateTime end) {
    var first = 0;
    var last = ordered.length;
    while (first < last) {
      final middle = (first + last) ~/ 2;
      if (ordered[middle].day.isAfter(end)) {
        first = middle + 1;
      } else {
        last = middle;
      }
    }
    return first;
  }
}

enum TransactionAddState { enabled, disabled, hidden }

class AddTransactionButton extends StatelessWidget {
  const AddTransactionButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FloatingActionButton(
    heroTag: null,
    tooltip: 'Add transaction',
    onPressed: onPressed,
    child: const Icon(Icons.add),
  );
}

class TransactionsView extends StatefulWidget {
  const TransactionsView({
    super.key,
    required this.transactions,
    required this.filter,
    required this.onFilterChanged,
    required this.onOpenTransaction,
    required this.onChangeTransactionCategories,
    required this.onDeleteTransactions,
    this.savedFilters = const [],
    this.onAddTransaction,
    this.onConnectMailbox,
    this.onBackFromDrilldown,
    this.addState,
    this.busy = false,
    this.active = true,
    this.storageError,
    this.now,
  });

  final List<SavedTransaction> transactions;
  final TransactionFilter filter;
  final ValueChanged<TransactionFilter> onFilterChanged;
  final VoidCallback? onAddTransaction;
  final ValueChanged<SavedTransaction> onOpenTransaction;
  final Future<bool> Function(List<SavedTransaction>, TransactionCategory)
  onChangeTransactionCategories;
  final Future<bool> Function(List<SavedTransaction>) onDeleteTransactions;
  final List<SavedFilter> savedFilters;
  final VoidCallback? onConnectMailbox;
  final VoidCallback? onBackFromDrilldown;
  final ValueNotifier<TransactionAddState>? addState;
  final bool busy;
  final bool active;
  final String? storageError;
  final DateTime? now;

  @override
  State<TransactionsView> createState() => _TransactionsViewState();
}

class _TransactionsViewState extends State<TransactionsView> {
  late final _search = TextEditingController(text: widget.filter.query);
  final _selected = <String, SavedTransaction>{};
  bool _actingOnSelection = false;
  List<SavedTransaction>? _orderedInput;
  (String, Duration)? _orderedTimeZone;
  List<_DatedTransaction> _ordered = const [];
  _TransactionResults? _preparedResults;
  _TransactionResults? _renderedResults;

  bool get _busy => widget.busy || _actingOnSelection;
  DateTime get _now => widget.now ?? DateTime.now();
  TransactionAddState get _addState => _selected.isNotEmpty
      ? TransactionAddState.hidden
      : _actingOnSelection
      ? TransactionAddState.disabled
      : TransactionAddState.enabled;

  @override
  void didUpdateWidget(covariant TransactionsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.filter == oldWidget.filter) return;
    _selected.clear();
    final query = widget.filter.query;
    if (_search.text != query) {
      _search.value = TextEditingValue(
        text: query,
        selection: TextSelection.collapsed(offset: query.length),
      );
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _updateSelection(VoidCallback update) {
    setState(update);
    widget.addState?.value = _addState;
  }

  void _toggleSelection(SavedTransaction transaction) {
    _updateSelection(() {
      if (_selected.remove(transaction.hash) == null) {
        _selected[transaction.hash] = transaction;
      }
    });
  }

  List<SavedTransaction> _selectedTransactions() =>
      _selected.values.toList()..sort((a, b) => b.date.compareTo(a.date));

  Future<void> _runSelectionAction(Future<bool> Function() action) async {
    if (_busy) return;
    _updateSelection(() => _actingOnSelection = true);
    try {
      if (await action() && mounted) _selected.clear();
    } finally {
      if (mounted) _updateSelection(() => _actingOnSelection = false);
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
    if (_selected.isEmpty) {
      widget.onBackFromDrilldown?.call();
      return;
    }
    AppLog.debug('transactions.selection_cleared_by_back', {
      'selected': _selected.length,
    });
    _updateSelection(_selected.clear);
  }

  _TransactionResults _resultsFor(TransactionFilter filter) {
    final now = _now;
    final timeZone = (now.timeZoneName, now.timeZoneOffset);
    if (!identical(_orderedInput, widget.transactions) ||
        _ordered.length != widget.transactions.length ||
        _orderedTimeZone != timeZone) {
      _ordered =
          [
            for (final transaction in widget.transactions)
              (
                day: DateUtils.dateOnly(transaction.date.toLocal()),
                transaction: transaction,
              ),
          ]..sort((a, b) {
            final dayOrder = b.day.compareTo(a.day);
            return dayOrder == 0
                ? b.transaction.date.compareTo(a.transaction.date)
                : dayOrder;
          });
      _orderedInput = widget.transactions;
      _orderedTimeZone = timeZone;
    }
    final today = DateUtils.dateOnly(now);
    final cached = _preparedResults;
    if (cached != null &&
        identical(cached.ordered, _ordered) &&
        identical(cached.filter, filter) &&
        cached.today == today) {
      return cached;
    }
    final fields = {'period': filter.period.name};
    try {
      final results = _TransactionResults(filter, today, _ordered);
      AppLog.debug('transactions.summary_recomputed', {
        ...fields,
        'results': results.count,
      });
      if (cached == null) AppLog.info('transactions.summary_ready', fields);
      return _preparedResults = results;
    } catch (error, stack) {
      AppLog.error('transactions.summary_failed', error, stack, fields);
      rethrow;
    }
  }

  int _changeFilter(TransactionFilter filter) {
    final results = _resultsFor(filter);
    if (AppLog.debugEnabled) {
      AppLog.debug('transactions.filter_changed', {
        'period': filter.period.name,
        ..._filterLogFields(filter.options),
        'searchActive': results.searchActive,
        'results': results.count,
      });
    }
    widget.onFilterChanged(filter);
    return results.count;
  }

  Map<String, Object> _filterLogFields(TransactionFilterOptions options) => {
    'active': options.isActive,
    'direction': options.direction?.name ?? 'all',
    'categories': options.categories?.length ?? 0,
    'paymentModes': options.paymentModes?.length ?? 0,
  };

  Future<void> _openFilters() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final initial = widget.filter.options;
    try {
      await showTransactionFilterSheet(
        context,
        initial: initial,
        onApply: (options) async {
          if (!mounted) return false;
          if (options == widget.filter.options) return true;
          try {
            final count = _changeFilter(widget.filter.withOptions(options));
            AppLog.info('transactions.filters_applied', {
              ..._filterLogFields(options),
              'results': count,
            });
            return true;
          } catch (error, stack) {
            AppLog.error(
              'transactions.filters_apply_failed',
              error,
              stack,
              _filterLogFields(options),
            );
            return false;
          }
        },
      );
    } catch (error, stack) {
      AppLog.error('transactions.filter_sheet_failed', error, stack);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Couldn’t open filters. Try again.')),
      );
    }
  }

  bool _isActiveFilter(SavedFilter? saved) {
    final filter = widget.filter;
    return saved == null
        ? !filter.options.isActive
        : filter.options.isActive && saved.id == filter.savedFilterId;
  }

  void _selectSavedFilter(SavedFilter? saved) {
    if (_isActiveFilter(saved)) return;
    final fields = {
      'savedFilterId': saved?.id ?? 'none',
      'savedFilters': widget.savedFilters.length,
    };
    AppLog.debug('saved_filters.select_requested', fields);
    try {
      final count = _changeFilter(widget.filter.withSavedFilter(saved));
      AppLog.info('saved_filters.applied', {...fields, 'results': count});
    } catch (error, stack) {
      AppLog.error('saved_filters.apply_failed', error, stack, fields);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Couldn’t apply the filter. Try again.')),
      );
    }
  }

  void _refreshSelection(_TransactionResults results) {
    final previous = _renderedResults;
    _renderedResults = results;
    if (identical(previous, results) || _selected.isEmpty) return;
    final updated = <String, SavedTransaction>{};
    for (final row in results.rows) {
      if (row case TransactionCardRow(:final transaction)
          when _selected.containsKey(transaction.hash)) {
        updated[transaction.hash] = transaction;
      }
    }
    _selected
      ..clear()
      ..addAll(updated);
  }

  @override
  Widget build(BuildContext context) {
    final results = _resultsFor(widget.filter);
    _refreshSelection(results);
    final selecting = _selected.isNotEmpty;
    final addState = widget.addState;
    if (addState != null && addState.value != _addState) {
      // Filters and refreshed transactions can clear selection during build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.addState == addState) addState.value = _addState;
      });
    }

    return PopScope(
      canPop:
          !widget.active ||
          (!selecting &&
              !_actingOnSelection &&
              widget.onBackFromDrilldown == null),
      onPopInvokedWithResult: widget.active ? _handleBack : null,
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
                  trailing: IconButton(
                    tooltip: 'Filter transactions',
                    isSelected: widget.filter.options.isActive,
                    icon: const Icon(Icons.filter_list),
                    selectedIcon: Icon(
                      Icons.filter_alt,
                      color: _busy
                          ? null
                          : Theme.of(context).colorScheme.primary,
                    ),
                    onPressed: _busy ? null : _openFilters,
                  ),
                ),
              ),
            ),
            Expanded(
              child: FloatingActions(
                centered: selecting,
                action: selecting
                    ? _selectionActions()
                    : widget.onAddTransaction == null
                    ? null
                    : AddTransactionButton(
                        onPressed: _busy || widget.storageError != null
                            ? null
                            : widget.onAddTransaction,
                      ),
                child: _list(results, selecting: selecting),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _savedFilter() {
    final options = [
      for (final saved in [null, ...widget.savedFilters])
        (
          label: saved?.name ?? noFilterLabel,
          selected: _isActiveFilter(saved),
          onSelected: () => _selectSavedFilter(saved),
        ),
    ];
    return FilterPill(
      icon: Icons.bookmark_outline,
      label:
          options.where((option) => option.selected).firstOrNull?.label ??
          customFilterLabel,
      tooltip: 'Choose saved filter',
      enabled: !_busy,
      singleLine: true,
      options: options,
    );
  }

  Widget _summaryCards(_TransactionResults results) {
    const gap = 10.0;
    const minCardWidth = 112.0;
    const minRowWidth = 3 * minCardWidth + 2 * gap;
    final creditColor = directionColor(context, TransactionDirection.credit);
    final debitColor = directionColor(context, TransactionDirection.debit);

    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          primary: false,
          child: SizedBox(
            width: constraints.maxWidth < minRowWidth
                ? minRowWidth
                : constraints.maxWidth,
            child: Row(
              children: [
                Expanded(
                  child: _SummaryCard(
                    label: 'Money in',
                    amount: results.moneyIn,
                    color: creditColor,
                  ),
                ),
                const SizedBox(width: gap),
                Expanded(
                  child: _SummaryCard(
                    label: 'Total Spends',
                    amount: results.spends,
                    color: debitColor,
                  ),
                ),
                const SizedBox(width: gap),
                Expanded(
                  child: _SummaryCard(
                    label: 'Net Flow',
                    amount: results.netFlow,
                    color: results.netFlowIsNegative ? debitColor : creditColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _list(_TransactionResults results, {required bool selecting}) {
    final hasAddButton =
        widget.onAddTransaction != null || widget.addState != null;
    final bottomClearance = selecting
        ? 96.0
        : hasAddButton
        ? 80.0
        : 16.0;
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
              Row(
                children: [
                  Expanded(
                    child: TransactionDateFilter(
                      filter: widget.filter,
                      now: _now,
                      enabled: !_busy,
                      onChanged: (period, dates) => _changeFilter(
                        widget.filter.withPeriod(period, dates),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: _savedFilter()),
                ],
              ),
              const SizedBox(height: 16),
              if (widget.storageError case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                )
              else ...[
                _summaryCards(results),
                const SizedBox(height: 18),
                if (results.rows.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 36),
                    child: Text(
                      !results.hasTransactionsInPeriod
                          ? 'No transactions for this period.'
                          : 'No transactions match your search or filter.',
                      textAlign: TextAlign.center,
                    ),
                  ),
              ],
            ],
          ),
        ),
        TransactionRows(
          rows: results.rows,
          dayRowIndices: results.dayRowIndices,
          headerBuilder: (_, row) => _TransactionDayHeader(row: row),
          cardBuilder: (_, transaction) => _TransactionCard(
            transaction: transaction,
            selected: selecting
                ? _selected.containsKey(transaction.hash)
                : null,
            onTap: _busy
                ? null
                : selecting
                ? () => _toggleSelection(transaction)
                : () => widget.onOpenTransaction(transaction),
            onLongPress: _busy || selecting
                ? null
                : () => _toggleSelection(transaction),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.paddingOf(context).bottom + bottomClearance,
          ),
        ),
      ],
    );
  }

  Widget _selectionActions() {
    final colors = Theme.of(context).colorScheme;
    return FloatingActionPill(
      children: [
        IconButton(
          tooltip: 'Cancel',
          onPressed: _busy ? null : () => _updateSelection(_selected.clear),
          icon: const Icon(Icons.close),
        ),
        IconButton(
          tooltip: 'Change category',
          onPressed: _busy
              ? null
              : () => _runSelectionAction(
                  () => _changeSelectedCategory(_selectedTransactions()),
                ),
          icon: const Icon(Icons.category_outlined),
        ),
        IconButton.filled(
          tooltip: 'Delete',
          style: IconButton.styleFrom(
            backgroundColor: colors.error,
            foregroundColor: colors.onError,
          ),
          onPressed: _busy
              ? null
              : () => _runSelectionAction(
                  () => widget.onDeleteTransactions(_selectedTransactions()),
                ),
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    );
  }
}

class TransactionDateFilter extends StatelessWidget {
  const TransactionDateFilter({
    super.key,
    required this.filter,
    required this.now,
    required this.onChanged,
    this.enabled = true,
    this.logPrefix = 'transactions',
    this.helpText = 'Transaction date range',
  });

  final TransactionFilter filter;
  final DateTime now;
  final void Function(TransactionPeriod, DateTimeRange?) onChanged;
  final bool enabled;
  final String logPrefix;
  final String helpText;

  void _changePeriod(TransactionPeriod period, [DateTimeRange? dates]) {
    onChanged(period, dates);
    AppLog.info('$logPrefix.date_filter_applied', {
      'period': period.name,
      'previousPeriod': filter.period.name,
    });
  }

  Future<void> _pickDateRange(BuildContext context) async {
    final fields = {'replacingRange': filter.dates != null};
    AppLog.debug('$logPrefix.date_range_opened', fields);
    try {
      final dates = await showDateRangePicker(
        context: context,
        firstDate: DateTime(1),
        lastDate: DateTime(9999, 12, 31),
        currentDate: now,
        initialDateRange: filter.dates,
        helpText: helpText,
        saveText: 'Apply',
        confirmText: 'Apply',
      );
      if (dates == null || !context.mounted) return;
      _changePeriod(TransactionPeriod.dateRange, dates);
    } catch (error, stack) {
      AppLog.error('$logPrefix.date_range_failed', error, stack, fields);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Couldn’t apply the date range. Try again.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return FilterPill(
      icon: Icons.calendar_month_outlined,
      label: filter.dates == null
          ? filter.period.label
          : formatInboxDateRange(context, filter.dates!),
      tooltip: 'Filter by date',
      enabled: enabled,
      options: [
        for (final period in TransactionPeriod.values)
          (
            label: period.label,
            selected: period == filter.period,
            onSelected: period == TransactionPeriod.dateRange
                ? () => _pickDateRange(context)
                : () => _changePeriod(period),
          ),
      ],
    );
  }
}

class FilterPill extends StatelessWidget {
  const FilterPill({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.enabled,
    required this.options,
    this.singleLine = false,
    this.outlined = true,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final bool enabled;
  final List<({String label, bool selected, VoidCallback onSelected})> options;
  final bool singleLine;
  final bool outlined;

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
        decoration: outlined
            ? ShapeDecoration(
                shape: StadiumBorder(side: BorderSide(color: colors.outline)),
              )
            : null,
        child: Row(
          children: [
            Icon(icon, size: 20, color: enabled ? colors.primary : foreground),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: singleLine ? 1 : null,
                overflow: singleLine ? TextOverflow.ellipsis : null,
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

class _TransactionDayHeader extends StatelessWidget {
  const _TransactionDayHeader({required this.row});

  final TransactionDayRow row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final debitTotal = row.debitTotal;
    final amount = debitTotal == null ? null : formatAmountMinor(debitTotal);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      header: true,
      child: ColoredBox(
        color: theme.scaffoldBackgroundColor,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  localizations.formatMediumDate(row.day),
                  style: theme.textTheme.titleSmall,
                ),
              ),
              if (amount != null) ...[
                const SizedBox(width: 12),
                Text(
                  amount,
                  semanticsLabel: 'Daily expenditure $amount',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: directionColor(context, TransactionDirection.debit),
                  ),
                ),
              ],
            ],
          ),
        ),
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
                color: directionColor(context, transaction.direction),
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
