import 'dart:async';

import 'package:cointrail/category_icon.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/saved_filters.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/transaction_details_page.dart';
import 'package:cointrail/transaction_filter_options.dart';
import 'package:cointrail/transactions_view.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _now = DateTime(2026, 1, 15);

SavedTransaction _transaction(
  String merchant,
  DateTime date,
  int amountMinor, {
  TransactionDirection direction = TransactionDirection.debit,
  TransactionCategory category = TransactionCategory.others,
  PaymentMode paymentMode = PaymentMode.others,
  String description = '',
}) => SavedTransaction(
  hash: merchant,
  subject: 'Receipt',
  sender: 'bank@example.test',
  ruleName: 'Bank transfers',
  values: RuleValues(amountMinor: amountMinor, merchant: merchant),
  date: date.toUtc(),
  direction: direction,
  category: category,
  paymentMode: paymentMode,
  description: description,
);

Future<void> _pumpView(
  WidgetTester tester,
  List<SavedTransaction> transactions, {
  TransactionFilter filter = const TransactionFilter(),
  List<SavedFilter> savedFilters = const [],
  ValueChanged<TransactionFilter>? onFilterChanged,
  Size size = const Size(800, 600),
  Brightness brightness = Brightness.light,
  VoidCallback? onAdd,
  ValueChanged<SavedTransaction>? onOpen,
  Future<bool> Function(List<SavedTransaction>)? onDelete,
  Future<bool> Function(List<SavedTransaction>, TransactionCategory)?
  onChangeCategories,
  VoidCallback? onConnectMailbox,
  bool busy = false,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => TransactionsView(
            transactions: transactions,
            filter: filter,
            savedFilters: savedFilters,
            onFilterChanged: (value) {
              onFilterChanged?.call(value);
              setState(() => filter = value);
            },
            onAddTransaction: onAdd ?? () {},
            onOpenTransaction: onOpen ?? (_) {},
            onDeleteTransactions: onDelete ?? (_) async => false,
            onChangeTransactionCategories:
                onChangeCategories ?? (_, _) async => false,
            onConnectMailbox: onConnectMailbox,
            busy: busy,
            now: _now,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String tooltip, String option) async {
  await tester.tap(find.byTooltip(tooltip));
  await tester.pumpAndSettle();
  final item = find.widgetWithText(CheckedPopupMenuItem<void>, option);
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
}

final _groceries = SavedFilter(
  id: 'id-1',
  name: 'Groceries',
  options: TransactionFilterOptions.selected(
    direction: TransactionDirection.debit,
    categories: {TransactionCategory.groceries},
    paymentModes: {PaymentMode.upi},
  ),
);
final _income = SavedFilter(
  id: 'id-2',
  name: 'Income',
  options: TransactionFilterOptions.selected(
    direction: TransactionDirection.credit,
  ),
);

Finder _pill(String tooltip) => find.descendant(
  of: find.byTooltip(tooltip),
  matching: find.byWidgetPredicate(
    (widget) => widget is Container && widget.decoration != null,
  ),
);

final _datePill = _pill('Filter by date');
final _savedFilterPill = _pill('Choose saved filter');
final _menuItems = find.byType(CheckedPopupMenuItem<void>);

void _expectSavedFilter(WidgetTester tester, String label) => expect(
  tester
      .widget<Text>(
        find.descendant(of: _savedFilterPill, matching: find.byType(Text)),
      )
      .data,
  label,
);

Future<void> _expectSavedFilterMenu(
  WidgetTester tester,
  List<(String, bool)> options,
) async {
  await _tap(tester, _savedFilterPill);
  expect(
    tester
        .widgetList<CheckedPopupMenuItem<void>>(_menuItems)
        .map((item) => ((item.child! as Text).data, item.checked)),
    options,
  );
  await _goBack(tester);
}

final _openFilters = find.byTooltip('Filter transactions');
final _clearFilters = find.byTooltip('Clear filters');
final _applyFilters = find.byTooltip('Apply filters');

Finder _iconButton(Finder tooltip) =>
    find.ancestor(of: tooltip, matching: find.byType(IconButton)).first;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _chooseDirection(WidgetTester tester, String direction) async {
  await _tap(tester, _openFilters);
  await _tap(tester, find.widgetWithText(ChoiceChip, direction).first);
  await _tap(tester, _applyFilters);
}

Future<void> _enterDateRange(
  WidgetTester tester,
  String start,
  String end, {
  required String action,
}) async {
  await _choose(tester, 'Filter by date', 'Date range');
  await tester.tap(find.byTooltip('Switch to input'));
  await tester.pumpAndSettle();
  final fields = find.descendant(
    of: find.byType(DateRangePickerDialog),
    matching: find.byType(TextField),
  );
  await tester.enterText(fields.first, start);
  await tester.enterText(fields.last, end);
  await tester.tap(find.text(action));
  await tester.pumpAndSettle();
}

Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.pumpAndSettle();
}

ScrollPosition _scrollPosition(
  WidgetTester tester, {
  Axis axis = Axis.vertical,
}) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              axisDirectionToAxis(widget.axisDirection) == axis,
        ),
      ),
    )
    .position;

Finder _dayRow(String date) =>
    find.ancestor(of: find.text(date), matching: find.byType(ColoredBox)).first;

/// Checks the row's geometry, semantics and the pixels already on screen, so a
/// row that moved without repainting fails.
Future<void> _expectDayRow(WidgetTester tester, String date, Rect rect) async {
  final row = _dayRow(date);
  expect(tester.getRect(row), rectMoreOrLessEquals(rect));

  final text = find.text(date);
  SemanticsNode? node = tester.getSemantics(text);
  var bounds = node.rect;
  while (node != null) {
    bounds = MatrixUtils.transformRect(
      node.transform ?? Matrix4.identity(),
      bounds,
    );
    node = node.parent;
  }
  final viewport = tester.getRect(find.byType(CustomScrollView));
  expect(
    bounds,
    rectMoreOrLessEquals(tester.getRect(text).intersect(viewport)),
  );

  final screen = tester.renderObject<RenderRepaintBoundary>(
    find.byType(RepaintBoundary).first,
  );
  final (width, pixels) = (await tester.runAsync(() async {
    final image = await screen.toImage();
    final data = (await image.toByteData())!;
    image.dispose();
    return (image.width, data);
  }))!;
  Color pixel(Offset point) {
    final offset = 4 * (point.dy.floor() * width + point.dx.floor());
    return Color.fromARGB(
      pixels.getUint8(offset + 3),
      pixels.getUint8(offset),
      pixels.getUint8(offset + 1),
      pixels.getUint8(offset + 2),
    );
  }

  final background = Theme.of(tester.element(row)).scaffoldBackgroundColor;
  for (final x in [rect.left + 1, rect.center.dx, rect.right - 1]) {
    expect(pixel(Offset(x, rect.center.dy)), isSameColorAs(background));
  }
  expect(
    pixel(tester.getRect(text).centerLeft + const Offset(5, 0)),
    isNot(isSameColorAs(background)),
  );
}

Future<void> _goBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

List<String> _recordAppExits(WidgetTester tester) {
  final exits = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'SystemNavigator.pop') exits.add(call.method);
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return exits;
}

Finder _summaryAmount(String label) => find
    .descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Card)),
      matching: find.byType(Text),
    )
    .last;

void _expectSummary(
  WidgetTester tester, {
  required String moneyIn,
  required String spends,
}) {
  expect(tester.widget<Text>(_summaryAmount('Money in')).data, moneyIn);
  expect(tester.widget<Text>(_summaryAmount('Total Spends')).data, spends);
}

Finder _dayTotal([String amount = '']) => find.byWidgetPredicate(
  (widget) =>
      widget is Text &&
      (widget.semanticsLabel?.startsWith('Daily expenditure $amount') ?? false),
);

Finder _amount(String hash, String amount) => find.descendant(
  of: find.byKey(ValueKey(hash)),
  matching: find.text(amount),
);

final _cancelSelection = find.byTooltip('Cancel');
final _changeSelectionCategory = find.byTooltip('Change category');
final _deleteSelection = find.byTooltip('Delete');
final _selectionPill = find.ancestor(
  of: _cancelSelection,
  matching: find.byWidgetPredicate(
    (widget) => widget is Material && widget.elevation > 0,
  ),
);
final _selectionButtons = find.descendant(
  of: _selectionPill,
  matching: find.byType(IconButton),
);

Finder _categoryOption(String label) => find.descendant(
  of: find.byType(BottomSheet),
  matching: find.widgetWithText(ListTile, label),
);

void main() {
  testWidgets('Groups transactions by local day and totals only debits', (
    tester,
  ) async {
    final newerDay = DateTime(2026, 1, 12);
    const refundMerchantName =
        'Independent books and stationery shop with a lengthy merchant name';
    await _pumpView(tester, [
      _transaction('Books', newerDay.add(const Duration(minutes: 15)), 10),
      _transaction('Lunch', newerDay.add(const Duration(hours: 15)), 20),
      _transaction(
        refundMerchantName,
        newerDay.add(const Duration(hours: 23, minutes: 45)),
        100,
        direction: TransactionDirection.credit,
        category: TransactionCategory.refunds,
        description: 'Returned books',
      ),
      _transaction('Market', DateTime(2026, 1, 11), 155),
      _transaction('Past receipt', DateTime(2025, 12, 31), 57),
    ]);

    expect(
      tester.getTopLeft(find.text('Mon, Jan 12')).dy,
      lessThan(tester.getTopLeft(find.text('Sun, Jan 11')).dy),
    );
    expect(
      tester.getTopLeft(find.text('Returned books')).dy,
      lessThan(tester.getTopLeft(find.text('Lunch')).dy),
    );
    expect(_dayTotal('0.30'), findsOneWidget);
    expect(_dayTotal('1.55'), findsOneWidget);
    _expectSummary(tester, moneyIn: '1.00', spends: '1.85');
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
      matching: find.text('Independen…'),
    );
    final refundCategory = find.descendant(
      of: refundCard,
      matching: find.text('Refunds'),
    );
    final refundTime = find.descendant(
      of: refundCard,
      matching: find.text('11:45 PM'),
    );
    expect(
      tester.getTopLeft(refundMerchant).dx,
      lessThan(tester.getTopLeft(refundCategory).dx),
    );
    expect(
      tester.getTopLeft(refundCategory).dx,
      lessThan(tester.getTopLeft(refundTime).dx),
    );
    expect(
      find.descendant(of: refundCard, matching: find.text(' · ')),
      findsNWidgets(2),
    );
    expect(
      find.descendant(of: lunchCard, matching: find.text('Lunch')),
      findsOneWidget,
    );
    final lunchCategory = find.descendant(
      of: lunchCard,
      matching: find.text('Others'),
    );
    final lunchTime = find.descendant(
      of: lunchCard,
      matching: find.text('3:00 PM'),
    );
    expect(
      tester.getTopLeft(lunchCategory).dx,
      lessThan(tester.getTopLeft(lunchTime).dx),
    );
    expect(
      find.descendant(of: lunchCard, matching: find.text(' · ')),
      findsOneWidget,
    );
    expect(find.textContaining('Bank transfers'), findsNothing);
    expect(find.textContaining('bank@example.test'), findsNothing);
    expect(find.text('Past receipt'), findsNothing);
  });

  testWidgets('Shortens merchants over 10 characters below a description', (
    tester,
  ) async {
    await _pumpView(tester, [
      _transaction('Ten Chars!', _now, 100, description: 'Exact fit'),
      _transaction('Starbucks Coffee', _now, 200, description: 'Latte'),
      _transaction('Neighbourhood Grocer', _now, 300),
    ]);
    expect(find.text('Ten Chars!'), findsOneWidget);
    expect(find.text('Starbucks…'), findsOneWidget);
    expect(find.text('Neighbourhood Grocer'), findsOneWidget);
  });

  testWidgets('Shows and searches the unavailable merchant label', (
    tester,
  ) async {
    final transaction = _transaction('NA', _now, 100);
    await _pumpView(tester, [transaction]);
    final title = tester.widget<ListTile>(find.byType(ListTile)).title as Text;
    expect(title.data, 'Not Available');

    await _pumpView(tester, [
      transaction.copyWith(description: 'Parking'),
      _transaction('Grocer', _now, 200),
    ]);
    expect(find.text('Not Available'), findsOneWidget);
    expect(find.text('Not Availa…'), findsNothing);
    for (final query in ['not available', 'na']) {
      await _search(tester, query);
      expect(find.text('Parking'), findsOneWidget);
      expect(find.text('Grocer'), findsNothing);
    }
  });

  testWidgets('Uses a medium weight only for the card title line', (
    tester,
  ) async {
    await _pumpView(tester, [
      _transaction('Cafe', _now, 100, description: 'Latte'),
      _transaction(
        'Grocer',
        _now,
        200,
        category: TransactionCategory.groceries,
      ),
    ]);
    FontWeight? weight(String text) => tester
        .widget<RichText>(
          find.descendant(of: find.text(text), matching: find.byType(RichText)),
        )
        .text
        .style
        ?.fontWeight;
    expect(weight('Latte'), FontWeight.w500);
    expect(weight('Grocer'), FontWeight.w500);
    expect(weight('Cafe'), FontWeight.w400);
    expect(weight('Others'), FontWeight.w400);
    expect(weight('1.00'), FontWeight.w700);
  });

  testWidgets('Filters by month and year across a January boundary', (
    tester,
  ) async {
    await _pumpView(tester, [
      _transaction('This month', DateTime(2026, 1, 1), 100),
      _transaction('Later this year', DateTime(2026, 3, 1), 200),
      _transaction('December end', DateTime(2025, 12, 31, 23, 59), 300),
      _transaction('December start', DateTime(2025, 12, 1), 400),
      _transaction('November', DateTime(2025, 11, 30, 23, 59), 500),
      _transaction('Year-old December', DateTime(2024, 12, 15), 600),
    ]);
    expect(find.text('Current month'), findsOneWidget);
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text('This month'), findsOneWidget);
    _expectSummary(tester, moneyIn: '0.00', spends: '1.00');
    expect(tester.widget<Text>(_summaryAmount('Net Flow')).data, '1.00');

    await _choose(tester, 'Filter by date', 'Last month');
    expect(find.text('Last month'), findsOneWidget);
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('December end'), findsOneWidget);
    expect(find.text('December start'), findsOneWidget);
    _expectSummary(tester, moneyIn: '0.00', spends: '7.00');
    expect(tester.widget<Text>(_summaryAmount('Net Flow')).data, '7.00');

    await _choose(tester, 'Filter by date', 'Current year');
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('This month'), findsOneWidget);
    expect(find.text('Later this year'), findsOneWidget);
    _expectSummary(tester, moneyIn: '0.00', spends: '3.00');
  });

  testWidgets('Shows an empty current month instead of an older one', (
    tester,
  ) async {
    await _pumpView(tester, [
      _transaction('Past receipt', DateTime(2025, 12, 31), 57),
    ]);
    expect(find.text('Current month'), findsOneWidget);
    expect(find.text('No transactions for this period.'), findsOneWidget);
    expect(find.text('Past receipt'), findsNothing);
    _expectSummary(tester, moneyIn: '0.00', spends: '0.00');
  });

  testWidgets('Applies an inclusive date range and keeps it when cancelled', (
    tester,
  ) async {
    await _pumpView(tester, [
      _transaction('Before', DateTime(2026, 1, 4, 23, 59), 100),
      _transaction('First', DateTime(2026, 1, 5), 200),
      _transaction('Last', DateTime(2026, 1, 7, 23, 59), 300),
      _transaction('After', DateTime(2026, 1, 8), 400),
    ]);
    await _enterDateRange(tester, '01/05/2026', '01/07/2026', action: 'Cancel');
    expect(find.text('Current month'), findsOneWidget);
    expect(find.text('After'), findsOneWidget);

    await _enterDateRange(tester, '01/05/2026', '01/07/2026', action: 'Apply');
    void expectRange() {
      expect(find.text('Jan 5, 2026 – Jan 7, 2026'), findsOneWidget);
      expect(find.byType(ListTile), findsNWidgets(2));
      expect(find.text('First'), findsOneWidget);
      expect(find.text('Last'), findsOneWidget);
      _expectSummary(tester, moneyIn: '0.00', spends: '5.00');
    }

    expectRange();
    await _enterDateRange(tester, '01/01/2026', '01/31/2026', action: 'Cancel');
    expectRange();
  });

  testWidgets('Search and direction filter the rows and summary together', (
    tester,
  ) async {
    await _pumpView(tester, [
      _transaction(
        'Corner Bakery',
        DateTime(2026, 1, 12),
        250,
        description: 'Birthday cake',
      ),
      _transaction('Grocer', DateTime(2026, 1, 12), 400),
      _transaction(
        'Employer',
        DateTime(2026, 1, 11),
        9000,
        direction: TransactionDirection.credit,
      ),
    ]);
    void expectListed(
      Set<String> hashes,
      String moneyIn,
      String spends,
      String netFlow,
    ) {
      expect(
        tester
            .widgetList<ListTile>(find.byType(ListTile))
            .map((tile) => (tile.key! as ValueKey<String>).value)
            .toSet(),
        hashes,
      );
      _expectSummary(tester, moneyIn: moneyIn, spends: spends);
      expect(tester.widget<Text>(_summaryAmount('Net Flow')).data, netFlow);
    }

    expectListed(
      {'Corner Bakery', 'Grocer', 'Employer'},
      '90.00',
      '6.50',
      '83.50',
    );
    await _search(tester, 'bAKERY');
    expectListed({'Corner Bakery'}, '0.00', '2.50', '2.50');
    expect(_dayTotal('2.50'), findsOneWidget);
    await _search(tester, 'birthday CAKE');
    expectListed({'Corner Bakery'}, '0.00', '2.50', '2.50');

    await _chooseDirection(tester, 'Credit');
    expectListed({}, '0.00', '0.00', '0.00');
    expect(
      find.text('No transactions match your search or filter.'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Clear transaction search'));
    await tester.pumpAndSettle();
    expectListed({'Employer'}, '90.00', '0.00', '90.00');
    await _chooseDirection(tester, 'Debit');
    expectListed({'Corner Bakery', 'Grocer'}, '0.00', '6.50', '6.50');
    await _chooseDirection(tester, 'All');
    expectListed(
      {'Corner Bakery', 'Grocer', 'Employer'},
      '90.00',
      '6.50',
      '83.50',
    );
  });

  testWidgets('Applies combined filters and immediately clears sheet groups', (
    tester,
  ) async {
    final priorMonth = DateTime(2025, 12, 15);
    await _pumpView(tester, [
      _transaction(
        'Market UPI',
        priorMonth,
        200,
        category: TransactionCategory.groceries,
        paymentMode: PaymentMode.upi,
      ),
      _transaction(
        'Market Cash',
        priorMonth,
        300,
        category: TransactionCategory.groceries,
        paymentMode: PaymentMode.cash,
      ),
      _transaction(
        'Market Wallet',
        priorMonth,
        400,
        category: TransactionCategory.groceries,
        paymentMode: PaymentMode.wallet,
      ),
      _transaction(
        'Market Dinner',
        priorMonth,
        500,
        category: TransactionCategory.foodAndDining,
        paymentMode: PaymentMode.cash,
      ),
      _transaction(
        'Market Refund',
        priorMonth,
        8000,
        direction: TransactionDirection.credit,
        category: TransactionCategory.refunds,
        paymentMode: PaymentMode.upi,
      ),
      _transaction(
        'Bakery',
        priorMonth,
        900,
        category: TransactionCategory.groceries,
        paymentMode: PaymentMode.upi,
      ),
      _transaction('Market Today', _now, 700),
    ]);
    await _choose(tester, 'Filter by date', 'Last month');
    await _search(tester, 'market');
    _expectSummary(tester, moneyIn: '80.00', spends: '14.00');

    await _tap(tester, _openFilters);
    expect(
      tester.widget<IconButton>(_iconButton(_clearFilters)).onPressed,
      isNull,
    );
    await _tap(tester, find.widgetWithText(ChoiceChip, 'Debit'));
    expect(
      tester.widget<IconButton>(_iconButton(_clearFilters)).onPressed,
      isNotNull,
    );
    await _tap(tester, find.widgetWithText(ChoiceChip, 'Specific Categories'));
    await _tap(tester, find.byTooltip('Reset categories'));
    await _tap(tester, find.widgetWithText(CheckboxListTile, 'Groceries'));
    await _tap(tester, find.text('Done'));
    final upi = find.widgetWithText(FilterChip, 'UPI');
    await tester.ensureVisible(upi);
    await tester.pumpAndSettle();
    await _tap(tester, upi);
    final cash = find.widgetWithText(FilterChip, 'Cash');
    await tester.ensureVisible(cash);
    await tester.pumpAndSettle();
    await _tap(tester, cash);
    _expectSummary(tester, moneyIn: '80.00', spends: '14.00');
    await _tap(tester, _applyFilters);

    void expectFiltered() {
      expect(find.byKey(const ValueKey('Market UPI')), findsOneWidget);
      expect(find.byKey(const ValueKey('Market Cash')), findsOneWidget);
      expect(find.byType(ListTile), findsNWidgets(2));
      expect(_dayTotal('5.00'), findsOneWidget);
      _expectSummary(tester, moneyIn: '0.00', spends: '5.00');
    }

    expectFiltered();
    await _tap(tester, _openFilters);
    await _tap(tester, find.widgetWithText(ChoiceChip, 'Credit'));
    _expectSummary(tester, moneyIn: '0.00', spends: '5.00');
    await _goBack(tester);
    expectFiltered();

    await _tap(tester, _openFilters);
    await _tap(tester, _clearFilters);
    expect(_applyFilters, findsNothing);
    _expectSummary(tester, moneyIn: '80.00', spends: '14.00');
    expect(find.byKey(const ValueKey('Bakery')), findsNothing);
    expect(find.byKey(const ValueKey('Market Today')), findsNothing);
    expect(find.text('Last month'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'market',
    );
    await _tap(tester, _openFilters);
    expect(
      tester.widget<IconButton>(_iconButton(_clearFilters)).onPressed,
      isNull,
    );
  });

  testWidgets('Stages category selections and guards an empty category set', (
    tester,
  ) async {
    await _pumpView(tester, [], size: const Size(320, 640));
    await _tap(tester, _openFilters);
    final specific = find.widgetWithText(ChoiceChip, 'Specific Categories');
    final groceries = find.widgetWithText(CheckboxListTile, 'Groceries');
    final daily = find.widgetWithText(CheckboxListTile, 'Daily Consumables');
    await _tap(tester, specific);
    expect(tester.widget<CheckboxListTile>(groceries).value, isTrue);
    expect(tester.widget<CheckboxListTile>(daily).value, isTrue);
    await _tap(tester, find.byTooltip('Reset categories'));
    expect(tester.widget<CheckboxListTile>(groceries).value, isFalse);
    final done = find.ancestor(
      of: find.text('Done'),
      matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
    );
    expect(tester.widget<ButtonStyleButton>(done).onPressed, isNull);
    await _tap(tester, groceries);
    await _tap(tester, find.text('Done'));
    expect(
      tester.widget<IconButton>(_iconButton(_clearFilters)).onPressed,
      isNotNull,
    );
    await _tap(tester, _applyFilters);

    await _tap(tester, _openFilters);
    await _tap(tester, specific);
    expect(tester.widget<CheckboxListTile>(groceries).value, isTrue);
    expect(tester.widget<CheckboxListTile>(daily).value, isFalse);
    await _tap(tester, daily);
    await _goBack(tester);
    await _tap(tester, specific);
    expect(tester.widget<CheckboxListTile>(daily).value, isFalse);
    await _tap(tester, find.text('Done'));
    await _tap(tester, _clearFilters);
    expect(_applyFilters, findsNothing);
    await _tap(tester, _openFilters);
    await _tap(tester, specific);
    expect(tester.widget<CheckboxListTile>(groceries).value, isTrue);
    expect(tester.widget<CheckboxListTile>(daily).value, isTrue);
  });

  testWidgets('Keeps both filter actions in a floating pill above scrolling', (
    tester,
  ) async {
    await _pumpView(tester, [], size: const Size(320, 420));
    tester.view.padding = const FakeViewPadding(bottom: 24);
    await tester.pumpAndSettle();
    await _tap(tester, _openFilters);
    final pill = find
        .ancestor(
          of: _applyFilters,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Material &&
                widget.shape is StadiumBorder &&
                widget.elevation > 0,
          ),
        )
        .first;
    final initial = tester.getRect(pill);
    expect(initial.center.dx, 160);
    expect(initial.bottom, lessThanOrEqualTo(396));
    expect(find.descendant(of: pill, matching: _clearFilters), findsOneWidget);
    for (final action in [_clearFilters, _applyFilters]) {
      final size = tester.getSize(_iconButton(action));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    }

    final lastMode = find.widgetWithText(FilterChip, 'Others');
    await tester.ensureVisible(lastMode);
    await tester.pumpAndSettle();
    expect(tester.getRect(lastMode).bottom, lessThan(initial.top));
    expect(tester.getRect(pill), initial);
    await _tap(tester, lastMode);
    expect(
      tester.widget<IconButton>(_iconButton(_clearFilters)).onPressed,
      isNotNull,
    );
    await _tap(tester, lastMode);
    expect(
      tester.widget<IconButton>(_iconButton(_clearFilters)).onPressed,
      isNull,
    );
    await _tap(tester, lastMode);
    await _tap(tester, _clearFilters);
    expect(_applyFilters, findsNothing);
    _expectSummary(tester, moneyIn: '0.00', spends: '0.00');
  });

  testWidgets(
    'Includes edited transactions that now match the applied filter',
    (tester) async {
      final transaction = _transaction('Bakery', _now, 100);
      final filter = TransactionFilter(
        options: TransactionFilterOptions.selected(
          paymentModes: {PaymentMode.upi},
        ),
      );
      await _pumpView(tester, [transaction], filter: filter);
      expect(find.byKey(const ValueKey('Bakery')), findsNothing);
      _expectSummary(tester, moneyIn: '0.00', spends: '0.00');

      await _pumpView(tester, [
        transaction.copyWith(paymentMode: PaymentMode.upi),
      ], filter: filter);
      expect(find.byKey(const ValueKey('Bakery')), findsOneWidget);
      _expectSummary(tester, moneyIn: '0.00', spends: '1.00');
    },
  );

  for (final (brightness, debit, credit) in const [
    (Brightness.light, Color(0xffb3261e), Color(0xff1b5e20)),
    (Brightness.dark, Color(0xffffb4ab), Color(0xff8cd98e)),
  ]) {
    testWidgets('Colors amounts by direction in ${brightness.name} mode', (
      tester,
    ) async {
      await _pumpView(tester, [
        _transaction('Books', DateTime(2026, 1, 12), 1),
        _transaction('Lunch', DateTime(2026, 1, 12), 29),
        _transaction(
          'Refund',
          DateTime(2026, 1, 12),
          40,
          direction: TransactionDirection.credit,
        ),
        _transaction(
          'Salary',
          DateTime(2026, 1, 11),
          100,
          direction: TransactionDirection.credit,
        ),
      ], brightness: brightness);
      TextStyle style(Finder finder) => tester.widget<Text>(finder).style!;

      expect(style(_amount('Books', '0.01')).color, debit);
      expect(style(_amount('Books', '0.01')).fontSize, 16);
      expect(style(_amount('Salary', '1.00')).color, credit);
      expect(style(_amount('Salary', '1.00')).fontSize, 16);
      expect(style(_summaryAmount('Money in')).color, credit);
      expect(style(_summaryAmount('Total Spends')).color, debit);
      final netFlow = _summaryAmount('Net Flow');
      expect(tester.widget<Text>(netFlow).data, '1.10');
      expect(style(netFlow).color, credit);

      expect(find.text('Sun, Jan 11'), findsOneWidget);
      expect(_dayTotal(), findsOneWidget);
      expect(tester.widget<Text>(_dayTotal()).data, '0.30');
      expect(style(_dayTotal()).color, debit);
      expect(
        tester.getCenter(_dayTotal()).dy,
        closeTo(tester.getCenter(find.text('Mon, Jan 12')).dy, 1),
      );
      expect(
        tester.getTopRight(_dayTotal()).dx,
        closeTo(tester.getTopRight(find.byKey(const ValueKey('Books'))).dx, 4),
      );

      await _search(tester, 'Books');
      expect(tester.widget<Text>(netFlow).data, '0.01');
      expect(style(netFlow).color, debit);

      await _search(tester, 'No matching transactions');
      expect(tester.widget<Text>(netFlow).data, '0.00');
      expect(style(netFlow).color, credit);
    });
  }

  testWidgets('Selects rows for bulk deletion and keeps failed selections', (
    tester,
  ) async {
    final transactions = [
      _transaction('Bakery', _now, 100),
      _transaction('Grocer', _now, 200),
      _transaction('Market', DateTime(2025, 12, 31), 300),
    ];
    final opened = <String>[];
    final attempts = <Set<String>>[];
    var deletion = Completer<bool>();
    await _pumpView(
      tester,
      transactions,
      onOpen: (transaction) => opened.add(transaction.hash),
      onDelete: (selection) async {
        final hashes = selection.map((item) => item.hash).toSet();
        attempts.add(hashes);
        if (!await deletion.future) return false;
        transactions.removeWhere((item) => hashes.contains(item.hash));
        return true;
      },
    );
    List<bool?> checked() => tester
        .widgetList<Checkbox>(find.byType(Checkbox))
        .map((checkbox) => checkbox.value)
        .toList();
    void expectNoSelection() {
      expect(find.byType(Checkbox), findsNothing);
      expect(
        find.byType(CategoryIcon),
        findsNWidgets(find.byType(ListTile).evaluate().length),
      );
      expect(_selectionPill, findsNothing);
    }

    await tester.tap(find.text('Bakery'));
    expect(opened, ['Bakery']);
    expectNoSelection();
    expect(find.text('Select'), findsNothing);

    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();
    expect(checked(), unorderedEquals([true, false]));
    expect(find.byType(CategoryIcon), findsNothing);
    expect(_cancelSelection, findsOneWidget);
    expect(_changeSelectionCategory, findsOneWidget);
    expect(_deleteSelection, findsOneWidget);
    expect(find.text('Cancel'), findsNothing);
    expect(find.text('Change category'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    expect(
      tester.getCenter(_cancelSelection).dx,
      lessThan(tester.getCenter(_changeSelectionCategory).dx),
    );
    expect(
      tester.getCenter(_changeSelectionCategory).dx,
      lessThan(tester.getCenter(_deleteSelection).dx),
    );
    expect(find.textContaining('selected'), findsNothing);
    await tester.tap(find.text('Bakery'));
    await tester.pumpAndSettle();
    expectNoSelection();

    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).last);
    await tester.pumpAndSettle();
    expect(opened, ['Bakery']);
    expect(checked(), [true, true]);

    await tester.tap(_deleteSelection);
    await tester.pump();
    final buttons = tester.widgetList<IconButton>(_selectionButtons);
    expect(buttons, hasLength(3));
    expect(buttons.map((button) => button.onPressed), everyElement(isNull));
    await tester.tap(find.text('Bakery'));
    await tester.pump();
    expect(checked(), [true, true]);
    deletion.complete(false);
    await tester.pumpAndSettle();
    expect(attempts, [
      {'Bakery', 'Grocer'},
    ]);
    expect(checked(), [true, true]);

    await tester.tap(_cancelSelection);
    await tester.pumpAndSettle();
    expectNoSelection();

    await _choose(tester, 'Filter by date', 'Last month');
    deletion = Completer<bool>()..complete(true);
    await tester.longPress(find.text('Market'));
    await tester.pumpAndSettle();
    await tester.tap(_deleteSelection);
    await tester.pumpAndSettle();
    expect(attempts.last, {'Market'});
    expect(find.text('Market'), findsNothing);
    expectNoSelection();
    expect(find.text('No transactions for this period.'), findsOneWidget);
    await _choose(tester, 'Filter by date', 'Current month');
    expect(find.text('Bakery'), findsOneWidget);
    expect(find.text('Grocer'), findsOneWidget);
  });

  testWidgets('Changes the category for the selected rows and allows retry', (
    tester,
  ) async {
    final attempts = <(Set<String>, TransactionCategory)>[];
    var change = Completer<bool>();
    final exits = _recordAppExits(tester);
    await _pumpView(
      tester,
      [
        _transaction('Bakery', _now, 100),
        _transaction('Grocer', _now, 200),
        _transaction('Market', _now, 300),
      ],
      onChangeCategories: (selection, category) {
        attempts.add((selection.map((item) => item.hash).toSet(), category));
        return change.future;
      },
    );

    Future<void> pickGroceries() async {
      await tester.tap(_changeSelectionCategory);
      await tester.pumpAndSettle();
      expect(find.text('Change category'), findsOneWidget);
      final groceries = _categoryOption('Groceries');
      expect(
        find.descendant(of: groceries, matching: find.byType(CategoryIcon)),
        findsOneWidget,
      );
      await tester.tap(groceries);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    }

    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grocer'));
    await tester.pumpAndSettle();
    await pickGroceries();
    expect(attempts, hasLength(1));
    expect(attempts.single.$1, unorderedEquals(['Bakery', 'Grocer']));
    expect(attempts.single.$2, TransactionCategory.groceries);
    expect(
      tester
          .widgetList<IconButton>(_selectionButtons)
          .map((button) => button.onPressed),
      everyElement(isNull),
    );

    await _goBack(tester);
    expect(exits, isEmpty);
    expect(_selectionPill, findsOneWidget);
    change.complete(false);
    await tester.pumpAndSettle();
    expect(_selectionPill, findsOneWidget);

    change = Completer<bool>();
    await pickGroceries();
    expect(attempts, hasLength(2));
    expect(attempts.last.$1, unorderedEquals(['Bakery', 'Grocer']));
    expect(attempts.last.$2, TransactionCategory.groceries);
    change.complete(true);
    await tester.pumpAndSettle();
    expect(_selectionPill, findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('Offers compatible categories and preserves selection on Back', (
    tester,
  ) async {
    final attempts = <TransactionCategory>[];
    await _pumpView(
      tester,
      [
        _transaction('Bakery', _now, 100),
        _transaction(
          'Employer',
          _now,
          200,
          direction: TransactionDirection.credit,
        ),
      ],
      onChangeCategories: (selection, category) async {
        attempts.add(category);
        return true;
      },
    );
    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Employer'));
    await tester.pumpAndSettle();
    await tester.tap(_changeSelectionCategory);
    await tester.pumpAndSettle();

    expect(_categoryOption('Others'), findsOneWidget);
    expect(_categoryOption('Groceries'), findsNothing);
    expect(_categoryOption('Salary'), findsNothing);
    await _goBack(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(attempts, isEmpty);
    expect(
      tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .map((checkbox) => checkbox.value),
      everyElement(isTrue),
    );

    await tester.tap(find.text('Bakery'));
    await tester.pumpAndSettle();
    await tester.tap(_changeSelectionCategory);
    await tester.pumpAndSettle();
    expect(_categoryOption('Salary'), findsOneWidget);
    expect(_categoryOption('Refunds'), findsOneWidget);
    expect(_categoryOption('Others'), findsOneWidget);
    expect(_categoryOption('Groceries'), findsNothing);
  });

  testWidgets('Clears the selection when the search or a filter changes', (
    tester,
  ) async {
    await _pumpView(tester, [_transaction('Bakery', _now, 100)]);
    for (final change in [
      () => _search(tester, 'bak'),
      () => _chooseDirection(tester, 'Debit'),
      () => _choose(tester, 'Filter by date', 'Current year'),
    ]) {
      await tester.longPress(find.byType(ListTile));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsOneWidget);
      await _tap(tester, _openFilters);
      await _tap(tester, _applyFilters);
      expect(find.byType(Checkbox), findsOneWidget);
      await change();
      expect(find.text('Bakery'), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      expect(_selectionPill, findsNothing);
    }
  });

  testWidgets('Clears the selection on Back before exiting the app', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final exits = _recordAppExits(tester);
    await _pumpView(tester, [
      _transaction('Bakery', _now, 4321),
      _transaction('Grocer', _now, 200),
    ]);
    logs.clear();
    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grocer'));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(_selectionPill, findsOneWidget);

    await _goBack(tester);
    expect(find.byType(Checkbox), findsNothing);
    expect(_selectionPill, findsNothing);
    expect(exits, isEmpty);
    expect(
      logs.single,
      'Cointrail DEBUG transactions.selection_cleared_by_back {"selected":2}',
    );

    await _goBack(tester);
    expect(exits, hasLength(1));
    expect(logs, hasLength(1));
  });

  testWidgets('Ignores Back while a deletion is pending', (tester) async {
    final exits = _recordAppExits(tester);
    final deletion = Completer<bool>();
    await _pumpView(tester, [
      _transaction('Bakery', _now, 100),
    ], onDelete: (_) => deletion.future);
    await tester.longPress(find.text('Bakery'));
    await tester.pumpAndSettle();
    await tester.tap(_deleteSelection);
    await tester.pump();

    await _goBack(tester);
    expect(exits, isEmpty);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    expect(_selectionPill, findsOneWidget);

    deletion.complete(false);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('Fixes only the search box and selection pill while scrolling', (
    tester,
  ) async {
    await _pumpView(tester, [
      for (var day = 1; day <= 15; day++)
        _transaction('Shop $day', DateTime(2026, 1, day), 100),
    ], onConnectMailbox: () {});
    await tester.longPress(find.text('Shop 15'));
    await tester.pumpAndSettle();
    final pill = tester.getRect(_selectionPill);
    expect(pill.center.dx, 400);
    expect(pill.bottom, 584);
    final search = tester.getRect(find.byType(TextField));
    final filterAction = tester.getRect(_openFilters);
    expect(find.byTooltip('Add transaction'), findsNothing);
    final scrolling = [
      find.text('Connect mailbox'),
      find.byTooltip('Filter by date'),
      find.text('Money in'),
      find.text('Total Spends'),
    ];
    List<double> tops() =>
        scrolling.map((finder) => tester.getTopLeft(finder).dy).toList();
    final initialTops = tops();
    expect(initialTops, everyElement(greaterThan(search.bottom)));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -40));
    await tester.pumpAndSettle();
    final moved = initialTops.first - tops().first;
    expect(moved, greaterThan(0));
    expect(tops(), initialTops.map((top) => top - moved));
    final position = _scrollPosition(tester);
    while (position.extentAfter > 0) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
    }

    for (final finder in scrolling) {
      expect(finder, findsNothing);
    }
    expect(tester.getRect(find.byType(TextField)), search);
    expect(tester.getRect(_openFilters), filterAction);
    expect(tester.getRect(_selectionPill), pill);
    expect(
      tester.getRect(find.byKey(const ValueKey('Shop 1'))).bottom,
      lessThanOrEqualTo(pill.top),
    );
  });

  testWidgets('Pins each day until its last card has scrolled away', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final opened = <String>[];
    await _pumpView(tester, [
      for (final day in [12, 11, 10])
        for (var item = 1; item <= 5; item++)
          _transaction('Shop $day-$item', DateTime(2026, 1, day, 20 - item), 1),
    ], onOpen: (transaction) => opened.add(transaction.hash));
    final position = _scrollPosition(tester);
    final viewport = tester.getRect(find.byType(CustomScrollView));
    final search = tester.getRect(find.byType(TextField));
    expect(viewport.top, search.bottom + 10);
    Rect card(String hash) => tester.getRect(
      find
          .descendant(
            of: find.ancestor(
              of: find.byKey(ValueKey(hash)),
              matching: find.byType(Card),
            ),
            matching: find.byType(Material),
          )
          .first,
    );
    Future<void> scrollBy(double distance) async {
      position.jumpTo(position.pixels + distance);
      await tester.pump();
    }

    const first = 'Mon, Jan 12';
    const next = 'Sun, Jan 11';
    Rect row(String date) => tester.getRect(_dayRow(date));
    final height = row(first).height;
    final pinned = viewport.topLeft & Size(viewport.width, height);
    expect(row(first).top, greaterThan(viewport.top));
    expect(card('Shop 12-1').top, row(first).bottom);
    await _expectDayRow(tester, first, row(first));

    await scrollBy(row(first).top - viewport.top + 40);
    await _expectDayRow(tester, first, pinned);
    expect(card('Shop 12-1').top, lessThan(pinned.bottom));
    expect(tester.widget<ColoredBox>(_dayRow(first)).color.a, 1);
    await tester.tapAt(pinned.center);
    expect(opened, isEmpty);
    await tester.tapAt(card('Shop 12-2').center);
    expect(opened, ['Shop 12-2']);

    await scrollBy(card('Shop 12-5').bottom - pinned.bottom - 1);
    expect(card('Shop 12-5').bottom, moreOrLessEquals(pinned.bottom + 1));
    await _expectDayRow(tester, first, pinned);
    expect(row(next).top, greaterThan(pinned.bottom));

    await scrollBy(1);
    await _expectDayRow(tester, first, pinned);

    await scrollBy(row(next).top - pinned.bottom + 4);
    await _expectDayRow(tester, first, pinned.shift(const Offset(0, -4)));
    await _expectDayRow(tester, next, pinned.shift(Offset(0, height - 4)));

    await scrollBy(row(next).top - viewport.top);
    expect(find.text(first), findsNothing);
    await _expectDayRow(tester, next, pinned);
    await scrollBy(40);
    await _expectDayRow(tester, next, pinned);
    semantics.dispose();
  });

  testWidgets('Moves the pinned day when content above changes height', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final transactions = [
      for (var item = 1; item <= 15; item++)
        _transaction('Shop $item', DateTime(2026, 1, 12, 20 - item), 1),
    ];
    const date = 'Mon, Jan 12';
    await _pumpView(tester, transactions);
    final viewport = tester.getRect(find.byType(CustomScrollView));
    final start = tester.getRect(_dayRow(date));
    final pinned = viewport.topLeft & start.size;
    final position = _scrollPosition(tester);
    final scrolled = start.top - viewport.top + 40;
    position.jumpTo(scrolled);
    await tester.pump();
    await _expectDayRow(tester, date, pinned);

    await _pumpView(tester, transactions, onConnectMailbox: () {});
    final added =
        tester.getSize(find.byType(FilledButton, skipOffstage: false)).height +
        10;
    expect(added, greaterThan(40));
    await _expectDayRow(tester, date, pinned.shift(Offset(0, added - 40)));

    await _pumpView(tester, transactions);
    await _expectDayRow(tester, date, pinned);
    expect(_scrollPosition(tester), same(position));
    expect(position.pixels, scrolled);
    semantics.dispose();
  });

  testWidgets('Builds only the days near the visible ones', (tester) async {
    await _pumpView(
      tester,
      [
        for (var day = 0; day < 365; day++)
          _transaction('Shop $day', DateTime(2025, 12, 31 - day), 100),
      ],
      filter: TransactionFilter(
        period: TransactionPeriod.dateRange,
        dates: DateTimeRange(start: DateTime(2025), end: DateTime(2026)),
      ),
    );
    void expectFewDays() => expect(
      find.byType(ListTile, skipOffstage: false).evaluate().length,
      inInclusiveRange(1, 20),
    );
    expect(find.text('Shop 0'), findsOneWidget);
    expect(find.text('Shop 364', skipOffstage: false), findsNothing);
    expectFewDays();
    await _search(tester, 'shop');
    expectFewDays();

    final position = _scrollPosition(tester);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('Shop 0', skipOffstage: false), findsNothing);
    expectFewDays();
  });

  testWidgets('Builds only nearby cards within a dense day', (tester) async {
    await _pumpView(tester, [
      for (var minute = 0; minute < 1000; minute++)
        _transaction(
          'Ledger item $minute',
          _now.add(Duration(minutes: 1000 - minute)),
          100,
        ),
    ]);
    void expectFewCards() => expect(
      find.byType(ListTile, skipOffstage: false).evaluate().length,
      inInclusiveRange(1, 20),
    );

    expect(find.text('Ledger item 0'), findsOneWidget);
    expect(find.text('Ledger item 999', skipOffstage: false), findsNothing);
    expectFewCards();
    _scrollPosition(tester).jumpTo(1800);
    await tester.pumpAndSettle();
    expect(find.text('Ledger item 0', skipOffstage: false), findsNothing);
    expectFewCards();
    expect(_dayTotal('1,000.00'), findsOneWidget);
  });

  testWidgets('Returns to the top when the filter changes', (tester) async {
    await _pumpView(tester, [
      for (var day = 1; day <= 15; day++)
        _transaction('Shop $day', DateTime(2026, 1, day), 100),
    ]);
    for (final change in [
      () => _search(tester, 'shop'),
      () => _chooseDirection(tester, 'Debit'),
    ]) {
      final position = _scrollPosition(tester);
      position.jumpTo(20);
      await tester.pumpAndSettle();
      expect(position.pixels, 20);
      await change();
      expect(_scrollPosition(tester).pixels, 0);
      expect(find.text('Shop 15'), findsOneWidget);
    }

    final position = _scrollPosition(tester);
    position.jumpTo(20);
    await tester.pumpAndSettle();
    await _tap(tester, _openFilters);
    await _tap(tester, _applyFilters);
    expect(_scrollPosition(tester), same(position));
    expect(position.pixels, 20);
  });

  testWidgets('Keeps the date label full size and Add at the bottom right', (
    tester,
  ) async {
    var opens = 0;
    await _pumpView(
      tester,
      [],
      filter: TransactionFilter(
        period: TransactionPeriod.dateRange,
        dates: DateTimeRange(
          start: DateTime(2025, 12, 20),
          end: DateTime(2026, 1, 20),
        ),
      ),
      onAdd: () => opens++,
    );
    final add = find.byTooltip('Add transaction');
    final date = find.byTooltip('Filter by date');
    final dateLabel = find.text('Dec 20, 2025 – Jan 20, 2026');
    final search = find.byType(TextField);
    void expectBottomRight(Size size) {
      final button = tester.getRect(add);
      expect(size.width - button.right, inInclusiveRange(12, 24));
      expect(size.height - button.bottom, inInclusiveRange(12, 24));
    }

    expectBottomRight(const Size(800, 600));
    expect(
      tester.getCenter(_openFilters).dx,
      greaterThan(tester.getCenter(search).dx),
    );
    expect(
      tester.getRect(search).contains(tester.getCenter(_openFilters)),
      isTrue,
    );

    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expectBottomRight(const Size(320, 640));
    expect(
      find.descendant(of: date, matching: find.byType(FittedBox)),
      findsNothing,
    );
    expect(dateLabel, findsOneWidget);
    await tester.tap(add);
    expect(opens, 1);

    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await _pumpView(tester, [], busy: true, onAdd: () => opens++);
    await tester.tap(add);
    expect(opens, 1);
  });

  for (final size in const [Size(320, 640), Size(640, 120)]) {
    testWidgets('Fits a ${size.width}x${size.height} surface', (tester) async {
      await _pumpView(
        tester,
        [
          _transaction(
            'Shop with a lengthy merchant name',
            _now,
            12345678,
            description: 'A lengthy description of the purchase',
          ),
        ],
        filter: TransactionFilter(
          period: TransactionPeriod.dateRange,
          dates: DateTimeRange(
            start: DateTime(2025, 12, 20),
            end: DateTime(2026, 1, 20),
          ),
        ),
        onConnectMailbox: () {},
      );
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(800, 600);
      await tester.pumpAndSettle();
      await tester.longPress(find.byType(ListTile));
      await tester.pumpAndSettle();

      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(_selectionPill, findsOneWidget);
      await tester.ensureVisible(
        find.byTooltip('Filter by date', skipOffstage: false),
      );
      await tester.pumpAndSettle();
      expect(find.text('Dec 20, 2025 – Jan 20, 2026'), findsOneWidget);
      tester.view.physicalSize = const Size(800, 600);
      await tester.pumpAndSettle();
      await _chooseDirection(tester, 'Debit');
      expect(tester.takeException(), isNull);
      expect(_selectionPill, findsNothing);
    });
  }

  for (final size in const [Size(800, 600), Size(396, 640), Size(320, 640)]) {
    testWidgets('Sizes summary cards like the filter pills at '
        '${size.width}x${size.height}', (tester) async {
      await _pumpView(tester, [
        _transaction('Bakery', _now, 12345678),
        _transaction(
          'Salary',
          _now,
          12345678,
          direction: TransactionDirection.credit,
        ),
      ], size: size);
      expect(tester.getSize(_savedFilterPill).height, 48);
      // The date label may wrap to more lines in half of a phone's width.
      expect(
        tester.getSize(_datePill).height,
        size.width == 800 ? 48 : greaterThanOrEqualTo(48),
      );
      for (final label in ['Money in', 'Total Spends', 'Net Flow']) {
        final card = find.descendant(
          of: find.ancestor(of: find.text(label), matching: find.byType(Card)),
          matching: find.byType(Material),
        );
        expect(tester.getSize(card).height, 48, reason: label);
        for (final text in [find.text(label), _summaryAmount(label)]) {
          expect(
            tester.getCenter(text).dx,
            moreOrLessEquals(tester.getCenter(card).dx),
            reason: label,
          );
        }
      }

      final summary = find.ancestor(
        of: find.text('Net Flow'),
        matching: find.byType(SingleChildScrollView),
      );
      final netCard = find.widgetWithText(Card, 'Net Flow');
      final viewport = tester.getRect(summary);
      final position = _scrollPosition(tester, axis: Axis.horizontal);
      expect(find.byType(RawScrollbar), findsNothing);
      if (size.width == 320) {
        expect(position.maxScrollExtent, greaterThan(0));
        expect(tester.getRect(netCard).left, lessThan(viewport.right));
        expect(tester.getRect(netCard).right, greaterThan(viewport.right));

        await tester.drag(summary, const Offset(-200, 0));
        await tester.pumpAndSettle();
        expect(position.extentAfter, 0);
        expect(_scrollPosition(tester).pixels, 0);
      } else {
        expect(position.maxScrollExtent, 0);
      }
      expect(tester.getRect(netCard).right, moreOrLessEquals(viewport.right));
    });
  }

  testWidgets('Labels and checks the active saved filter', (tester) async {
    for (final (filter, label) in [
      (const TransactionFilter(), 'No filter'),
      (const TransactionFilter().withSavedFilter(_income), 'Income'),
      (const TransactionFilter().withOptions(_income.options), 'Custom'),
      (
        TransactionFilter(options: _income.options, savedFilterId: 'deleted'),
        'Custom',
      ),
      (const TransactionFilter(savedFilterId: 'id-2'), 'No filter'),
    ]) {
      await _pumpView(
        tester,
        [],
        filter: filter,
        savedFilters: [_income, _groceries],
      );
      _expectSavedFilter(tester, label);
      await _expectSavedFilterMenu(tester, [
        for (final option in ['No filter', 'Income', 'Groceries'])
          (option, option == label),
      ]);
    }
  });

  testWidgets('Restores a saved filter that was changed by hand', (
    tester,
  ) async {
    final changes = <TransactionFilter>[];
    await _pumpView(
      tester,
      [
        _transaction(
          'Market',
          _now,
          100,
          category: TransactionCategory.groceries,
          paymentMode: PaymentMode.upi,
        ),
        _transaction('Cinema', _now, 200),
      ],
      savedFilters: [_groceries, _income],
      onFilterChanged: changes.add,
    );
    await _choose(tester, 'Choose saved filter', 'Groceries');
    _expectSavedFilter(tester, 'Groceries');
    expect(changes.single.options, _groceries.options);
    expect(find.byType(ListTile), findsOneWidget);

    await _choose(tester, 'Choose saved filter', 'Groceries');
    await _tap(tester, _openFilters);
    await _tap(tester, _applyFilters);
    _expectSavedFilter(tester, 'Groceries');
    expect(changes, hasLength(1));

    await _chooseDirection(tester, 'All');
    _expectSavedFilter(tester, 'Custom');
    await _choose(tester, 'Choose saved filter', 'Groceries');
    _expectSavedFilter(tester, 'Groceries');
    expect(changes.last.options, _groceries.options);

    await _chooseDirection(tester, 'All');
    await _chooseDirection(tester, 'Debit');
    _expectSavedFilter(tester, 'Custom');
    expect(changes.last.options, _groceries.options);
    await _choose(tester, 'Choose saved filter', 'Groceries');
    _expectSavedFilter(tester, 'Groceries');

    await _choose(tester, 'Choose saved filter', 'Income');
    _expectSavedFilter(tester, 'Income');
    expect(changes.last.options, _income.options);

    await _tap(tester, _openFilters);
    await _tap(tester, _clearFilters);
    _expectSavedFilter(tester, 'No filter');
    final count = changes.length;
    await _choose(tester, 'Choose saved filter', 'No filter');
    expect(changes, hasLength(count));
  });

  testWidgets('Keeps the date and search apart from the saved filter', (
    tester,
  ) async {
    late TransactionFilter current;
    await _pumpView(
      tester,
      [],
      savedFilters: [_groceries],
      onFilterChanged: (filter) => current = filter,
    );
    void expectFilter(
      String label,
      TransactionFilterOptions options,
      TransactionPeriod period,
    ) {
      _expectSavedFilter(tester, label);
      expect(current.options, options);
      expect(current.period, period);
      expect(current.query, 'market');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'market',
      );
    }

    await _search(tester, 'market');
    await _choose(tester, 'Filter by date', 'Last month');
    await _choose(tester, 'Choose saved filter', 'Groceries');
    expectFilter('Groceries', _groceries.options, TransactionPeriod.lastMonth);

    await _search(tester, 'shop');
    _expectSavedFilter(tester, 'Groceries');
    await _search(tester, 'market');
    await _choose(tester, 'Filter by date', 'Current year');
    expectFilter(
      'Groceries',
      _groceries.options,
      TransactionPeriod.currentYear,
    );

    await _choose(tester, 'Choose saved filter', 'No filter');
    expectFilter(
      'No filter',
      const TransactionFilterOptions(),
      TransactionPeriod.currentYear,
    );
  });

  for (final (width, scale) in const [
    (800.0, 1.0),
    (360.0, 1.0),
    (320.0, 1.0),
    (320.0, 2.0),
  ]) {
    testWidgets('Splits one row between the pills at $width and ${scale}x', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final saved = SavedFilter(
        id: 'id-3',
        name: 'Weekend restaurants, cafes and takeaways paid for by card ' * 2,
        options: _income.options,
      );
      await _pumpView(
        tester,
        [],
        size: Size(width, 640),
        filter: TransactionFilter(
          period: TransactionPeriod.dateRange,
          dates: DateTimeRange(
            start: DateTime(2025, 12, 20),
            end: DateTime(2026, 1, 20),
          ),
        ).withSavedFilter(saved),
        savedFilters: [saved],
      );
      expect(tester.takeException(), isNull);

      final date = tester.getRect(_datePill);
      final filter = tester.getRect(_savedFilterPill);
      expect(date.left, 20);
      expect(filter.left - date.right, 10);
      expect(filter.right, width - 20);
      expect(filter.width, date.width);
      expect(filter.center.dy, date.center.dy);
      for (final pill in [_datePill, _savedFilterPill]) {
        final arrow = find.descendant(
          of: pill,
          matching: find.byIcon(Icons.arrow_drop_down),
        );
        // The padding and the border.
        expect(tester.getRect(arrow).right, tester.getRect(pill).right - 13);
      }

      RenderParagraph paragraph(Finder text) => tester.renderObject(
        find.descendant(of: text, matching: find.byType(RichText)),
      );
      final dateLabel = find.text('Dec 20, 2025 – Jan 20, 2026');
      expect(paragraph(dateLabel).didExceedMaxLines, isFalse);
      expect(date.expandToInclude(tester.getRect(dateLabel)), date);

      final label = paragraph(find.text(saved.name));
      expect(label.maxLines, 1);
      expect(label.overflow, TextOverflow.ellipsis);
      expect(label.didExceedMaxLines, isTrue);

      await _tap(tester, _savedFilterPill);
      expect(tester.takeException(), isNull);
      final option = find.descendant(
        of: _menuItems.last,
        matching: find.text(saved.name),
      );
      expect(paragraph(option).didExceedMaxLines, isFalse);
      final menuItem = tester.getRect(_menuItems.last);
      expect(menuItem.expandToInclude(tester.getRect(option)), menuItem);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('Styles filter icons by state in ${brightness.name} mode', (
      tester,
    ) async {
      for (final (busy, active) in [
        (true, true),
        (false, true),
        (false, false),
      ]) {
        await _pumpView(
          tester,
          [],
          filter: const TransactionFilter().withSavedFilter(
            active ? _groceries : null,
          ),
          savedFilters: [_groceries],
          brightness: brightness,
          busy: busy,
        );
        final theme = Theme.of(tester.element(find.byType(TransactionsView)));
        final colors = theme.colorScheme;
        for (final (pill, leading) in [
          (_datePill, Icons.calendar_month_outlined),
          (_savedFilterPill, Icons.bookmark_outline),
        ]) {
          Color? iconColor(IconData icon) => tester
              .widget<Icon>(
                find.descendant(of: pill, matching: find.byIcon(icon)),
              )
              .color;
          expect(
            iconColor(leading),
            busy ? theme.disabledColor : colors.primary,
          );
          expect(
            iconColor(Icons.arrow_drop_down),
            busy ? theme.disabledColor : colors.onSurface,
          );
        }
        final funnel = find.descendant(
          of: _openFilters,
          matching: find.byIcon(active ? Icons.filter_alt : Icons.filter_list),
        );
        expect(
          tester.widget<Icon>(funnel).color,
          active && !busy ? colors.primary : null,
        );
        await _tap(tester, _savedFilterPill);
        expect(_menuItems, busy ? findsNothing : findsNWidgets(2));
        if (!busy) await _goBack(tester);
      }
    });
  }

  testWidgets('Logs saved filter choices and failures without names', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    var fail = false;
    await _pumpView(
      tester,
      [],
      savedFilters: [_groceries, _income],
      onFilterChanged: (_) {
        if (fail) throw StateError('Groceries');
      },
    );
    Iterable<String> savedFilterLogs() =>
        logs.where((line) => line.contains(' saved_filters.'));

    await _choose(tester, 'Choose saved filter', 'Income');
    expect(savedFilterLogs(), [
      'Cointrail DEBUG saved_filters.select_requested '
          '{"savedFilterId":"id-2","savedFilters":2}',
      'Cointrail INFO saved_filters.applied '
          '{"savedFilterId":"id-2","savedFilters":2,"results":0}',
    ]);

    logs.clear();
    await _choose(tester, 'Choose saved filter', 'Income');
    expect(savedFilterLogs(), isEmpty);

    fail = true;
    await _choose(tester, 'Choose saved filter', 'Groceries');
    _expectSavedFilter(tester, 'Income');
    expect(find.text('Couldn’t apply the filter. Try again.'), findsOneWidget);
    expect(savedFilterLogs(), [
      startsWith('Cointrail DEBUG saved_filters.select_requested '),
      allOf(
        startsWith('Cointrail ERROR saved_filters.apply_failed '),
        contains('"savedFilterId":"id-1"'),
      ),
    ]);
    expect(logs.join(), isNot(contains('Groceries')));
    expect(logs.join(), isNot(contains('Income')));
  });

  testWidgets('Drops search focus on outside touches but not on clear', (
    tester,
  ) async {
    final opened = <String>[];
    await _pumpView(tester, [
      _transaction('Bakery', _now, 100),
      for (var day = 1; day <= 14; day++)
        _transaction('Shop $day', DateTime(2026, 1, day), 100),
    ], onOpen: (transaction) => opened.add(transaction.hash));
    final field = find.byType(TextField);
    void expectFocus(bool focused) {
      final editable = tester.widget<EditableText>(find.byType(EditableText));
      expect(editable.focusNode.hasFocus, focused);
      expect(tester.testTextInput.isVisible, focused);
    }

    Future<void> focus() async {
      await tester.tap(field);
      await tester.pumpAndSettle();
      expectFocus(true);
    }

    expectFocus(false);
    await focus();
    await _search(tester, 'bak');
    await tester.tap(find.text('Money in'));
    await tester.pumpAndSettle();
    expectFocus(false);
    expect(tester.widget<TextField>(field).controller!.text, 'bak');
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text('Bakery'), findsOneWidget);

    await focus();
    await tester.tap(find.text('Bakery'));
    await tester.pumpAndSettle();
    expectFocus(false);
    expect(opened, ['Bakery']);

    await focus();
    await tester.tap(find.byTooltip('Clear transaction search'));
    await tester.pumpAndSettle();
    expectFocus(true);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.text('Shop 14'), findsOneWidget);

    final summaryTop = tester.getTopLeft(find.text('Money in')).dy;
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(CustomScrollView)),
    );
    await drag.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(tester.getTopLeft(find.text('Money in')).dy, lessThan(summaryTop));
    expectFocus(false);
    await drag.up();
    await tester.pumpAndSettle();
    expect(opened, ['Bakery']);
  });

  testWidgets('Outlines the search box only while focused', (tester) async {
    final border = find
        .descendant(
          of: find.byType(InputDecorator),
          matching: find.byType(CustomPaint),
        )
        .last;
    List<(RRect, Paint)> visibleOutlines() {
      final outlines = <(RRect, Paint)>[];
      var fills = 0;
      expect(
        border,
        paints..everything((method, arguments) {
          if (method != #drawRRect && method != #drawPath) return true;
          final paint = arguments[1] as Paint;
          if (paint.style == PaintingStyle.fill) {
            fills++;
          } else if (paint.color.a > 0) {
            outlines.add((arguments[0] as RRect, paint));
          }
          return true;
        }),
      );
      expect(fills, 1);
      return outlines;
    }

    await _pumpView(tester, []);
    expect(visibleOutlines(), isEmpty);

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    final (outline, paint) = visibleOutlines().single;
    final colors = Theme.of(tester.element(border)).colorScheme;
    expect(paint.color, isSameColorAs(colors.primary));
    expect(paint.strokeWidth, 2);
    expect(
      outline,
      RRect.fromRectAndRadius(
        Offset.zero & tester.getSize(border),
        const Radius.circular(24),
      ).deflate(1),
    );

    await tester.tap(find.text('Money in'));
    await tester.pumpAndSettle();
    expect(visibleOutlines(), isEmpty);

    await _pumpView(tester, [], busy: true);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    expect(visibleOutlines(), isEmpty);
  });

  testWidgets('Logs summaries and filter changes without private values', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    await _pumpView(tester, [
      _transaction('Bakery', _now, 4321, description: 'Birthday cake'),
    ]);
    expect(
      logs,
      contains(startsWith('Cointrail INFO transactions.summary_ready ')),
    );

    await _search(tester, 'birthday');
    expect(
      logs.where(
        (line) =>
            line.startsWith('Cointrail DEBUG transactions.summary_recomputed '),
      ),
      hasLength(2),
    );
    expect(
      logs.singleWhere(
        (line) =>
            line.startsWith('Cointrail DEBUG transactions.filter_changed '),
      ),
      allOf(contains('"searchActive":true'), contains('"results":1')),
    );
    await _chooseDirection(tester, 'Debit');
    expect(
      logs.last,
      allOf(
        contains('INFO transactions.filters_applied'),
        contains('"direction":"debit"'),
        contains('"results":1'),
      ),
    );
    expect(logs.join(), isNot(contains('transactions.date_filter_applied')));
    await _choose(tester, 'Filter by date', 'Current year');
    expect(
      logs.last,
      allOf(
        contains('INFO transactions.date_filter_applied'),
        contains('"period":"currentYear"'),
      ),
    );
    final output = logs.join('\n').toLowerCase();
    for (final private in ['birthday', 'cake', 'bakery', '4321', '43.21']) {
      expect(output, isNot(contains(private)));
    }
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
    final amount = find.widgetWithText(TextFormField, 'Amount');
    await tester.enterText(amount, 'invalid');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.text('Enter an amount such as 1,250.50.'), findsOneWidget);

    await tester.enterText(amount, '4.25');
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

  testWidgets('Preserves an unavailable merchant until a name is entered', (
    tester,
  ) async {
    final transaction = _transaction('NA', _now, 100);
    final saved = <SavedTransaction>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => TransactionDetailsPage(
                    transaction: transaction,
                    readEmailBody: () async => null,
                    onSave: (transaction) async {
                      saved.add(transaction);
                      return true;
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

    Future<void> openDetails() async {
      await tester.tap(find.text('Open details'));
      await tester.pumpAndSettle();
    }

    final merchant = find.widgetWithText(TextFormField, 'Merchant');
    final merchantInput = find.descendant(
      of: merchant,
      matching: find.byType(EditableText),
    );
    await openDetails();
    expect(find.text('Not Available'), findsOneWidget);
    expect(tester.widget<EditableText>(merchantInput).controller.text, isEmpty);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Open details'), findsOneWidget);

    await openDetails();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Amount'),
      '4.25',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved.single.values.merchant, 'NA');
    expect(saved.single.values.amountMinor, 425);

    await openDetails();
    await tester.enterText(merchant, '  Local Cafe  ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, hasLength(2));
    expect(saved.last.values.merchant, 'Local Cafe');
  });

  testWidgets('Requires a fresh category when direction changes', (
    tester,
  ) async {
    final saved = <SavedTransaction>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (context) => TransactionDetailsPage(
                    transaction: _transaction(
                      'Bakery',
                      DateTime(2026),
                      100,
                      category: TransactionCategory.groceries,
                    ),
                    readEmailBody: () async => null,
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

    final category = find.byType(DropdownButton<TransactionCategory>);
    final direction = find.byType(DropdownButton<TransactionDirection>);
    DropdownButton<TransactionCategory> categoryButton() =>
        tester.widget<DropdownButton<TransactionCategory>>(category);
    Future<void> choose(Finder dropdown, String label) async {
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).hitTestable().last);
      await tester.pumpAndSettle();
    }

    Finder prefixIcon() => find.descendant(
      of: find.byType(DropdownButtonFormField<TransactionCategory>),
      matching: find.byType(CategoryIcon),
    );

    expect(categoryButton().value, TransactionCategory.groceries);
    expect(
      tester.widget<CategoryIcon>(prefixIcon()).category,
      TransactionCategory.groceries,
    );
    expect(
      categoryButton().items!.map((item) => item.value),
      isNot(contains(TransactionCategory.refunds)),
    );
    await choose(category, 'Daily Consumables');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(categoryButton().value, TransactionCategory.dailyConsumables);

    await choose(direction, 'Credit');
    expect(categoryButton().value, isNull);
    expect(prefixIcon(), findsNothing);
    expect(categoryButton().items!.map((item) => item.value), [
      TransactionCategory.salary,
      TransactionCategory.refunds,
      TransactionCategory.others,
    ]);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(find.text('Choose a category.'), findsOneWidget);

    await choose(category, 'Others');
    await choose(direction, 'Debit');
    expect(categoryButton().value, isNull);
    await choose(direction, 'Credit');
    expect(categoryButton().value, isNull);
    await choose(category, 'Refunds');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved.single.direction, TransactionDirection.credit);
    expect(saved.single.category, TransactionCategory.refunds);
    expect(categoryButton().value, TransactionCategory.refunds);
    expect(
      find.text('The transaction could not be saved. Try again.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved.last.category, TransactionCategory.refunds);
    expect(find.text('Open details'), findsOneWidget);
  });

  testWidgets('Orders the detail inputs and gives each an icon', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 1200);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: TransactionDetailsPage(
          transaction: _transaction('Bakery', DateTime(2026), 100),
          readEmailBody: () async => null,
          onSave: (_) async => true,
          onDelete: () async => true,
        ),
      ),
    );
    final decorations = tester
        .widgetList<InputDecorator>(find.byType(InputDecorator))
        .map((input) => input.decoration);
    expect(decorations.map((decoration) => decoration.labelText), [
      'Merchant',
      'Amount',
      'Payment instrument (optional)',
      'Payment mode',
      'Direction',
      'Category',
      'Description (optional)',
    ]);
    expect(
      decorations.map((decoration) => decoration.prefixIcon),
      everyElement(isNotNull),
    );
  });

  testWidgets('Logs rejected and discarded edits without private values', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    await tester.pumpWidget(
      MaterialApp(
        home: TransactionDetailsPage(
          transaction: _transaction('Bakery', DateTime(2026), 100),
          readEmailBody: () async => null,
          onSave: (_) async => true,
          onDelete: () async => true,
        ),
      ),
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Amount'),
      'invalid',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      logs.single,
      allOf(
        contains('DEBUG transaction.edit_validation_failed'),
        contains('"categoryMissing":false'),
      ),
    );
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(logs.last, contains('INFO transaction.edit_discarded'));
    expect(logs, hasLength(2));
    expect(logs.join(), isNot(contains('Bakery')));
  });

  for (final brightness in Brightness.values) {
    testWidgets('Shows a distinct category icon in ${brightness.name} mode', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Column(
            children: [
              for (final category in TransactionCategory.values)
                CategoryIcon(category),
            ],
          ),
        ),
      );
      final icons = tester.widgetList<Icon>(find.byType(Icon));
      expect(icons.map((icon) => icon.icon).toSet(), hasLength(18));
      expect(icons.map((icon) => icon.color), everyElement(isNotNull));
    });

    testWidgets('Styles the details menus in ${brightness.name} mode', (
      tester,
    ) async {
      final colors = ColorScheme.fromSeed(
        seedColor: const Color(0xff1565c0),
        brightness: brightness,
        dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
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
      final category = find.byType(
        DropdownButtonFormField<TransactionCategory>,
      );
      final categoryDecoration = tester
          .widget<InputDecorator>(
            find.descendant(
              of: category,
              matching: find.byType(InputDecorator),
            ),
          )
          .decoration;
      expect(categoryDecoration.filled, decoration.filled);
      expect(categoryDecoration.fillColor, decoration.fillColor);
      expect(
        tester
            .widget<DropdownButton<TransactionCategory>>(
              find.byType(DropdownButton<TransactionCategory>),
            )
            .dropdownColor,
        popupColor,
      );
      expect(decoration.filled, isNot(isTrue));
      expect(popupColor, isNull);
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      expect(find.text('Credit').hitTestable(), findsOneWidget);
    });
  }
}
