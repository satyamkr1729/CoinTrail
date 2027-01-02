import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/semantics.dart'
    show OrdinalSortKey, SemanticsProperties;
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

  double shareOf(BigInt total) =>
      total == BigInt.zero ? 0 : amount.toDouble() / total.toDouble();
}

String _formatShare(double share) => '${(share * 100).toStringAsFixed(1)}%';

const _expenseColors = [
  (Color(0xff996000), Color(0xffffc65c)),
  (Color(0xff6336b3), Color(0xffb99cff)),
  (Color(0xff216c3b), Color(0xff6bd687)),
  (Color(0xffbc2944), Color(0xffff7891)),
  (Color(0xff007d70), Color(0xff59dace)),
  (Color(0xff734332), Color(0xffd8a583)),
  (Color(0xffa02179), Color(0xfff475cb)),
  (Color(0xff687500), Color(0xffccdb67)),
  (Color(0xff474650), Color(0xffb6b4bf)),
  (Color(0xffb94a13), Color(0xffffa679)),
  (Color(0xff5f274c), Color(0xffcf9ebd)),
  (Color(0xff446c52), Color(0xffa2c1ac)),
  (Color(0xff83192f), Color(0xffe05768)),
  (Color(0xff4f781e), Color(0xffa9d577)),
  (Color(0xff6f4e14), Color(0xffe1ae40)),
  (Color(0xff482678), Color(0xffd3a1f3)),
  (Color(0xff4d6262), Color(0xff98b4af)),
  (Color(0xffa14045), Color(0xfff29482)),
  (Color(0xff3f4f2f), Color(0xffbcca9f)),
  (Color(0xff864f35), Color(0xffe49b68)),
  (Color(0xff77245e), Color(0xffd885b8)),
  (Color(0xff786813), Color(0xfff2d57e)),
  (Color(0xff535338), Color(0xffaeac83)),
  (Color(0xff794a52), Color(0xffd7a49f)),
];

Color _expenseColor(int index, Brightness brightness) {
  final (light, dark) = _expenseColors[index % _expenseColors.length];
  return brightness == Brightness.dark ? dark : light;
}

typedef _ExpenseSlice = ({Object? key, int index, String label, double share});
typedef _SliceSelection = ({Object? key, GlobalKey anchor});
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
  static const _maximumPieDiameter = 164.0;

  var _dateFilter = const TransactionFilter();
  var _grouping = _ExpenseGrouping.category;
  var _showAll = false;
  var _reportedSummary = false;
  var _reportedPie = false;
  final _collapsedGroups = <Object?>{};
  _SummaryInput? _summaryInput;
  _ExpenseSummary? _summary;
  _ExpenseSummary? _pieSummary;
  List<_ExpenseSlice> _pieSlices = const [];
  _SliceSelection? _selection;
  ({_SliceSelection selection, ScrollPosition position})? _cardReveal;

  @override
  void didUpdateWidget(covariant AnalyticsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active && oldWidget.active) _cancelCardReveal();
  }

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
      _clearSelection();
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
      _clearSelection();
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
      _clearSelection();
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
      _pieSummary = null;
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

  List<_ExpenseSlice> _slicesFor(_ExpenseSummary summary, BigInt total) {
    if (_pieSummary == summary) return _pieSlices;
    _pieSummary = summary;
    final fields = {
      'period': _dateFilter.period.name,
      'grouping': _grouping.name,
      'groups': summary.groups.length,
      'maxPieDiameter': _maximumPieDiameter,
    };
    try {
      final slices = <_ExpenseSlice>[];
      if (total.isNegative) throw StateError('Negative expense total');
      if (total > BigInt.zero) {
        for (final (index, group) in summary.groups.indexed) {
          if (_collapsedGroups.contains(group.key) ||
              group.amount == BigInt.zero) {
            continue;
          }
          final share = group.shareOf(total);
          if (!share.isFinite || share <= 0 || share > 1) {
            throw StateError('Invalid expense share');
          }
          slices.add((
            key: group.key,
            index: index,
            label: group.label,
            share: share,
          ));
        }
      }
      final resultFields = {...fields, 'slices': slices.length};
      AppLog.debug('analytics.pie_recomputed', resultFields);
      if (!_reportedPie && slices.isNotEmpty) {
        AppLog.info('analytics.pie_ready', resultFields);
        _reportedPie = true;
      }
      return _pieSlices = slices;
    } catch (error, stack) {
      AppLog.error('analytics.pie_failed', error, stack, fields);
      return _pieSlices = const [];
    }
  }

  void _clearSelection() {
    _selection = null;
    _cancelCardReveal();
  }

  void _cancelCardReveal() {
    final reveal = _cardReveal;
    if (reveal == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_cardReveal != reveal) return;
      _cardReveal = null;
      final position = reveal.position;
      if (mounted && widget.scrollController.positions.contains(position)) {
        position.jumpTo(position.pixels);
      }
    });
  }

  void _selectSlice(_ExpenseSlice slice) {
    if (!widget.active || !_pieSlices.contains(slice)) return;
    final previous = _selection;
    final deselect = previous != null && previous.key == slice.key;
    final revealHidden = !_showAll && slice.index >= _initialGroupCount;
    final fields = {
      'period': _dateFilter.period.name,
      'grouping': _grouping.name,
      'slices': _pieSlices.length,
      'expandedList': revealHidden,
      'selected': !deselect,
    };
    AppLog.debug('analytics.pie_selection_requested', fields);
    final selection = deselect ? null : (key: slice.key, anchor: GlobalKey());
    setState(() {
      _clearSelection();
      _selection = selection;
      if (revealHidden) _showAll = true;
    });
    if (selection != null) unawaited(_revealCard(selection, fields));
  }

  Future<void> _revealCard(
    _SliceSelection selection,
    Map<String, Object> fields,
  ) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !widget.active || _selection != selection) return;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final revealFields = {...fields, 'bottomInset': bottomInset};
    try {
      final target = selection.anchor.currentContext?.findRenderObject();
      final controller = widget.scrollController;
      if (target == null || !target.attached || !controller.hasClients) {
        throw StateError('Expense card unavailable for scrolling');
      }

      final position = controller.position;
      final viewport = RenderAbstractViewport.of(target);
      final leading = viewport.getOffsetToReveal(target, 0).offset;
      final trailing =
          viewport.getOffsetToReveal(target, 1).offset + bottomInset;
      // Reveal between the pinned chart and the floating footer, or align at the top.
      final offset = position.pixels
          .clamp(math.min(trailing, leading), leading)
          .clamp(position.minScrollExtent, position.maxScrollExtent)
          .toDouble();
      if ((position.pixels - offset).abs() > 1) {
        AppLog.debug('analytics.pie_card_scroll_requested', revealFields);
        if (MediaQuery.disableAnimationsOf(context)) {
          position.jumpTo(offset);
        } else {
          _cardReveal = (selection: selection, position: position);
          await position.animateTo(
            offset,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          );
        }
      }
      if (mounted &&
          widget.active &&
          _selection == selection &&
          (position.pixels - offset).abs() <= 1) {
        AppLog.info('analytics.pie_card_revealed', revealFields);
      }
    } catch (error, stack) {
      AppLog.error(
        'analytics.pie_card_reveal_failed',
        error,
        stack,
        revealFields,
      );
    } finally {
      if (_cardReveal?.selection == selection) _cardReveal = null;
    }
  }

  Widget _groupCard(_ExpenseGroup group, BigInt total, Color color) {
    final collapsed = _collapsedGroups.contains(group.key);
    final selection = _selection;
    final selected = selection != null && selection.key == group.key;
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
          key: selected ? selection.anchor : null,
          group: group,
          total: total,
          color: color,
          selected: selected,
          dimmed: selection != null && !selected,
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
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final total = summary == null ? BigInt.zero : _totalAfterCollapse(summary);
    final slices = summary == null
        ? const <_ExpenseSlice>[]
        : _slicesFor(summary, total);
    final selection = _selection;
    final selected = selection == null
        ? null
        : slices.where((slice) => slice.key == selection.key).firstOrNull;
    if (selection != null && selected == null) _clearSelection();

    return LayoutBuilder(
      builder: (context, constraints) => CustomScrollView(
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
              ],
            ),
          ),
          PinnedHeaderSliver(
            child: ColoredBox(
              color: theme.scaffoldBackgroundColor,
              child: Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, slices.isEmpty ? 8 : 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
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
                    if (slices.isNotEmpty)
                      _ExpensePie(
                        slices: slices,
                        selected: selected,
                        onSliceTap: _selectSlice,
                        diameter: (constraints.maxHeight - bottomInset - 216)
                            .clamp(40.0, _maximumPieDiameter),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (summary != null && groupCount == 0)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 32, horizontal: 20),
                child: Text(
                  'No expenses for this period.',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          if (summary != null && visibleCount > 0)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverToBoxAdapter(
                child: Column(
                  children: [
                    for (var index = 0; index < visibleCount; index++)
                      _groupCard(
                        summary.groups[index],
                        total,
                        _expenseColor(index, theme.brightness),
                      ),
                  ],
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
          SliverToBoxAdapter(child: SizedBox(height: bottomInset + 20)),
        ],
      ),
    );
  }
}

class _ExpensePie extends StatelessWidget {
  const _ExpensePie({
    required this.slices,
    required this.selected,
    required this.onSliceTap,
    required this.diameter,
  });

  final List<_ExpenseSlice> slices;
  final _ExpenseSlice? selected;
  final ValueChanged<_ExpenseSlice> onSliceTap;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final painter = _ExpensePiePainter(
      slices: slices,
      selected: selected,
      onSliceTap: onSliceTap,
      brightness: Theme.of(context).brightness,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Center(
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          image: true,
          label: 'Expense breakdown',
          value: slices
              .map((slice) => '${slice.label}, ${_formatShare(slice.share)}')
              .join('; '),
          child: SizedBox.square(
            dimension: diameter,
            child: LayoutBuilder(
              builder: (context, constraints) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTapUp: (details) {
                  if (painter.sliceAt(
                        details.localPosition,
                        constraints.biggest,
                      )
                      case final slice?) {
                    onSliceTap(slice);
                  }
                },
                child: CustomPaint(
                  key: const ValueKey('analytics-expense-pie'),
                  painter: painter,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _fullTurn = 2 * math.pi;

class _ExpenseWedge {
  const _ExpenseWedge(this.slice, this.bounds, this.start, this.sweep);

  final _ExpenseSlice slice;
  final Rect bounds;
  final double start;
  final double sweep;

  bool contains(Offset point) {
    final offset = point - bounds.center;
    final radius = bounds.width / 2;
    final angle = (math.atan2(offset.dy, offset.dx) - start) % _fullTurn;
    return offset.distanceSquared <= radius * radius && angle < sweep;
  }

  Rect get semanticsBounds {
    if (sweep >= _fullTurn) return bounds;
    final path = Path()
      ..moveTo(bounds.center.dx, bounds.center.dy)
      ..arcTo(bounds, start, sweep, false)
      ..close();
    return path.getBounds();
  }
}

class _ExpensePiePainter extends CustomPainter {
  const _ExpensePiePainter({
    required this.slices,
    required this.selected,
    required this.onSliceTap,
    required this.brightness,
    required this.textDirection,
    required this.textScaler,
  });

  final List<_ExpenseSlice> slices;
  final _ExpenseSlice? selected;
  final ValueChanged<_ExpenseSlice> onSliceTap;
  final Brightness brightness;
  final TextDirection textDirection;
  final TextScaler textScaler;

  Iterable<_ExpenseWedge> _wedges(Size size) sync* {
    final center = size.center(Offset.zero);
    final inset = math.min(9.0, size.shortestSide * 0.08);
    final radius = size.shortestSide / 2 - inset;
    final bounds = Rect.fromCircle(center: center, radius: radius);
    var start = -math.pi / 2;
    _ExpenseWedge? detached;
    for (final slice in slices) {
      final sweep = _fullTurn * slice.share;
      if (slice == selected) {
        final middle = start + sweep / 2;
        final shift = Offset(math.cos(middle), math.sin(middle)) * inset;
        detached = _ExpenseWedge(slice, bounds.shift(shift), start, sweep);
      } else {
        yield _ExpenseWedge(slice, bounds, start, sweep);
      }
      start += sweep;
    }
    if (detached != null) yield detached;
  }

  _ExpenseSlice? sliceAt(Offset point, Size size) {
    for (final wedge in _wedges(size).toList().reversed) {
      if (wedge.contains(point)) return wedge.slice;
    }
    return null;
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (final wedge in _wedges(size))
          CustomPainterSemantics(
            key: ValueKey(wedge.slice.key),
            rect: wedge.semanticsBounds,
            properties: SemanticsProperties(
              label: '${wedge.slice.label}, ${_formatShare(wedge.slice.share)}',
              textDirection: textDirection,
              sortKey: OrdinalSortKey(wedge.slice.index.toDouble()),
              button: true,
              selected: wedge.slice == selected,
              onTap: () => onSliceTap(wedge.slice),
            ),
          ),
      ];

  @override
  void paint(Canvas canvas, Size size) {
    const fontSize = 12.0;
    for (final wedge in _wedges(size)) {
      final color = _expenseColor(wedge.slice.index, brightness);
      final sweep = wedge.sweep;
      canvas.drawArc(
        wedge.bounds,
        wedge.start,
        sweep,
        true,
        Paint()..color = color,
      );
      final radius = wedge.bounds.width / 2;
      final labelRadius = slices.length == 1 ? 0.0 : radius * 0.56;

      final maxLabelRadius = slices.length == 1
          ? radius
          : math.min(
              radius - labelRadius,
              labelRadius * math.sin(math.min(sweep, math.pi) / 2),
            );
      if (maxLabelRadius < textScaler.scale(fontSize)) continue;
      final label = TextPainter(
        text: TextSpan(
          text: _formatShare(wedge.slice.share),
          style: TextStyle(
            color: color.computeLuminance() > 0.179
                ? Colors.black
                : Colors.white,
            fontSize: fontSize,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout();
      // Fit the label's bounding circle inside its slice with a small inset.
      final labelSize = Offset(label.width / 2, label.height / 2);
      if (labelSize.distance + 2 <= maxLabelRadius) {
        final middle = wedge.start + sweep / 2;
        final anchor =
            wedge.bounds.center +
            Offset(math.cos(middle), math.sin(middle)) * labelRadius;
        label.paint(canvas, anchor - labelSize);
      }
      label.dispose();
    }
  }

  @override
  bool shouldRepaint(_ExpensePiePainter oldDelegate) =>
      slices != oldDelegate.slices ||
      selected != oldDelegate.selected ||
      brightness != oldDelegate.brightness ||
      textDirection != oldDelegate.textDirection ||
      textScaler != oldDelegate.textScaler;

  @override
  bool shouldRebuildSemantics(_ExpensePiePainter oldDelegate) =>
      shouldRepaint(oldDelegate) || onSliceTap != oldDelegate.onSliceTap;
}

class _ExpenseGroupCard extends StatelessWidget {
  const _ExpenseGroupCard({
    super.key,
    required this.group,
    required this.total,
    required this.color,
    required this.selected,
    required this.dimmed,
    required this.collapsed,
    required this.onTap,
    required this.marker,
  });

  final _ExpenseGroup group;
  final BigInt total;
  final Color color;
  final bool selected;
  final bool dimmed;
  final bool collapsed;
  final VoidCallback onTap;
  final Widget marker;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final surface = colors.surfaceContainerLow;
    final dark = theme.brightness == Brightness.dark;
    final base = dimmed
        ? dark
              ? colors.surface
              : Color.alphaBlend(
                  colors.onSurface.withValues(alpha: 0.1),
                  surface,
                )
        : surface;
    final tint = selected ? (dark ? 0.24 : 0.16) : (dimmed ? 0.05 : 0.12);
    final background = Color.alphaBlend(color.withValues(alpha: tint), base);
    final title = Text(group.label, style: theme.textTheme.titleSmall);
    if (collapsed) {
      return _ExpenseCard(
        color: background,
        leftAction: marker,
        onTap: onTap,
        children: [title],
      );
    }
    final icon = switch (group.key) {
      TransactionCategory category => CategoryIcon(category, size: 32),
      PaymentMode mode => Icon(paymentModeIcon(mode), size: 32),
      _ => null,
    };
    final share = group.shareOf(total);
    return _ExpenseCard(
      color: background,
      borderColor: selected ? color : null,
      leading: icon == null
          ? null
          : DecoratedBox(
              decoration: BoxDecoration(color: surface, shape: BoxShape.circle),
              child: Padding(padding: const EdgeInsets.all(6), child: icon),
            ),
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
              child: Text(
                _formatShare(share),
                style: theme.textTheme.labelLarge,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ExcludeSemantics(
          child: LinearProgressIndicator(
            value: share,
            color: color,
            backgroundColor: Color.alphaBlend(
              color.withValues(alpha: 0.23),
              surface,
            ),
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
    this.color,
    this.borderColor,
    this.leading,
    this.leftAction,
    this.rightAction,
    this.onTap,
  });

  final List<Widget> children;
  final Color? color;
  final Color? borderColor;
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
      color: color ?? colors.surfaceContainerLow,
      margin: EdgeInsets.zero,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: borderColor ?? colors.outlineVariant),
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
