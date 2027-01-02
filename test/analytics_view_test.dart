import 'package:cointrail/analytics_view.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/transactions_view.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _now = DateTime(2026, 1, 15);

SavedTransaction _transaction(
  String merchant,
  int amountMinor, {
  String? instrument,
  DateTime? date,
  TransactionCategory category = TransactionCategory.others,
  TransactionDirection direction = TransactionDirection.debit,
  PaymentMode paymentMode = PaymentMode.others,
}) => SavedTransaction(
  hash: '$merchant-$amountMinor',
  subject: 'Receipt',
  sender: 'bank@example.test',
  ruleName: 'Bank transfers',
  values: RuleValues(
    amountMinor: amountMinor,
    merchant: merchant,
    instrument: instrument,
  ),
  date: (date ?? _now).toUtc(),
  direction: direction,
  category: category,
  paymentMode: paymentMode,
);

ScrollController _configureView(
  WidgetTester tester, {
  Size size = const Size(700, 1000),
}) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
  final controller = ScrollController();
  addTearDown(controller.dispose);
  return controller;
}

Future<void> _pump(
  WidgetTester tester,
  ScrollController controller,
  List<SavedTransaction> transactions, {
  DateTime? now,
  String? storageError,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AnalyticsView(
          transactions: transactions,
          scrollController: controller,
          active: true,
          now: now ?? _now,
          storageError: storageError,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _chooseGrouping(WidgetTester tester, String next) async {
  await _tap(tester, find.byTooltip('Group by'));
  await _tap(tester, find.widgetWithText(CheckedPopupMenuItem<void>, next));
}

Future<void> _choosePeriod(WidgetTester tester, String period) async {
  await _tap(tester, find.byTooltip('Filter by date'));
  await _tap(tester, find.widgetWithText(CheckedPopupMenuItem<void>, period));
}

void main() {
  testWidgets('Grouping uses a borderless half-width control at large text', (
    tester,
  ) async {
    final controller = _configureView(tester, size: const Size(320, 700));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _pump(tester, controller, [_transaction('Market', 50025)]);

    final date = find.byTooltip('Filter by date');
    final grouping = find.byTooltip('Group by');
    expect(tester.getSize(grouping).width, tester.getSize(date).width / 2);
    expect(tester.getTopLeft(grouping).dx, tester.getTopLeft(date).dx);
    expect(tester.getSize(grouping).height, greaterThanOrEqualTo(48));
    expect(
      tester
          .widget<FilterPill>(
            find.ancestor(of: grouping, matching: find.byType(FilterPill)),
          )
          .outlined,
      isFalse,
    );
    Finder icon(IconData data) =>
        find.descendant(of: grouping, matching: find.byIcon(data));
    final arrow = find.descendant(
      of: grouping,
      matching: find.byIcon(Icons.arrow_drop_down),
    );
    expect(
      tester.getCenter(icon(Icons.category_outlined)).dx,
      lessThan(tester.getCenter(arrow).dx),
    );

    await _chooseGrouping(tester, 'Merchant');
    expect(icon(Icons.storefront_outlined), findsOneWidget);
    await _chooseGrouping(tester, 'Payment mode');
    expect(icon(Icons.payments_outlined), findsOneWidget);
    await _chooseGrouping(tester, 'Payment instrument');
    expect(icon(Icons.credit_card_outlined), findsOneWidget);
    final selection = find.descendant(
      of: grouping,
      matching: find.text('Payment instrument'),
    );
    expect(tester.widget<Text>(selection).overflow, TextOverflow.ellipsis);
    expect(find.text('Group by'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Group details sit beside a 32dp icon when available', (
    tester,
  ) async {
    final controller = _configureView(tester);
    await _pump(tester, controller, [
      _transaction('Market', 50025, category: TransactionCategory.groceries),
    ]);

    final icon = find.byIcon(Icons.shopping_cart_outlined);
    expect(tester.getSize(icon), const Size.square(32));
    final card = find.ancestor(of: icon, matching: find.byType(Card));
    final bar = find.byType(LinearProgressIndicator);
    final iconRight = tester.getTopRight(icon).dx;
    for (final detail in [
      find.text('Groceries'),
      find.descendant(of: card, matching: find.text('500.25')),
      find.text('100.0%'),
      bar,
    ]) {
      expect(tester.getTopLeft(detail).dx, greaterThan(iconRight));
    }

    final categoryBar = tester.getRect(bar);
    await _chooseGrouping(tester, 'Merchant');
    expect(find.text('Market'), findsOneWidget);
    expect(find.byIcon(Icons.shopping_cart_outlined), findsNothing);
    final merchantBar = tester.getRect(bar);
    expect(merchantBar.left, lessThan(categoryBar.left));
    expect(merchantBar.right, categoryBar.right);
  });

  testWidgets('Ranks debit groups and includes hidden groups in each share', (
    tester,
  ) async {
    final controller = _configureView(tester);
    await _pump(tester, controller, [
      _transaction(
        'Transit',
        300,
        category: TransactionCategory.transportation,
      ),
      _transaction('Shop', 2500, category: TransactionCategory.shopping),
      _transaction('Fuel', 700, category: TransactionCategory.fuel),
      _transaction('Market', 5000, category: TransactionCategory.groceries),
      _transaction('Broker', 500, category: TransactionCategory.investments),
      _transaction('Travel', 1000, category: TransactionCategory.travel),
      _transaction(
        'Refund',
        4500,
        category: TransactionCategory.refunds,
        direction: TransactionDirection.credit,
      ),
      _transaction('Old rent', 20000, date: DateTime(2025, 12, 31)),
    ]);

    expect(find.text('Current month'), findsOneWidget);
    expect(find.text('Total expenses'), findsOneWidget);
    expect(find.text('100.00'), findsOneWidget);
    expect(find.text('50.0%'), findsOneWidget);
    expect(find.text('Investments'), findsOneWidget);
    expect(find.text('Transportation'), findsNothing);
    expect(find.text('Refunds'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Groceries')).dy,
      lessThan(tester.getTopLeft(find.text('Shopping')).dy),
    );

    await _tap(tester, find.text('Show more'));
    expect(find.text('Transportation'), findsOneWidget);
    expect(find.text('3.0%'), findsOneWidget);
    expect(find.text('50.0%'), findsOneWidget);
    expect(find.text('Show more'), findsNothing);

    await _chooseGrouping(tester, 'Merchant');
    expect(find.text('Show more'), findsOneWidget);
    expect(find.text('100.00'), findsOneWidget);
    expect(find.text('Transit'), findsNothing);
  });

  testWidgets('Groups by merchant, payment mode, and payment instrument', (
    tester,
  ) async {
    final controller = _configureView(tester);
    await _pump(tester, controller, [
      _transaction(
        ' Cafe ',
        1000,
        instrument: ' First card ',
        paymentMode: PaymentMode.upi,
      ),
      _transaction(
        'cAFE',
        2000,
        instrument: 'first CARD',
        paymentMode: PaymentMode.creditCard,
      ),
      _transaction(
        RuleValues.unavailableMerchant,
        500,
        paymentMode: PaymentMode.upi,
      ),
      _transaction(
        '',
        700,
        instrument: ' ',
        paymentMode: PaymentMode.creditCard,
      ),
    ]);

    await _chooseGrouping(tester, 'Merchant');
    expect(
      find.textContaining(RegExp(r'^cafe$', caseSensitive: false)),
      findsOneWidget,
    );
    expect(find.text('Not Available'), findsOneWidget);
    expect(find.text('30.00'), findsOneWidget);
    expect(find.text('12.00'), findsOneWidget);

    await _chooseGrouping(tester, 'Payment mode');
    expect(find.text('UPI'), findsOneWidget);
    expect(find.text('Credit card'), findsOneWidget);
    expect(
      tester.getSize(find.byIcon(Icons.qr_code_scanner)),
      const Size.square(32),
    );
    expect(find.text('15.00'), findsOneWidget);
    expect(find.text('27.00'), findsOneWidget);

    await _chooseGrouping(tester, 'Payment instrument');
    expect(
      find.textContaining(RegExp(r'^first card$', caseSensitive: false)),
      findsOneWidget,
    );
    expect(find.text('Not Available'), findsOneWidget);
    expect(find.text('30.00'), findsOneWidget);
    expect(find.text('12.00'), findsOneWidget);
  });

  testWidgets(
    'Applies custom local dates inclusively and preserves on cancel',
    (tester) async {
      final controller = _configureView(tester);
      await _pump(tester, controller, [
        _transaction('Before', 25000, date: DateTime(2026, 1, 4, 23, 59)),
        _transaction('Start', 1000, date: DateTime(2026, 1, 5)),
        _transaction('End', 2000, date: DateTime(2026, 1, 7, 23, 59)),
        _transaction('After', 25000, date: DateTime(2026, 1, 8)),
      ]);

      await _choosePeriod(tester, 'Date range');
      await _tap(tester, find.byTooltip('Switch to input'));
      final fields = find.descendant(
        of: find.byType(DateRangePickerDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.first, '01/05/2026');
      await tester.enterText(fields.last, '01/07/2026');
      await _tap(tester, find.text('Apply'));
      expect(find.text('530.00'), findsNothing);
      expect(find.text('30.00'), findsNWidgets(2));

      await _choosePeriod(tester, 'Date range');
      await _tap(tester, find.byTooltip('Switch to input'));
      await _tap(tester, find.text('Cancel'));
      expect(find.text('30.00'), findsNWidgets(2));
    },
  );

  testWidgets('Refreshes preset dates and amounts when visible inputs change', (
    tester,
  ) async {
    final controller = _configureView(tester);
    final january = _transaction(
      'Market',
      1000,
      category: TransactionCategory.groceries,
    );
    final february = _transaction(
      'Shop',
      2500,
      date: DateTime(2026, 2, 1),
      category: TransactionCategory.shopping,
    );
    final transactions = [january, february];
    final februaryNow = DateTime(2026, 2, 15);
    await _pump(tester, controller, transactions);
    expect(find.text('Groceries'), findsOneWidget);
    expect(find.text('Shopping'), findsNothing);

    await _pump(tester, controller, transactions, now: februaryNow);
    expect(find.text('Groceries'), findsNothing);
    expect(find.text('Shopping'), findsOneWidget);
    expect(find.text('25.00'), findsNWidgets(2));

    final updated = february.copyWith(
      values: const RuleValues(amountMinor: 3500, merchant: 'Shop'),
    );
    await _pump(tester, controller, [january, updated], now: februaryNow);
    expect(find.text('25.00'), findsNothing);
    expect(find.text('35.00'), findsNWidgets(2));

    await _choosePeriod(tester, 'Last month');
    expect(find.text('10.00'), findsNWidgets(2));
    expect(find.text('Shopping'), findsNothing);
  });

  testWidgets('Distinguishes zero expenses, no expenses, and storage errors', (
    tester,
  ) async {
    final controller = _configureView(tester);
    await _pump(tester, controller, [_transaction('Market', 0)]);
    expect(find.text('0.0%'), findsOneWidget);
    expect(find.text('No expenses for this period.'), findsNothing);

    await _pump(tester, controller, []);
    expect(find.text('No expenses for this period.'), findsOneWidget);
    expect(find.text('0.0%'), findsNothing);

    const storageError = 'Local storage could not be opened.';
    await _pump(tester, controller, [], storageError: storageError);
    expect(find.text(storageError), findsOneWidget);
    expect(find.text('No expenses for this period.'), findsNothing);
  });
}
