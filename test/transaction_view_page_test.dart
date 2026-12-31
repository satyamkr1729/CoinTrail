import 'dart:async';
import 'dart:io';

import 'package:cointrail/category_icon.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/transaction_details_page.dart';
import 'package:cointrail/transaction_view_page.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

SavedTransaction _transaction({
  String merchant = 'Bakery',
  int amountMinor = 4321,
  String? instrument = 'Card 9876',
  TransactionDirection direction = TransactionDirection.debit,
  TransactionCategory category = TransactionCategory.groceries,
  String description = 'Birthday cake',
}) => SavedTransaction(
  hash: 'transaction-hash',
  subject: 'Receipt',
  sender: 'bank@example.test',
  ruleName: 'Bank transfers',
  values: RuleValues(
    amountMinor: amountMinor,
    merchant: merchant,
    instrument: instrument,
  ),
  date: DateTime(2026, 1, 15, 14, 5).toUtc(),
  direction: direction,
  paymentMode: PaymentMode.creditCard,
  category: category,
  description: description,
);

Future<void> _open(
  WidgetTester tester,
  SavedTransaction transaction, {
  Size size = const Size(800, 1400),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Future<String?> Function()? readEmailBody,
  Future<bool> Function(SavedTransaction, TransactionCategory)?
  onChangeCategory,
  Future<bool> Function(SavedTransaction, SavedTransaction)? onSave,
  Future<bool> Function(SavedTransaction)? onDelete,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      locale: locale,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('de')],
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => TransactionViewPage(
                  transaction: transaction,
                  readEmailBody: readEmailBody,
                  onChangeCategory:
                      onChangeCategory ??
                      (_, _) async => fail('Unexpected category change'),
                  onSave: onSave ?? (_, _) async => fail('Unexpected save'),
                  onDelete: onDelete ?? (_) async => fail('Unexpected delete'),
                ),
              ),
            ),
            child: const Text('Open transaction'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open transaction'));
  await tester.pumpAndSettle();
}

final _dropdown = find.byType(DropdownButton<TransactionCategory>);
final _editButton = find.widgetWithIcon(IconButton, Icons.edit_outlined);

Finder _card(String label) => find.widgetWithText(ListTile, label);

Finder _cardValue(String label, String value) =>
    find.descendant(of: _card(label), matching: find.text(value));

// Leaves the save pending, so callers settle or complete it themselves.
Future<void> _chooseCategory(WidgetTester tester, String label) async {
  await tester.tap(_dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).hitTestable().last);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _edit(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Edit transaction'));
  await tester.pumpAndSettle();
  expect(find.byType(TransactionDetailsPage), findsOneWidget);
}

void _expectCategory(WidgetTester tester, TransactionCategory category) {
  for (final parent in [find.byType(CircleAvatar), _card('Category')]) {
    final icon = find.descendant(
      of: parent,
      matching: find.byType(CategoryIcon),
    );
    expect(tester.widget<CategoryIcon>(icon.first).category, category);
  }
  expect(
    tester.widget<DropdownButton<TransactionCategory>>(_dropdown).value,
    category,
  );
}

void main() {
  testWidgets('Shows every transaction value read-only', (tester) async {
    await _open(tester, _transaction());

    _expectCategory(tester, TransactionCategory.groceries);
    expect(find.text('Bakery'), findsOneWidget);
    expect(find.text('43.21'), findsOneWidget);
    for (final (label, value) in const [
      ('Category', 'Groceries'),
      ('Direction', 'Debit'),
      ('Payment mode', 'Credit card'),
      ('Payment instrument', 'Card 9876'),
      ('Description', 'Birthday cake'),
      ('Date and time', 'Jan 15, 2026'),
      ('Date and time', '2:05 PM'),
    ]) {
      expect(_cardValue(label, value), findsOneWidget, reason: label);
    }
    final date = tester.getRect(find.text('Jan 15, 2026'));
    final time = tester.getRect(find.text('2:05 PM'));
    expect(time.center.dy, date.center.dy);
    expect(time.left, greaterThan(date.right));
    expect(
      find.descendant(
        of: _card('Date and time'),
        matching: find.byIcon(Icons.calendar_today_outlined),
      ),
      findsOneWidget,
    );
    expect(find.text('Transaction date'), findsNothing);
    expect(find.text('Transaction time'), findsNothing);
    expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
    expect(find.byType(EditableText), findsNothing);
    expect(find.text('Original Email'), findsNothing);
  });

  testWidgets('Handles missing optional values', (tester) async {
    await _open(
      tester,
      _transaction(merchant: 'NA', instrument: '  ', description: '  '),
    );

    expect(find.text('Not Available'), findsOneWidget);
    expect(find.text('NA'), findsNothing);
    expect(find.text('Payment instrument'), findsNothing);
    expect(_cardValue('Description', 'No description'), findsOneWidget);
  });

  for (final (locale, date) in const [
    (Locale('en'), 'Jan 15, 2026'),
    (Locale('de'), '15. Jan. 2026'),
  ]) {
    testWidgets('Shows a 12-hour time on a 24-hour device in $locale', (
      tester,
    ) async {
      tester.platformDispatcher.alwaysUse24HourFormatTestValue = true;
      addTearDown(tester.platformDispatcher.clearAlwaysUse24HourTestValue);
      for (final (hour, time) in const [
        (0, '12:05 AM'),
        (12, '12:05 PM'),
        (14, '2:05 PM'),
      ]) {
        await _open(
          tester,
          _transaction().copyWith(date: DateTime(2026, 1, 15, hour, 5).toUtc()),
          locale: locale,
        );
        expect(_cardValue('Date and time', date), findsOneWidget);
        expect(_cardValue('Date and time', time), findsOneWidget);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
      }
    });
  }

  for (final (brightness, direction, color) in const [
    (Brightness.light, TransactionDirection.debit, Color(0xffb3261e)),
    (Brightness.light, TransactionDirection.credit, Color(0xff1b5e20)),
    (Brightness.dark, TransactionDirection.debit, Color(0xffffb4ab)),
    (Brightness.dark, TransactionDirection.credit, Color(0xff8cd98e)),
  ]) {
    testWidgets('Colors a ${direction.name} in ${brightness.name} mode', (
      tester,
    ) async {
      await _open(
        tester,
        _transaction(
          direction: direction,
          category: TransactionCategory.others,
        ),
        brightness: brightness,
      );
      expect(tester.widget<Text>(find.text('43.21')).style!.color, color);
    });
  }

  for (final direction in TransactionDirection.values) {
    testWidgets('Offers only ${direction.name} categories', (tester) async {
      await _open(
        tester,
        _transaction(
          direction: direction,
          category: TransactionCategory.others,
        ),
      );
      final offered = tester
          .widget<DropdownButton<TransactionCategory>>(_dropdown)
          .items!
          .map((item) => item.value);
      expect(offered, TransactionCategory.forDirection(direction));
      expect(
        offered.contains(TransactionCategory.salary),
        direction == TransactionDirection.credit,
      );
      expect(
        offered.contains(TransactionCategory.groceries),
        direction == TransactionDirection.debit,
      );
      expect(
        offered.contains(TransactionCategory.fuel),
        direction == TransactionDirection.debit,
      );
    });
  }

  for (final succeeds in [true, false]) {
    testWidgets(
      '${succeeds ? 'Applies' : 'Reverts'} a category change once the save '
      '${succeeds ? 'succeeds' : 'fails'}',
      (tester) async {
        final transaction = _transaction();
        final changes = <(SavedTransaction, TransactionCategory)>[];
        final result = Completer<bool>();
        await _open(
          tester,
          transaction,
          onChangeCategory: (transaction, category) {
            changes.add((transaction, category));
            return result.future;
          },
        );
        bool dropdownEnabled() =>
            tester
                .widget<DropdownButton<TransactionCategory>>(_dropdown)
                .onChanged !=
            null;
        bool editEnabled() =>
            tester.widget<IconButton>(_editButton).onPressed != null;

        expect((dropdownEnabled(), editEnabled()), (true, true));
        await _chooseCategory(tester, 'Shopping');
        expect(changes, [(transaction, TransactionCategory.shopping)]);
        expect((dropdownEnabled(), editEnabled()), (false, false));
        _expectCategory(tester, TransactionCategory.groceries);

        result.complete(succeeds);
        await tester.pumpAndSettle();
        expect((dropdownEnabled(), editEnabled()), (true, true));
        _expectCategory(
          tester,
          succeeds
              ? TransactionCategory.shopping
              : TransactionCategory.groceries,
        );
        expect(find.byType(TransactionDetailsPage), findsNothing);
      },
    );
  }

  testWidgets('Can be closed while a category save is pending', (tester) async {
    final result = Completer<bool>();
    await _open(
      tester,
      _transaction(),
      onChangeCategory: (_, _) => result.future,
    );
    await _chooseCategory(tester, 'Shopping');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(TransactionViewPage), findsNothing);

    result.complete(true);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Open transaction'), findsOneWidget);
  });

  testWidgets('Edits the current category and shows the saved values', (
    tester,
  ) async {
    final saves = <(SavedTransaction, SavedTransaction)>[];
    await _open(
      tester,
      _transaction(),
      onChangeCategory: (_, _) async => true,
      onSave: (original, updated) async {
        saves.add((original, updated));
        return true;
      },
    );
    await _chooseCategory(tester, 'Shopping');
    await _edit(tester);
    expect(
      tester.widget<DropdownButton<TransactionCategory>>(_dropdown).value,
      TransactionCategory.shopping,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Merchant'),
      'Corner Cafe',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Amount'),
      '55.10',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final (original, updated) = saves.single;
    expect(original.category, TransactionCategory.shopping);
    expect(updated.category, TransactionCategory.shopping);
    expect(updated.values.merchant, 'Corner Cafe');
    expect(updated.values.amountMinor, 5510);
    expect(find.byType(TransactionDetailsPage), findsNothing);
    expect(find.text('Corner Cafe'), findsOneWidget);
    expect(find.text('55.10'), findsOneWidget);
    expect(find.text('Bakery'), findsNothing);
    _expectCategory(tester, TransactionCategory.shopping);
  });

  testWidgets('Stays unchanged when an edit is cancelled', (tester) async {
    await _open(tester, _transaction());
    await _edit(tester);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Merchant'),
      'Corner Cafe',
    );
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();

    expect(find.byType(TransactionDetailsPage), findsNothing);
    expect(find.text('Bakery'), findsOneWidget);
    expect(find.text('Corner Cafe'), findsNothing);
  });

  testWidgets('Closes both pages only after a successful delete', (
    tester,
  ) async {
    final transaction = _transaction();
    final deletes = <SavedTransaction>[];
    await _open(
      tester,
      transaction,
      onDelete: (transaction) async {
        deletes.add(transaction);
        return deletes.length > 1;
      },
    );
    await _edit(tester);
    await tester.tap(find.text('Delete transaction'));
    await tester.pumpAndSettle();
    expect(deletes, [transaction]);
    expect(find.byType(TransactionDetailsPage), findsOneWidget);

    await tester.tap(find.text('Delete transaction'));
    await tester.pumpAndSettle();
    expect(deletes, [transaction, transaction]);
    expect(find.byType(TransactionDetailsPage), findsNothing);
    expect(find.byType(TransactionViewPage), findsNothing);
    expect(find.text('Open transaction'), findsOneWidget);
  });

  testWidgets('Loads the original email once, on first expansion', (
    tester,
  ) async {
    var loads = 0;
    await _open(
      tester,
      _transaction(),
      size: const Size(400, 500),
      readEmailBody: () async {
        loads++;
        return 'Thanks for your purchase.';
      },
    );
    final scrollable = find.byType(Scrollable).first;
    final title = find.text('Original Email');
    final body = find.text('Thanks for your purchase.');
    Future<void> toggle() async {
      await tester.ensureVisible(title);
      await tester.pumpAndSettle();
      await tester.tap(title);
      await tester.pumpAndSettle();
    }

    await tester.scrollUntilVisible(title, 150, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(loads, 0);
    await toggle();
    expect(loads, 1);
    expect(body, findsOneWidget);

    await tester.drag(scrollable, const Offset(0, 3000));
    await tester.pumpAndSettle();
    expect(find.text('Bakery').hitTestable(), findsOneWidget);
    expect(title.hitTestable(), findsNothing);
    await tester.drag(scrollable, const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(body, findsOneWidget);

    await toggle();
    expect(body, findsNothing);
    await toggle();
    expect(body, findsOneWidget);
    expect(loads, 1);
  });

  testWidgets('Logs a failed email load without private values', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    await _open(
      tester,
      _transaction(),
      readEmailBody: () async => throw StateError('Private email body'),
    );
    await tester.tap(find.text('Original Email'));
    await tester.pumpAndSettle();

    expect(find.text('Email body could not be loaded.'), findsOneWidget);
    expect(
      logs.where((log) => log.contains('ERROR')).single,
      contains('ERROR transaction.email_load_failed'),
    );
    final output = logs.join('\n').toLowerCase();
    for (final private in [
      'bakery',
      '4321',
      '43.21',
      '9876',
      'birthday',
      'transaction-hash',
      'receipt',
      'bank@example.test',
      'bank transfers',
      'private email body',
    ]) {
      expect(output, isNot(contains(private)));
    }
  });

  group('With the app font', () {
    // The default test font is about twice as wide as Roboto.
    setUpAll(() async {
      final font = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
        'material_fonts/Roboto-Regular.ttf',
      ).readAsBytes();
      await (FontLoader(
        'Roboto',
      )..addFont(font.then(ByteData.sublistView))).load();
    });

    testWidgets('Shows date and time at opposite ends of one row', (
      tester,
    ) async {
      await _open(tester, _transaction(), size: const Size(360, 1400));
      final card = tester.getRect(_card('Date and time'));
      final label = tester.getRect(find.text('Date and time'));
      final date = tester.getRect(find.text('Jan 15, 2026'));
      final time = tester.getRect(find.text('2:05 PM'));
      expect(time.top, date.top);
      expect(date.left, label.left);
      expect(time.right, moreOrLessEquals(card.right - 24));
    });

    for (final scale in [2.0, 3.0]) {
      testWidgets('Fits a narrow screen with ${scale}x text', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        const merchant = 'International Wholesale Provisions and Stationery Co';
        await _open(
          tester,
          _transaction(
            merchant: merchant,
            amountMinor: 987654321098765,
            category: TransactionCategory.dailyConsumables,
          ).copyWith(date: DateTime(2026, 9, 30, 12, 5).toUtc()),
          // Tall enough to lay out the whole page at once.
          size: const Size(320, 3000),
          readEmailBody: () async => 'Thanks for your purchase.',
        );

        final date = find.text('Sep 30, 2026');
        final time = find.text('12:05 PM');
        for (final finder in [
          find.text(merchant),
          find.descendant(
            of: find.byType(FittedBox),
            matching: find.byType(Text),
          ),
          _cardValue('Category', 'Daily Consumables'),
          _cardValue('Direction', 'Debit'),
          _cardValue('Payment mode', 'Credit card'),
          _cardValue('Payment instrument', 'Card 9876'),
          _cardValue('Description', 'Birthday cake'),
          date,
          time,
          find.text('Original Email'),
        ]) {
          final text = tester.renderObject<RenderParagraph>(
            find.descendant(of: finder, matching: find.byType(RichText)),
          );
          final rect = tester.getRect(finder);
          expect(rect.left, greaterThanOrEqualTo(20), reason: '$finder');
          expect(rect.right, lessThanOrEqualTo(300), reason: '$finder');
          expect(
            text.size.height,
            greaterThanOrEqualTo(text.getMaxIntrinsicHeight(text.size.width)),
            reason: '$finder',
          );
        }
        expect(
          tester.getRect(time).top,
          greaterThanOrEqualTo(tester.getRect(date).bottom),
        );

        await tester.tap(_dropdown);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
