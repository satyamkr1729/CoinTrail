import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show PointerDeviceKind;

import 'package:cointrail/floating_actions.dart';
import 'package:cointrail/imap.dart';
import 'package:cointrail/mail_sync.dart';
import 'package:cointrail/mailbox.dart';
import 'package:cointrail/main.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/saved_filters.dart';
import 'package:cointrail/saved_filters_page.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/transaction_filter_options.dart';
import 'package:cointrail/transactions_view.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/services.dart'
    show MethodCall, PlatformException, StandardMethodCodec, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures/sample_mail.dart';

void main() {
  testWidgets('Creates, reloads, edits, and deletes a manual transaction', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(420, 800);
    addTearDown(tester.view.reset);
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);

    final stored = <String, Map<String, Object?>>{
      'receipt': {
        'hash': 'receipt',
        'merchant': 'Bookshop',
        'amountMinor': 8000,
        'occurredAtUtcUs': DateTime.now().microsecondsSinceEpoch,
        'direction': 'debit',
        'paymentMode': 'others',
        'category': 'others',
        'description': '',
        'captureMetadata': jsonEncode({
          'subject': 'Receipt',
          'sender': 'bank@example.test',
          'ruleName': 'Card payment',
        }),
      },
    };
    final inserts = <Map<String, Object?>>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      switch (call.method) {
        case 'listValues':
          return <String>[];
        case 'listTransactions':
          return stored.values.toList();
        case 'insertTransaction':
          final row = (call.arguments as Map).cast<String, Object?>();
          inserts.add(row);
          if (inserts.length == 1) return false;
          stored[row['hash'] as String] = Map.of(row)..remove('emailBody');
          return true;
        case 'updateTransaction':
          final row = (call.arguments as Map).cast<String, Object?>();
          stored[row['hash']]!.addAll(row);
          return null;
        case 'deleteTransactions':
          for (final hash in call.arguments['hashes'] as List) {
            stored.remove(hash);
          }
          return null;
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    final add = find.byTooltip('Add transaction');
    expect(find.text('Connect mailbox'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'coffee');
    await tap(add);
    expect(find.text('Add transaction'), findsOneWidget);
    expect(find.text('Original Email'), findsNothing);
    expect(find.text('Delete transaction'), findsNothing);

    final save = find.widgetWithText(FilledButton, 'Save');
    final merchant = find.widgetWithText(TextFormField, 'Merchant');
    final amount = find.widgetWithText(TextFormField, 'Amount');
    final category = find.byType(DropdownButtonFormField<TransactionCategory>);
    final mode = find.byType(DropdownButtonFormField<PaymentMode>);
    expect(
      find.descendant(of: mode, matching: find.text('Others')),
      findsOneWidget,
    );
    await tap(mode);
    await tap(find.text('Wallet').hitTestable());
    await tap(category);
    await tap(find.text('Groceries').hitTestable().last);
    await tester.ensureVisible(find.text('Transaction time'));
    await tap(save);
    expect(inserts, isEmpty);
    expect(find.text('Enter a merchant.'), findsOneWidget);
    expect(find.text('Enter an amount such as 1,250.50.'), findsOneWidget);

    await tester.ensureVisible(merchant);
    await tester.enterText(merchant, 'Corner Market');
    await tester.ensureVisible(amount);
    await tester.enterText(amount, '18.40');
    await tap(save);
    expect(inserts, hasLength(1));
    expect(stored, hasLength(1));
    expect(
      find.text('The transaction could not be saved. Try again.'),
      findsOneWidget,
    );
    expect(find.text('Corner Market'), findsOneWidget);
    await tap(save);

    final inserted = inserts.last;
    final hash = inserted['hash'] as String;
    expect(hash, startsWith('manual:'));
    expect(inserted, inserts.first);
    expect(inserted['emailBody'], isNull);
    expect(inserted['amountMinor'], 1840);
    expect(inserted['category'], 'groceries');
    expect(inserted['paymentMode'], 'wallet');
    expect(stored, hasLength(2));
    expect(
      logs,
      contains(startsWith('Cointrail DEBUG transaction.create_started')),
    );
    expect(logs, contains(startsWith('Cointrail INFO transaction.created')));
    expect(
      logs,
      contains(startsWith('Cointrail ERROR transaction.create_failed')),
    );
    expect(
      find.text('Transaction saved outside the current view.'),
      findsOneWidget,
    );
    expect(find.text('coffee'), findsOneWidget);
    expect(find.text('Corner Market'), findsNothing);

    await tap(find.byTooltip('Clear transaction search'));
    expect(find.text('Corner Market'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    await tap(find.text('Corner Market'));
    final edit = find.byTooltip('Edit transaction');
    expect(find.text('Original Email'), findsNothing);
    expect(find.text('Delete transaction'), findsNothing);
    await tap(edit);
    expect(find.text('Edit Transaction'), findsOneWidget);
    expect(find.text('Original Email'), findsNothing);
    expect(find.text('Delete transaction'), findsOneWidget);
    expect(
      find.descendant(of: mode, matching: find.text('Wallet')),
      findsOneWidget,
    );
    await tap(mode);
    await tap(find.text('Cash').hitTestable());
    await tap(find.byType(BackButton));
    expect(find.text('Discard changes?'), findsOneWidget);
    await tap(find.text('Keep editing'));
    final description = find.widgetWithText(
      TextFormField,
      'Description (optional)',
    );
    await tester.ensureVisible(description);
    await tester.enterText(description, 'Weekly groceries');
    await tap(save);
    expect(stored[hash]?['description'], 'Weekly groceries');
    expect(stored[hash]?['paymentMode'], 'cash');
    expect(edit, findsOneWidget);
    expect(find.text('Weekly groceries'), findsOneWidget);
    expect(find.text('Cash'), findsOneWidget);
    await tap(find.byType(BackButton));

    await tester.longPress(find.text('Weekly groceries'));
    await tester.pumpAndSettle();
    await tap(find.text('Bookshop'));
    await tap(find.byTooltip('Delete'));
    expect(find.text('Delete 2 transactions?'), findsOneWidget);
    expect(find.text('Remove the selected transactions?'), findsOneWidget);
    await tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Cancel'),
      ),
    );
    await tap(find.byTooltip('Cancel'));

    await tap(find.text('Weekly groceries'));
    await tap(edit);
    await tap(find.text('Delete transaction'));
    expect(
      find.text('Remove the 18.40 transaction for Corner Market?'),
      findsOneWidget,
    );
    await tap(find.widgetWithText(FilledButton, 'Delete'));
    expect(stored.keys, ['receipt']);
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(find.text('Weekly groceries'), findsNothing);
  });

  testWidgets('Edits transaction details and deletes a confirmed transaction', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final now = DateTime.now();
    final date = DateTime(now.year, now.month, now.day, 12).toUtc();
    Map<String, Object?> receipt(String hash, String merchant, int amount) => {
      'hash': hash,
      'merchant': merchant,
      'amountMinor': amount,
      'occurredAtUtcUs': date.microsecondsSinceEpoch,
      'direction': 'debit',
      'paymentMode': 'others',
      'category': 'others',
      'description': '',
      'captureMetadata': jsonEncode({
        'subject': 'Receipt',
        'sender': 'bank@example.test',
        'ruleName': 'Card payment',
        'ruleId': 'rule-1',
      }),
    };

    final transactions = {
      'receipt-to-delete': receipt('receipt-to-delete', 'NA', 8000),
      'other-receipt': receipt('other-receipt', 'Grocer', 4000),
    };
    var failDelete = true;
    var failUpdate = true;
    var bodyReads = 0;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      switch (call.method) {
        case 'listValues':
          return <String>[];
        case 'listTransactions':
          return transactions.values.toList();
        case 'readTransactionEmailBody':
          bodyReads++;
          return switch (call.arguments['hash']) {
            'receipt-to-delete' => 'Amount paid from your bank account.',
            'other-receipt' => null,
            _ => throw StateError('Unexpected receipt'),
          };
        case 'updateTransaction':
          final fields = (call.arguments as Map).cast<String, Object?>();
          final stored = transactions[fields['hash']]!;
          expect(fields, isNot(contains('captureMetadata')));
          expect(fields, isNot(contains('emailBody')));
          expect(fields['merchant'], 'NA');
          expect(fields['category'], 'daily_consumables');
          expect(fields['paymentMode'], 'upi');
          if (failUpdate) {
            throw PlatformException(
              code: 'storage_error',
              message: 'Private transaction information',
            );
          }
          stored.addAll(fields);
          return null;
        case 'deleteTransactions':
          if (failDelete) {
            throw PlatformException(
              code: 'storage_error',
              message: 'Private transaction information',
            );
          }
          final hashes = (call.arguments['hashes'] as List).cast<String>();
          for (final hash in hashes) {
            transactions.remove(hash);
          }
          return null;
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      0,
    );
    Finder cardAmount(String label, String amount) => find.descendant(
      of: find.widgetWithText(Card, label),
      matching: find.text(amount),
    );
    expect(cardAmount('Total Spends', '120.00'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp(r'Daily expenditure 120\.00$')),
      findsOneWidget,
    );
    await tester.longPress(find.text('Not Available'));
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(
      tester.element(find.text('Grocer')),
      alignment: 0.55,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grocer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 transactions?'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Cancel'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .map((checkbox) => checkbox.value),
      [true, true],
    );
    expect(transactions, hasLength(2));
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNothing);
    await tester.tap(_homeTitle('Transactions'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Not Available'));
    await tester.pumpAndSettle();
    final edit = find.byTooltip('Edit transaction');
    await tester.tap(edit);
    await tester.pumpAndSettle();
    final mode = find.byType(DropdownButtonFormField<PaymentMode>);
    expect(
      find.descendant(of: mode, matching: find.text('Others')),
      findsOneWidget,
    );
    await tester.ensureVisible(mode);
    await tester.pumpAndSettle();
    await tester.tap(mode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('UPI').hitTestable());
    await tester.pumpAndSettle();
    final originalEmail = find.text('Original Email');
    final sender = find.text('Sender: bank@example.test');
    final subject = find.text('Subject: Receipt');
    final bodyLabel = find.text('Message Body:');
    final body = find.text('Amount paid from your bank account.');
    await tester.scrollUntilVisible(
      originalEmail,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final disclosure = tester.widget<ExpansionTile>(find.byType(ExpansionTile));
    final emailSurface = Theme.of(tester.element(originalEmail)).colorScheme;
    expect(disclosure.collapsedBackgroundColor, emailSurface.surfaceContainer);
    expect(disclosure.backgroundColor, emailSurface.surfaceContainer);
    expect(bodyReads, 0);
    expect(sender, findsNothing);
    expect(body, findsNothing);
    await tester.tap(originalEmail);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      body,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(bodyReads, 1);
    expect(body, findsOneWidget);
    expect(
      tester.getTopLeft(sender).dy,
      lessThan(tester.getTopLeft(subject).dy),
    );
    expect(
      tester.getTopLeft(bodyLabel).dy - tester.getBottomLeft(subject).dy,
      greaterThan(
        tester.getTopLeft(subject).dy - tester.getBottomLeft(sender).dy,
      ),
    );
    expect(
      tester.getTopLeft(body).dy - tester.getBottomLeft(bodyLabel).dy,
      greaterThan(0),
    );
    expect(find.text('Card payment'), findsNothing);
    await tester.ensureVisible(originalEmail);
    await tester.pumpAndSettle();
    await tester.tap(originalEmail);
    await tester.pumpAndSettle();
    expect(body, findsNothing);
    await tester.ensureVisible(originalEmail);
    await tester.pumpAndSettle();
    await tester.tap(originalEmail);
    await tester.pumpAndSettle();
    expect(bodyReads, 1);
    expect(body, findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, 550));
    await tester.pumpAndSettle();
    final description = find.widgetWithText(
      TextFormField,
      'Description (optional)',
    );
    await tester.ensureVisible(description);
    await tester.pumpAndSettle();
    await tester.enterText(description, 'Books for class');
    final category = find.byType(DropdownButtonFormField<TransactionCategory>);
    await tester.ensureVisible(category);
    await tester.pumpAndSettle();
    await tester.tap(category);
    await tester.pumpAndSettle();
    final dailyConsumables = find.text('Daily Consumables').hitTestable();
    await tester.scrollUntilVisible(
      dailyConsumables,
      -150,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(dailyConsumables);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(transactions['receipt-to-delete']?['category'], 'others');
    expect(
      find.text('The transaction could not be saved. Try again.'),
      findsOneWidget,
    );
    expect(
      logs,
      contains(startsWith('Cointrail ERROR transaction.update_failed')),
    );

    failUpdate = false;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      transactions['receipt-to-delete']?['description'],
      'Books for class',
    );
    final reloaded = await const CointrailStore().transactions();
    expect(
      reloaded.singleWhere((txn) => txn.hash == 'receipt-to-delete').category,
      TransactionCategory.dailyConsumables,
    );
    expect(logs, contains(startsWith('Cointrail INFO transaction.updated')));
    final categoryLogs = logs.where(
      (line) => line.startsWith('Cointrail DEBUG transaction.update_started'),
    );
    expect(categoryLogs, hasLength(2));
    expect(categoryLogs, everyElement(contains('"categoryChanged":true')));
    expect(logs.join('\n'), isNot(contains('daily_consumables')));
    expect(logs.join('\n'), isNot(contains('Daily Consumables')));
    expect(edit, findsOneWidget);
    expect(find.text('Books for class'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(find.text('Books for class'), findsOneWidget);
    await tester.tap(find.text('Books for class'));
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(body, findsNothing);
    expect(bodyReads, 1);
    final delete = find.text('Delete transaction');
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Remove the 80.00 transaction for Not Available?'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(transactions, hasLength(2));

    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    final failureLog = logs.singleWhere(
      (line) => line.startsWith('Cointrail ERROR transaction.delete_failed'),
    );
    expect(failureLog, contains('PlatformException'));
    expect(failureLog, contains('"code":"storage_error"'));
    expect(failureLog, isNot(contains('Private transaction information')));
    expect(logs.join('\n'), isNot(contains('receipt-to-delete')));
    expect(transactions, hasLength(2));
    expect(find.text('Edit Transaction'), findsOneWidget);

    failDelete = false;
    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(transactions.keys, ['other-receipt']);
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(logs, contains(startsWith('Cointrail INFO transaction.deleted')));
    expect(find.text('Books for class'), findsNothing);
    expect(find.text('Grocer'), findsOneWidget);
    expect(find.text('120.00'), findsNothing);
    expect(cardAmount('Grocer', '40.00'), findsOneWidget);
    expect(cardAmount('Total Spends', '40.00'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp(r'Daily expenditure 40\.00$')),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grocer'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      originalEmail,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(bodyReads, 1);
    await tester.tap(originalEmail);
    await tester.pumpAndSettle();
    expect(bodyReads, 2);
    expect(find.text('Email body unavailable.'), findsOneWidget);
  });

  testWidgets('Retries category changes from the selection and view page', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(420, 800);
    addTearDown(tester.view.reset);
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);

    final now = DateTime.now();
    final date = DateTime(now.year, now.month, now.day, 12);
    Map<String, Object?> transaction(String hash, String category) => {
      'hash': hash,
      'merchant': 'Bookshop',
      'amountMinor': 8000,
      'occurredAtUtcUs': date.microsecondsSinceEpoch,
      'direction': 'debit',
      'paymentMode': 'credit_card',
      'category': category,
      'description': 'Description for $hash',
      'paymentInstrument': 'Card',
      'captureMetadata': jsonEncode({
        'subject': 'Receipt',
        'sender': 'bank@example.test',
        'ruleName': 'Card payment',
        'ruleId': 'rule-1',
      }),
    };

    const selected = ['receipt', 'manual:purchase'];
    const unselected = 'other-receipt';
    final original = {
      selected.first: transaction(selected.first, 'shopping'),
      selected.last: transaction(selected.last, 'daily_consumables'),
      unselected: transaction(unselected, 'others'),
    };
    final stored = original.map((hash, row) => MapEntry(hash, Map.of(row)));
    final writes = <Map<String, Object?>>[];
    var failWrite = true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      switch (call.method) {
        case 'listValues':
          return <String>[];
        case 'listTransactions':
          return stored.values.toList();
        case 'updateTransactionCategories':
          final fields = (call.arguments as Map).cast<String, Object?>();
          writes.add(fields);
          if (failWrite) {
            throw PlatformException(code: 'storage_error');
          }
          for (final hash in fields['hashes'] as List) {
            stored[hash]!['category'] = fields['category'];
          }
          return null;
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    Finder row(String hash) => find.byKey(ValueKey(hash));
    Finder inRow(String hash, Finder finder) =>
        find.descendant(of: row(hash), matching: finder);
    final changeCategory = find.byTooltip('Change category');

    Future<void> chooseGroceries() async {
      await tester.tap(changeCategory);
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      expect(
        find.descendant(of: sheet, matching: find.text('Change category')),
        findsOneWidget,
      );
      await tester.tap(
        find.descendant(of: sheet, matching: find.text('Groceries')),
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    await tester.longPress(row(selected.first));
    await tester.pumpAndSettle();
    await tester.tap(row(selected.last));
    await tester.pumpAndSettle();
    await chooseGroceries();

    const logFields = '{"count":2,"categoryId":"groceries"';
    expect(
      logs,
      containsAllInOrder([
        'Cointrail DEBUG transaction.change_category_started $logFields}',
        startsWith(
          'Cointrail ERROR transaction.change_category_failed $logFields,',
        ),
      ]),
    );
    expect(writes, hasLength(1));
    expect(stored, original);
    expect(inRow(selected.first, find.text('Shopping')), findsOneWidget);
    expect(
      inRow(selected.last, find.text('Daily Consumables')),
      findsOneWidget,
    );
    for (final hash in selected) {
      expect(
        tester.widget<Checkbox>(inRow(hash, find.byType(Checkbox))).value,
        isTrue,
      );
    }
    expect(
      find.text(
        'The selected transactions’ category could not be changed. Try again.',
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    failWrite = false;
    await chooseGroceries();

    expect(
      logs,
      contains('Cointrail INFO transaction.category_changed $logFields}'),
    );
    expect(logs.join('\n'), isNot(contains('Bookshop')));
    expect(writes, hasLength(2));
    for (final write in writes) {
      expect(write.keys, unorderedEquals(['hashes', 'category']));
      expect(write['hashes'], unorderedEquals(selected));
      expect(write['category'], 'groceries');
    }
    expect(changeCategory, findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    for (final hash in selected) {
      expect(stored[hash], {...original[hash]!, 'category': 'groceries'});
      expect(inRow(hash, find.text('Groceries')), findsOneWidget);
    }
    expect(stored[unselected], original[unselected]);
    expect(inRow(unselected, find.text('Others')), findsOneWidget);

    failWrite = true;
    writes.clear();
    final beforeView = stored.map((hash, row) => MapEntry(hash, Map.of(row)));
    final viewCategory = find.byType(DropdownButton<TransactionCategory>);
    TransactionCategory? shownCategory() =>
        tester.widget<DropdownButton<TransactionCategory>>(viewCategory).value;
    Future<void> chooseShopping() async {
      await tester.tap(viewCategory);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Shopping').hitTestable());
      await tester.pumpAndSettle();
    }

    await tester.tap(row(unselected));
    await tester.pumpAndSettle();
    expect(shownCategory(), TransactionCategory.others);
    await chooseShopping();

    const viewWrite = {
      'hashes': [unselected],
      'category': 'shopping',
    };
    expect(writes, [viewWrite]);
    expect(stored, beforeView);
    expect(shownCategory(), TransactionCategory.others);
    expect(
      find.text('The transaction’s category could not be changed. Try again.'),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    failWrite = false;
    await chooseShopping();
    expect(writes, [viewWrite, viewWrite]);
    expect(stored, {
      ...beforeView,
      unselected: {...original[unselected]!, 'category': 'shopping'},
    });
    expect(shownCategory(), TransactionCategory.shopping);
    expect(find.byTooltip('Edit transaction'), findsOneWidget);
    expect(find.text('Edit Transaction'), findsNothing);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(inRow(unselected, find.text('Shopping')), findsOneWidget);
    for (final hash in selected) {
      expect(inRow(hash, find.text('Groceries')), findsOneWidget);
    }
  });

  testWidgets('Closes the dialog and menu on Back before the selection', (
    tester,
  ) async {
    final exits = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits.add(call.method);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' => <String>[],
        'listTransactions' => [
          {
            'hash': 'receipt',
            'merchant': 'Bookshop',
            'amountMinor': 8000,
            'occurredAtUtcUs': DateTime.now().microsecondsSinceEpoch,
            'direction': 'debit',
            'paymentMode': 'others',
            'category': 'others',
            'description': '',
            'captureMetadata': jsonEncode({
              'subject': 'Receipt',
              'sender': 'bank@example.test',
              'ruleName': 'Card payment',
            }),
          },
        ],
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );
    Future<void> goBack() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    void expectSelected() {
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
      expect(find.byTooltip('Delete'), findsOneWidget);
      expect(exits, isEmpty);
    }

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Bookshop'));
    await tester.pumpAndSettle();
    expectSelected();

    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await goBack();
    expect(find.byType(AlertDialog), findsNothing);
    expectSelected();

    await tester.tap(find.byTooltip('App menu'));
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
    await goBack();
    expect(find.byType(Drawer), findsNothing);
    expectSelected();

    await goBack();
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byTooltip('Delete'), findsNothing);
    expect(exits, isEmpty);

    await goBack();
    expect(exits, hasLength(1));
  });

  testWidgets(
    'Connects an Other mailbox and creates a rule from an inbox email',
    (tester) async {
      final rows = <String, String>{};
      final secrets = <String, String>{};
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
        final args = (call.arguments as Map?) ?? const {};
        switch (call.method) {
          case 'listValues':
            return [
              for (final row in rows.entries)
                if (row.key.startsWith(args['prefix'] as String)) row.value,
            ];
          case 'listTransactions':
            return <String>[];
          case 'inboxCacheDirectory':
            return null;
          case 'writeValue':
            rows[args['key'] as String] = args['value'] as String;
            return null;
          case 'writeSecret':
            secrets[args['id'] as String] = args['password'] as String;
            return null;
          case 'readSecret':
            return secrets[args['id'] as String];
          default:
            throw StateError('Unexpected storage request: ${call.method}');
        }
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
      );

      final rejectFirstLogin = Completer<void>();
      final commands = <List<String>>[];
      await tester.pumpWidget(
        MyApp(
          openImapSession: (account, password, {onProgress}) {
            expect(account.host, 'imap.example.test');
            expect(account.port, 993);
            final firstAttempt = commands.isEmpty;
            expect(
              password,
              firstAttempt ? 'invalid-password' : 'test-password',
            );
            final currentCommands = <String>[];
            commands.add(currentCommands);
            return _imapSession(
              account,
              password,
              currentCommands,
              onProgress: onProgress,
              rejectLogin: firstAttempt ? rejectFirstLogin.future : null,
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connect mailbox'));
      await tester.pumpAndSettle();
      expect(find.text('Gmail'), findsOneWidget);
      for (final (label, logo) in [
        ('Gmail', find.byType(Image)),
        ('Outlook', find.byIcon(Icons.mail)),
        ('Other', find.byIcon(Icons.mail_outline)),
      ]) {
        final row = find.widgetWithText(ListTile, label);
        expect(find.descendant(of: row, matching: logo), findsOneWidget);
        expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
      }
      await tester.tap(find.text('Other'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connect'));
      await tester.pump();
      expect(
        find.text('Check the highlighted fields and try again.'),
        findsOneWidget,
      );
      expect(commands, isEmpty);

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'imap.example.test');
      await tester.enterText(fields.at(2), 'me@example.test');
      await tester.enterText(fields.at(3), 'invalid-password');
      await tester.tap(find.text('Connect'));
      await tester.pump();
      expect(find.text('Signing in…'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Connecting…'), findsOneWidget);

      rejectFirstLogin.complete();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('The IMAP server rejected sign-in.'),
        findsOneWidget,
      );
      expect(secrets, isEmpty);
      await tester.enterText(fields.at(3), 'test-password');
      await tester.pumpAndSettle();
      expect(
        find.textContaining('The IMAP server rejected sign-in.'),
        findsNothing,
      );
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
      expect(find.text('Add IMAP mailbox'), findsNothing);
      expect(_homeTitle('Transactions'), findsOneWidget);
      expect(find.text('Connect mailbox'), findsNothing);
      await _openEmailRules(tester);
      await tester.tap(find.text('Create & test rules'));
      await tester.pumpAndSettle();
      expect(find.text('me@example.test · imap.example.test'), findsOneWidget);
      expect(find.text('An IMAP receipt'), findsOneWidget);
      expect(secrets.values, ['test-password']);
      expect(commands[1], ['LOGIN', 'EXAMINE INBOX']);
      expect(
        commands.skip(2).expand((session) => session),
        contains('UID SEARCH ALL'),
      );
      final cursor = jsonDecode(rows['cursor/${secrets.keys.single}']!) as Map;
      expect(cursor['token'], '18');

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Email rules'), findsOneWidget);

      await tester.tap(find.text('Create & test rules'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('An IMAP receipt'));
      await tester.pump();
      await tester.runAsync(() async {
        // IMAP message parsing runs in an isolate outside the widget test clock.
        final preview = find.text('Test rules');
        final timeout = Stopwatch()..start();
        while (preview.evaluate().isEmpty &&
            timeout.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('Test rules'), findsOneWidget);
      await tester.tap(find.text('Create rule'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Test rules'), findsOneWidget);

      await tester.tap(find.text('Create rule'));
      await tester.pumpAndSettle();
      await _labelRuleWord(tester, '50', RuleField.amount);
      await _labelRuleWord(tester, 'Acme', RuleField.merchant);
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(find.text('Email rules'), findsOneWidget);
      expect(find.text('An IMAP receipt'), findsOneWidget);
      expect(find.text('Test rules'), findsNothing);
      final saved = (await const CointrailStore().rules()).single;
      expect(saved.sample.message.header.subject, 'An IMAP receipt');
      expect(saved.match(saved.sample.message)?.merchant, 'Acme');
    },
  );

  testWidgets('Follows the system by default and remembers theme overrides', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);

    final rows = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      switch (call.method) {
        case 'listValues':
          final prefix = call.arguments['prefix'] as String;
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(prefix)) row.value,
          ];
        case 'listTransactions':
          return <String>[];
        case 'writeValue':
          rows[call.arguments['key'] as String] =
              call.arguments['value'] as String;
          return null;
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    Brightness appearance() =>
        Theme.of(tester.element(find.byType(AppBar))).brightness;

    Future<void> choose(String option) async {
      await tester.tap(find.byTooltip('Appearance'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<ThemeMode>, option),
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.dark);
    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.light);

    await choose('Dark');
    expect(appearance(), Brightness.dark);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.dark);

    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    await choose('Light');
    expect(appearance(), Brightness.light);
    await choose('System default');
    expect(appearance(), Brightness.dark);
    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.light);
  });

  testWidgets('Uses neutral greys with readable text in dark mode', (
    tester,
  ) async {
    final theme = await _storedTheme(tester, ThemeMode.dark);
    final colors = theme.colorScheme;
    expect(theme.brightness, Brightness.dark);
    expect(theme.scaffoldBackgroundColor, const Color(0xff1a1a1a));
    expect(colors.surface, const Color(0xff1a1a1a));
    expect(colors.surfaceContainerLowest, const Color(0xff2c2c2c));
    expect(colors.surfaceContainerLow, const Color(0xff2c2c2c));
    expect(colors.surfaceContainer, const Color(0xff323232));
    expect(colors.surfaceContainerHigh, const Color(0xff383838));
    expect(colors.surfaceContainerHighest, const Color(0xff424242));
    expect(colors.outlineVariant, const Color(0xff505050));
    _expectAddMatchesAppIcon(tester);

    for (final text in [colors.onSurface, colors.onSurfaceVariant]) {
      for (final surface in [
        colors.surface,
        colors.surfaceContainerLowest,
        colors.surfaceContainerLow,
        colors.surfaceContainer,
        colors.surfaceContainerHigh,
        colors.surfaceContainerHighest,
      ]) {
        final contrast =
            (text.computeLuminance() + 0.05) /
            (surface.computeLuminance() + 0.05);
        expect(
          contrast,
          greaterThanOrEqualTo(4.5),
          reason: '$text on $surface',
        );
      }
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          appBar: AppBar(),
          body: ListView(children: const [SizedBox(height: 2000)]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Color appBarColor() => tester
        .widget<PhysicalModel>(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(PhysicalModel),
          ),
        )
        .color;
    expect(appBarColor(), const Color(0xff1a1a1a));
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(appBarColor(), const Color(0xff323232));
  });

  testWidgets('Keeps the existing colours in light mode', (tester) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);

    final theme = await _storedTheme(tester, ThemeMode.light);
    final colors = theme.colorScheme;
    expect(theme.brightness, Brightness.light);
    expect(colors.primary, const Color(0xff1565c0));
    expect(colors.surface, const Color(0xfff7f9fd));
    expect(theme.scaffoldBackgroundColor, const Color(0xfff7f9fd));
    expect(colors.surfaceContainerLow, Colors.white);
    _expectAddMatchesAppIcon(tester);
  });

  testWidgets('Shows Transactions and offers to connect the first mailbox', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' || 'listTransactions' => <String>[],
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(find.text('Connect mailbox'), findsOneWidget);
    expect(find.text('Inbox'), findsNothing);
    final navigation = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(navigation.selectedIndex, 0);
    expect(
      navigation.labelBehavior,
      NavigationDestinationLabelBehavior.alwaysHide,
    );
    for (final label in ['Transactions', 'Analytics']) {
      expect(
        find.descendant(
          of: _homeDestination(label),
          matching: find.byWidgetPredicate(
            (widget) => widget is Tooltip && widget.message == label,
          ),
        ),
        findsOneWidget,
      );
    }
    expect(find.bySemanticsLabel(RegExp('Analytics')), findsOneWidget);
    expect(find.text('Capture transactions'), findsNothing);
  });

  testWidgets('Floats the full-width home navigation over both tabs', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 730);
    addTearDown(tester.view.reset);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final now = DateTime.now();
    final date = DateTime(now.year, now.month, 1, 12);
    const categories = [
      'shopping',
      'groceries',
      'food_and_dining',
      'transportation',
      'fuel',
      'rent',
    ];
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' => <String>[],
        'listTransactions' => [
          for (var index = 0; index < 10; index++)
            {
              'hash': 'manual:shop-$index',
              'merchant': index == 0 ? 'Bookshop' : 'Shop $index',
              'amountMinor': 100,
              'occurredAtUtcUs': date.microsecondsSinceEpoch - index,
              'direction': 'debit',
              'paymentMode': 'cash',
              'category': categories[index % categories.length],
              'description': '',
              'captureMetadata': jsonEncode({
                'subject': '',
                'sender': '',
                'ruleName': '',
              }),
            },
        ],
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    final pill = find.byType(NavigationBar);
    final add = find.byType(FloatingActionButton);
    final list = find.byType(CustomScrollView);
    void expectSelectedColors(String label) {
      final colors = Theme.of(tester.element(pill)).colorScheme;
      final bar = tester.widget<NavigationBar>(pill);
      final selected =
          bar.destinations[bar.selectedIndex] as NavigationDestination;
      expect(selected.label, label);
      expect(bar.indicatorColor, colors.primary);
      expect((selected.selectedIcon as Icon).color, colors.onPrimary);
    }

    ScrollPosition scrollPosition() => tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;

    expectSelectedColors('Transactions');
    expect(
      find.ancestor(
        of: pill,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Material &&
              widget.shape is StadiumBorder &&
              widget.elevation == 6,
        ),
      ),
      findsOneWidget,
    );
    expect(tester.widget<FloatingActionButton>(add).tooltip, 'Add transaction');
    final addBeforeInset = tester.getRect(add);
    final pillBeforeInset = tester.getRect(pill);
    tester.view
      ..padding = const FakeViewPadding(bottom: 24)
      ..viewPadding = const FakeViewPadding(bottom: 24);
    await tester.pumpAndSettle();

    final transactionsPill = tester.getRect(pill);
    final addRect = tester.getRect(add);
    expect(transactionsPill.left, 16);
    expect(transactionsPill.right, 360 - 16);
    expect(transactionsPill.height, 48);
    expect(addRect.size, const Size.square(56));
    expect(transactionsPill.bottom, pillBeforeInset.bottom - 24);
    expect(addRect.bottom, addBeforeInset.bottom - 24);
    expect(addRect.bottom, lessThan(transactionsPill.top));
    expect(addRect.right, transactionsPill.right);
    expect(tester.getRect(list).bottom, greaterThan(transactionsPill.bottom));

    tester.view.physicalSize = const Size(1200, 730);
    await tester.pumpAndSettle();
    final widePill = tester.getRect(pill);
    final wideAdd = tester.getRect(add);
    expect(widePill.width, 760 - 32);
    expect(widePill.center.dx, 600);
    expect(wideAdd.right, widePill.right);
    expect(
      widePill.top - wideAdd.bottom,
      transactionsPill.top - addRect.bottom,
    );
    tester.view.physicalSize = const Size(360, 730);
    await tester.pumpAndSettle();

    final search = find.byType(TextField);
    await tester.tap(search);
    tester.view
      ..padding = const FakeViewPadding()
      ..viewInsets = const FakeViewPadding(bottom: 330);
    await tester.pumpAndSettle();
    expect(tester.getRect(search).bottom, lessThan(400));
    expect(tester.getRect(list).bottom, lessThanOrEqualTo(400));
    expect(tester.takeException(), isNull);
    FocusManager.instance.primaryFocus?.unfocus();
    tester.view
      ..resetViewInsets()
      ..padding = const FakeViewPadding(bottom: 24);
    await tester.pumpAndSettle();

    final messengerState = ScaffoldMessenger.of(tester.element(pill));
    messengerState.showSnackBar(
      const SnackBar(
        content: Text('Footer notice'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(SnackBar)).bottom,
      lessThanOrEqualTo(tester.getRect(add).top),
    );
    messengerState.hideCurrentSnackBar();
    await tester.pumpAndSettle();

    final transactionsScroll = scrollPosition();
    expect(transactionsScroll.maxScrollExtent, greaterThan(0));
    transactionsScroll.jumpTo(transactionsScroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byKey(const ValueKey('manual:shop-9'))).bottom,
      lessThan(addRect.top),
    );
    expect(tester.getRect(pill), transactionsPill);
    transactionsScroll.jumpTo(0);
    await tester.pumpAndSettle();

    final listBottom = tester.getRect(list).bottom;
    await tester.longPress(find.text('Bookshop'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Cancel'), findsOneWidget);
    expect(
      tester.getRect(find.byType(FloatingActionPill)).bottom,
      lessThanOrEqualTo(transactionsPill.top - 8),
    );
    expect(add, findsNothing);
    expect(tester.getRect(pill), transactionsPill);
    expect(tester.getRect(list).bottom, listBottom);

    await tester.tap(_homeDestination('Analytics'));
    await tester.pumpAndSettle();
    expect(_homeTitle('Analytics'), findsOneWidget);
    expectSelectedColors('Analytics');
    expect(add, findsNothing);
    expect(tester.getRect(list).bottom, greaterThan(transactionsPill.bottom));
    final analyticsScroll = scrollPosition();
    expect(analyticsScroll.maxScrollExtent, greaterThan(0));
    analyticsScroll.jumpTo(analyticsScroll.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.widgetWithText(TextButton, 'Show more')).bottom,
      lessThan(transactionsPill.top),
    );
    expect(tester.getRect(pill), transactionsPill);

    final rentCard = find.widgetWithText(Card, 'Rent');
    expect(rentCard, findsNothing);
    tester.semantics.tap(find.semantics.byLabel('Rent, 10.0%'));
    await tester.pumpAndSettle();

    expect(
      tester.getRect(rentCard).bottom,
      lessThanOrEqualTo(transactionsPill.top),
    );
  });

  testWidgets('Analytics loads on demand and updates when selected', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final summaries = logs.where(
      (line) =>
          line.startsWith('Cointrail DEBUG analytics.summary_recomputed '),
    );
    final now = DateTime.now();
    final previousMonth = DateTime(now.year, now.month - 1, 15);
    Map<String, Object?> transaction(String hash, DateTime date, int amount) =>
        {
          'hash': hash,
          'merchant': 'Private merchant',
          'amountMinor': amount,
          'occurredAtUtcUs': date.microsecondsSinceEpoch,
          'direction': 'debit',
          'paymentMode': 'cash',
          'category': 'groceries',
          'description': '',
          'captureMetadata': jsonEncode({
            'subject': '',
            'sender': '',
            'ruleName': '',
          }),
        };
    final previous = transaction('manual:previous', previousMonth, 4560);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' => <String>[],
        'listTransactions' => [
          transaction('manual:current', now, 1234),
          previous,
        ],
        'inboxCacheDirectory' => null,
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    messenger.setMockMethodCallHandler(
      AndroidMailSync.channel,
      (call) async => switch (call.method) {
        'schedule' => null,
        'request' => {'failures': <String>[]},
        _ => throw StateError('Unexpected sync request: ${call.method}'),
      },
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(CointrailStore.channel, null);
      messenger.setMockMethodCallHandler(AndroidMailSync.channel, null);
    });

    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> syncAmount(int minor) async {
      previous['amountMinor'] = minor;
      await messenger.handlePlatformMessage(
        AndroidMailSync.channel.name,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('completed'),
        ),
        (_) {},
      );
      await tester.pumpAndSettle();
    }

    Finder total(String amount) => find.descendant(
      of: find.widgetWithText(Card, 'Total expenses'),
      matching: find.text(amount),
    );

    await tester.pumpWidget(const MyApp(androidSync: true));
    await tester.pumpAndSettle();
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(summaries, isEmpty);

    final analytics = _homeDestination('Analytics');
    final transactions = _homeDestination('Transactions');
    await tap(analytics);
    expect(_homeTitle('Analytics'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(find.byTooltip('Add transaction').hitTestable(), findsNothing);
    expect(total('12.34'), findsOneWidget);
    expect(summaries, hasLength(1));

    final dateFilter = find.byTooltip('Filter by date').hitTestable();
    await tap(dateFilter);
    await tap(find.widgetWithText(CheckedPopupMenuItem<void>, 'Last month'));
    expect(total('45.60'), findsOneWidget);
    expect(summaries, hasLength(2));

    await tap(transactions);
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(
      _transactionsView(tester).filter.period,
      TransactionPeriod.currentMonth,
    );
    await syncAmount(7890);
    expect(summaries, hasLength(2));

    await tap(analytics);
    expect(
      find.descendant(of: dateFilter, matching: find.text('Last month')),
      findsOneWidget,
    );
    expect(total('78.90'), findsOneWidget);
    expect(summaries, hasLength(3));

    await tap(transactions);
    await tap(analytics);
    expect(summaries, hasLength(3));

    await syncAmount(9021);
    expect(total('90.21'), findsOneWidget);
    expect(summaries, hasLength(4));
    expect(
      logs.where((line) => line.contains('analytics.')),
      everyElement(isNot(contains('Private merchant'))),
    );
  });

  testWidgets('Opens exact analytics transactions and resets them on Back', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(700, 1000);
    addTearDown(tester.view.reset);

    Map<String, Object?> transaction(
      String hash,
      String merchant,
      int amount, {
      int day = 6,
      int hour = 12,
      String direction = 'debit',
      String mode = 'upi',
      String category = 'groceries',
      String? instrument = 'Blue card',
      String description = '',
    }) => {
      'hash': hash,
      'merchant': merchant,
      'amountMinor': amount,
      'occurredAtUtcUs': DateTime(2026, 1, day, hour).microsecondsSinceEpoch,
      'direction': direction,
      'paymentMode': mode,
      'category': category,
      'paymentInstrument': instrument,
      'description': description,
      'captureMetadata': jsonEncode({
        'subject': '',
        'sender': '',
        'ruleName': '',
      }),
    };

    final transactions = [
      transaction('first', 'Cafe', 1400, day: 5, hour: 0),
      transaction(
        'last',
        ' cafe ',
        2300,
        day: 7,
        hour: 23,
        instrument: ' blue CARD ',
      ),
      transaction(
        'similar-name',
        'Cafe Annex',
        2800,
        mode: 'cash',
        category: 'food_and_dining',
        instrument: 'Blue card backup',
      ),
      transaction(
        'description-match',
        'Library',
        500,
        category: 'education',
        instrument: 'Blue card backup',
        description: 'Cafe gift',
      ),
      transaction(
        'unavailable',
        RuleValues.unavailableMerchant,
        600,
        mode: 'cash',
        category: 'education',
        instrument: null,
      ),
      transaction(
        'blank',
        '',
        700,
        mode: 'cash',
        category: 'education',
        instrument: ' ',
      ),
      transaction(
        'literal-name',
        'Not Available',
        800,
        mode: 'cash',
        category: 'education',
        instrument: 'Gray card',
      ),
      transaction(
        'credit',
        'Cafe',
        5100,
        direction: 'credit',
        category: 'others',
      ),
      transaction('before-range', 'Cafe', 6100, day: 4, hour: 23),
      transaction('after-range', 'Cafe', 7100, day: 8, hour: 0),
    ];
    final settings = _sampleSavedFilters(defaultId: 'income');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var exits = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' =>
          call.arguments['prefix'] == 'settings/savedFilters'
              ? [jsonEncode(settings.toJson())]
              : <String>[],
        'listTransactions' => transactions,
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> openGroup(
      String grouping,
      String label, {
      String? amount,
    }) async {
      await tap(_homeDestination('Analytics'));
      await tap(find.byTooltip('Group by'));
      await tap(find.widgetWithText(CheckedPopupMenuItem<void>, grouping));
      final cardLabel = find.text(label);
      await tap(
        amount == null
            ? cardLabel
            : find.descendant(
                of: find.ancestor(
                  of: find.text(amount),
                  matching: find.widgetWithText(Card, label),
                ),
                matching: cardLabel,
              ),
      );
    }

    final search = find.byType(TextField);
    void expectTransactions({
      required Set<String> hashes,
      required String spends,
      String query = '',
      Set<TransactionCategory>? categories,
      Set<PaymentMode>? paymentModes,
    }) {
      expect(_homeTitle('Transactions'), findsOneWidget);
      expect(tester.widget<TextField>(search).controller!.text, query);
      final filter = _transactionsView(tester).filter;
      expect(filter.period, TransactionPeriod.dateRange);
      expect(filter.dates!.start, DateTime(2026, 1, 5));
      expect(filter.dates!.end, DateTime(2026, 1, 7));
      expect(filter.savedFilterId, isNull);
      expect(filter.options.direction, TransactionDirection.debit);
      expect(filter.options.categories, categories);
      expect(filter.options.paymentModes, paymentModes);
      expect(
        find.descendant(
          of: find.widgetWithText(Card, 'Total Spends'),
          matching: find.text(spends),
        ),
        findsOneWidget,
      );
      for (final transaction in transactions) {
        final hash = transaction['hash']! as String;
        expect(
          find.byKey(ValueKey(hash)),
          hashes.contains(hash) ? findsOneWidget : findsNothing,
        );
      }
    }

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(_transactionsView(tester).filter.savedFilterId, 'income');
    await tester.enterText(search, 'previous query');
    await tester.pumpAndSettle();

    await tap(_homeDestination('Analytics'));
    await tap(find.byTooltip('Filter by date').hitTestable());
    await tap(find.widgetWithText(CheckedPopupMenuItem<void>, 'Date range'));
    await tap(find.byTooltip('Switch to input'));
    final dates = find.descendant(
      of: find.byType(DateRangePickerDialog),
      matching: search,
    );
    await tester.enterText(dates.first, '01/05/2026');
    await tester.enterText(dates.last, '01/07/2026');
    await tap(find.text('Apply'));

    await openGroup('Category', 'Groceries');
    expectTransactions(
      hashes: {'first', 'last'},
      spends: '37.00',
      categories: {TransactionCategory.groceries},
    );
    await openGroup('Payment mode', 'UPI');
    expectTransactions(
      hashes: {'first', 'last', 'description-match'},
      spends: '42.00',
      paymentModes: {PaymentMode.upi},
    );
    await openGroup('Merchant', 'Cafe');
    expectTransactions(
      hashes: {'first', 'last'},
      spends: '37.00',
      query: 'Cafe',
    );
    await tester.enterText(search, 'cafe');
    await tester.pumpAndSettle();
    expectTransactions(
      hashes: {'first', 'last', 'similar-name', 'description-match'},
      spends: '70.00',
      query: 'cafe',
    );
    await openGroup('Merchant', 'Not Available', amount: '13.00');
    expectTransactions(
      hashes: {'unavailable', 'blank'},
      spends: '13.00',
      query: 'Not Available',
    );
    await openGroup('Payment instrument', 'Blue card');
    expectTransactions(
      hashes: {'first', 'last'},
      spends: '37.00',
      query: 'Blue card',
    );
    await openGroup('Payment instrument', 'Not Available');
    expectTransactions(
      hashes: {'unavailable', 'blank'},
      spends: '13.00',
      query: 'Not Available',
    );
    await tap(find.byTooltip('Clear transaction search'));
    expectTransactions(
      hashes: {
        'first',
        'last',
        'similar-name',
        'description-match',
        'unavailable',
        'blank',
        'literal-name',
      },
      spends: '91.00',
    );

    await openGroup('Merchant', 'Cafe');
    expectTransactions(
      hashes: {'first', 'last'},
      spends: '37.00',
      query: 'Cafe',
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(exits, 0);
    expect(_homeTitle('Analytics'), findsOneWidget);
    expect(find.text('Cafe'), findsOneWidget);
    final analyticsDate = tester.widget<TransactionDateFilter>(
      find.byType(TransactionDateFilter),
    );
    expect(analyticsDate.filter.dates!.start, DateTime(2026, 1, 5));
    expect(analyticsDate.filter.dates!.end, DateTime(2026, 1, 7));
    final resetFilter = _transactionsView(tester).filter;
    expect(resetFilter.period, TransactionPeriod.currentMonth);
    expect(resetFilter.dates, isNull);
    expect(resetFilter.savedFilterId, settings.defaultId);
    expect(resetFilter.options, settings.defaultFilter!.options);
    expect(resetFilter.query, isEmpty);
    expect(resetFilter.exactGroupSearch, isNull);

    await tap(_homeDestination('Transactions'));
    expect(_homeTitle('Transactions'), findsOneWidget);
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exits, 1);
  });

  testWidgets(
    'Restores tab scroll positions and scrolls the active list to top',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      final logs = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = previousDebugPrint);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        CointrailStore.channel,
        (call) async => switch (call.method) {
          'listValues' => <String>[],
          'listTransactions' => [
            for (var index = 0; index < 20; index++)
              {
                'hash': 'manual:$index',
                'merchant': 'Shop $index',
                'amountMinor': 100,
                'occurredAtUtcUs': DateTime.now().microsecondsSinceEpoch,
                'direction': 'debit',
                'paymentMode': 'others',
                'category': 'others',
                'description': '',
                'captureMetadata': jsonEncode({
                  'subject': 'Receipt',
                  'sender': 'bank@example.test',
                  'ruleName': 'Card payment',
                }),
              },
          ],
          _ => throw StateError('Unexpected storage request: ${call.method}'),
        },
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
      );
      await tester.pumpWidget(const MyApp());
      await tester.pumpAndSettle();
      expect(find.text('Cointrail'), findsNothing);
      final title = find.widgetWithText(TextButton, 'Transactions');
      expect(title, findsOneWidget);
      expect(tester.getSize(title).height, greaterThanOrEqualTo(48));
      final semantics = tester.ensureSemantics();
      expect(
        tester.getSemantics(title),
        isSemantics(
          label: 'Transactions',
          tooltip: 'Scroll to top',
          isButton: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      semantics.dispose();

      ScrollPosition position() =>
          PrimaryScrollController.of(tester.element(find.byType(AppBar)))
              .position;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      final scrolled = position().pixels;
      expect(scrolled, greaterThan(0));

      await tester.tap(_homeDestination('Analytics'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Group by'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<void>, 'Merchant'),
      );
      await tester.pumpAndSettle();
      final analyticsList = find.byWidgetPredicate(
        (widget) => widget is CustomScrollView && widget.controller != null,
      );
      final analyticsScroll = tester
          .widget<CustomScrollView>(analyticsList)
          .controller!;
      await tester.drag(analyticsList, const Offset(0, -200));
      await tester.pumpAndSettle();
      final analyticsScrolled = analyticsScroll.offset;
      expect(analyticsScrolled, greaterThan(0));

      await tester.tap(_homeDestination('Transactions'));
      await tester.pumpAndSettle();
      expect(position().pixels, scrolled);
      await tester.tap(_homeDestination('Analytics'));
      await tester.pumpAndSettle();
      expect(analyticsScroll.offset, analyticsScrolled);
      await tester.tap(_homeTitle('Analytics'));
      await tester.pumpAndSettle();
      expect(analyticsScroll.offset, 0);
      await tester.tap(_homeDestination('Transactions'));
      await tester.pumpAndSettle();
      expect(position().pixels, scrolled);

      await tester.tap(title);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(position().pixels, inExclusiveRange(0, scrolled));
      await tester.pumpAndSettle();
      expect(position().pixels, 0);
      expect(
        logs.where(
          (line) =>
              line.startsWith('Cointrail DEBUG transactions.scroll_to_top'),
        ),
        hasLength(1),
      );

      // The menu must not share the list's scroll controller.
      await tester.tap(find.byTooltip('App menu'));
      await tester.pumpAndSettle();
      expect(find.byType(Drawer), findsOneWidget);
      expect(position().pixels, 0);
    },
  );

  testWidgets('Fits the home header on a narrow screen with large text', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _storedTheme(tester, ThemeMode.light);

    expect(tester.takeException(), isNull);
    final title = tester.getRect(_homeTitle('Transactions'));
    expect(
      title.left,
      greaterThanOrEqualTo(tester.getRect(find.byTooltip('App menu')).right),
    );
    expect(
      title.right,
      lessThanOrEqualTo(
        tester.getRect(find.byTooltip('Reload all mailboxes')).left,
      ),
    );
    expect(
      tester.getRect(find.byTooltip('Appearance')).right,
      lessThanOrEqualTo(320),
    );
  });

  testWidgets(
    'Scans the selected mailbox and sent dates without switching the inbox',
    (tester) async {
      const account = MailboxAccount.imap(
        id: 'primary',
        host: 'imap.example.test',
        port: 993,
        username: 'me@example.test',
      );
      const otherAccount = MailboxAccount.imap(
        id: 'secondary',
        host: 'imap.example.test',
        port: 993,
        username: 'other@example.test',
      );
      final sample = demoMessages.first;
      TextMark select(String value, RuleField field) {
        final start = sample.body.indexOf(value);
        return TextMark(start, start + value.length, field);
      }

      final rule = MailRule.fromSample(
        name: 'Card payment',
        sample: sample,
        marks: [
          select('280.00', RuleField.amount),
          select('Northstar Coffee', RuleField.merchant),
        ],
      );
      final rows = {
        'account/${account.id}': jsonEncode(account.toJson()),
        'cursor/${account.id}': jsonEncode(
          const InboxCursor(generation: '2', token: '18').toJson(),
        ),
        'account/${otherAccount.id}': jsonEncode(otherAccount.toJson()),
        'cursor/${otherAccount.id}': jsonEncode(
          const InboxCursor(generation: '2', token: '18').toJson(),
        ),
        'rule/${rule.id}': jsonEncode(rule.toJson()),
      };
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
        if (call.method == 'deleteValue') {
          rows.remove(call.arguments['key'] as String);
          return null;
        }
        if (call.method == 'writeValue') {
          rows[call.arguments['key'] as String] =
              call.arguments['value'] as String;
          return null;
        }
        return switch (call.method) {
          'listValues' => [
            for (final row in rows.entries)
              if (row.key.startsWith(call.arguments['prefix'] as String))
                row.value,
          ],
          'listTransactions' => <String>[],
          'inboxCacheDirectory' => null,
          'readSecret' => 'test-password',
          'deleteSecret' => null,
          _ => throw StateError('Unexpected storage request: ${call.method}'),
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
      );
      final searched = Completer<void>();
      final releaseSearch = Completer<void>();
      final commands = <String, List<String>>{};
      await tester.pumpWidget(
        MyApp(
          openImapSession: (account, password, {onProgress}) => _imapSession(
            account,
            password,
            commands.putIfAbsent(account.id, () => []),
            onProgress: onProgress,
            onDateSearch: () async {
              if (searched.isCompleted) return false;
              searched.complete();
              await releaseSearch.future;
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final dateFilter = find.byTooltip('Filter by date');
      final filters = find.byTooltip('Filter transactions');
      await tester.tap(dateFilter);
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<void>, 'Last month'),
      );
      await tester.pumpAndSettle();
      await tester.tap(filters);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Debit'));
      await tester.tap(find.byTooltip('Apply filters'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'coffee');
      await tester.pumpAndSettle();
      await tester.tap(_homeDestination('Analytics'));
      await tester.pumpAndSettle();
      expect(_homeTitle('Analytics'), findsOneWidget);
      await _openEmailRules(tester);
      await tester.tap(find.text('Scan mailbox'));
      await tester.pumpAndSettle();
      final scanDialog = find.widgetWithText(AlertDialog, 'Scan mailbox');
      expect(scanDialog, findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(scanDialog, findsNothing);
      expect(find.text('Email rules'), findsOneWidget);
      expect(searched.isCompleted, isFalse);

      await tester.tap(find.text('Scan mailbox'));
      await tester.pumpAndSettle();
      final mailbox = find.descendant(
        of: scanDialog,
        matching: find.byType(DropdownMenu<MailboxAccount>),
      );
      await tester.tap(mailbox);
      await tester.pumpAndSettle();
      final otherMailboxLabel =
          '${otherAccount.username} · ${otherAccount.host}';
      await tester.tap(find.text(otherMailboxLabel).hitTestable().last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Email date range'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Switch to input'));
      await tester.pumpAndSettle();
      final rangeFields = find.descendant(
        of: find.byType(DateRangePickerDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(rangeFields.first, '06/01/2025');
      await tester.enterText(rangeFields.last, '06/02/2025');
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(searched.isCompleted, isTrue);
      final progress = find.text('Searching for emails…');
      expect(progress, findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Email rules'), findsOneWidget);
      expect(
        commands[otherAccount.id]!.where(
          (command) => command.contains('SENTSINCE'),
        ),
        [
          'UID SEARCH SENTSINCE 31-May-2025 SENTBEFORE 4-Jun-2025 '
              'FROM "alerts@harborbank.example"',
        ],
      );
      expect(
        (commands[account.id] ?? []).any(
          (command) => command.contains('SENTSINCE'),
        ),
        isFalse,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(progress, findsNothing);
      expect(_homeTitle('Analytics'), findsOneWidget);
      await tester.tap(find.byTooltip('App menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Email rules'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(progress, findsOneWidget);

      releaseSearch.complete();
      await tester.pumpAndSettle();
      const summary = '0 transactions added';
      expect(find.widgetWithText(SnackBar, summary), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Email rules'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(_homeTitle('Analytics'), findsOneWidget);
      await tester.tap(_homeDestination('Transactions'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: dateFilter, matching: find.text('Last month')),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextField, 'coffee'), findsOneWidget);
      await tester.tap(filters);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Debit'))
            .selected,
        isTrue,
      );
      await tester.tap(find.byTooltip('Apply filters'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text(summary), findsNothing);

      await _openEmailRules(tester);
      await tester.tap(find.text('Scan mailbox'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan'));
      await tester.pumpAndSettle();
      const error = 'The server could not complete the IMAP request.';
      final errorToast = find.widgetWithText(SnackBar, '$error\n$summary');
      expect(errorToast, findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Email rules'), findsOneWidget);
      expect(
        tester.widget<SnackBar>(errorToast).backgroundColor,
        Theme.of(tester.element(errorToast)).colorScheme.errorContainer,
      );

      await tester.tap(find.text('Create & test rules'));
      await tester.pumpAndSettle();
      expect(
        find.text('${account.username} · ${account.host}'),
        findsOneWidget,
      );
      expect(find.byTooltip('Refresh inbox'), findsOneWidget);
      expect(find.text('Capture transactions'), findsNothing);
      await tester.tap(find.byTooltip('Disconnect mailbox'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(find.text(otherMailboxLabel), findsOneWidget);
      expect(rows.containsKey('account/${account.id}'), isFalse);
    },
  );

  testWidgets('Edits a saved rule in place using its original email', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
    addTearDown(tester.view.resetPadding);
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);

    final sample = demoMessages.first;
    TextMark select(String text, RuleField field) {
      final start = sample.body.indexOf(text);
      return TextMark(start, start + text.length, field);
    }

    final rule = MailRule.fromSample(
      name: 'Card payments',
      sample: sample,
      marks: [
        select('280.00', RuleField.amount),
        select('Northstar Coffee', RuleField.merchant),
        select('•• 4821', RuleField.instrument),
        select('HB-10494', RuleField.ignore),
      ],
    );
    final rows = {'rule/${rule.id}': jsonEncode(rule)};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      switch (call.method) {
        case 'listValues':
          final prefix = call.arguments['prefix'] as String;
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(prefix)) row.value,
          ];
        case 'listTransactions':
          return <String>[];
        case 'writeValue':
          rows[call.arguments['key'] as String] =
              call.arguments['value'] as String;
          return null;
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('Rules'), findsNothing);
    expect(_homeTitle('Transactions'), findsOneWidget);
    final appMenu = find.byTooltip('App menu');
    await tester.tap(appMenu);
    await tester.pumpAndSettle();
    final drawer = find.byType(Drawer);
    expect(drawer, findsOneWidget);
    final drawerBounds = tester.getRect(drawer);
    final header = tester.getRect(find.byType(AppBar));
    expect(drawerBounds.left, header.left);
    expect(drawerBounds.top, header.bottom);
    expect(
      drawerBounds.bottom,
      tester.view.physicalSize.height / tester.view.devicePixelRatio,
    );
    expect(_homeTitle('Transactions').hitTestable(), findsOneWidget);
    expect(appMenu.hitTestable(), findsOneWidget);
    await tester.tap(appMenu);
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    await tester.tap(appMenu);
    await tester.pumpAndSettle();
    expect(drawer, findsOneWidget);

    Finder drawerItem(String label, IconData icon) {
      final item = find.descendant(
        of: drawer,
        matching: find.widgetWithText(ListTile, label),
      );
      final tile = tester.widget<ListTile>(item);
      expect(
        tile.leading,
        isA<Icon>().having((icon) => icon.icon, 'icon', icon),
      );
      expect(
        tile.trailing,
        isA<Icon>().having((icon) => icon.icon, 'icon', Icons.chevron_right),
      );
      return item;
    }

    final emailRules = drawerItem('Email rules', Icons.rule_outlined);
    final categoryRules = drawerItem('Category rules', Icons.category_outlined);
    drawerItem('Saved Filters', Icons.bookmark_outline);
    await tester.tap(emailRules);
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expect(find.textContaining(rule.id), findsNothing);
    await tester.tap(find.byTooltip('Edit Card payments'));
    await tester.pumpAndSettle();
    expect(find.text('Edit rule'), findsOneWidget);
    final idField = tester.widget<EditableText>(
      find.descendant(
        of: find.widgetWithText(TextFormField, 'Rule ID'),
        matching: find.byType(EditableText),
      ),
    );
    expect(idField.controller.text, rule.id);
    expect(idField.readOnly, isTrue);
    expect(find.byIcon(Icons.pan_tool_alt_outlined), findsOneWidget);
    expect(find.byTooltip('Remove Amount label'), findsOneWidget);
    expect(find.byTooltip('Remove Ignore text label'), findsOneWidget);
    final editorScroll = find.byType(Scrollable).first;
    final subject = find.byKey(const ValueKey('rule-sample-subject'));
    await tester.scrollUntilVisible(subject, 120, scrollable: editorScroll);
    expect(
      tester.widget<SelectableText>(subject).textSpan!.toPlainText(),
      sample.header.subject,
    );
    final body = find.byKey(const ValueKey('rule-sample-body'));
    await tester.scrollUntilVisible(body, 120, scrollable: editorScroll);
    final highlights = tester
        .widget<SelectableText>(body)
        .textSpan!
        .children!
        .whereType<TextSpan>();
    for (final (field, value) in [
      (RuleField.amount, '280.00'),
      (RuleField.merchant, 'Northstar Coffee'),
      (RuleField.instrument, '•• 4821'),
    ]) {
      final chip = tester.widget<InputChip>(
        find.widgetWithText(InputChip, field.label),
      );
      final highlight = highlights.singleWhere((span) => span.text == value);
      expect(chip.backgroundColor, isNotNull);
      expect(
        highlight.style!.backgroundColor?.withValues(alpha: 1),
        chip.backgroundColor,
      );
      expect(chip.labelStyle!.color, highlight.style!.color);
    }

    const ignored = ' payment';
    final ignoredStart = sample.body.lastIndexOf(ignored);
    final ignoredEnd = ignoredStart + ignored.length;
    expect(ignoredStart, greaterThan(sample.body.indexOf(ignored)));
    final editable = await _selectRuleWord(
      tester,
      'payment',
      lastOccurrence: true,
    );
    expect(editable.textEditingValue.selection.start, ignoredStart + 1);
    editable.userUpdateTextEditingValue(
      editable.textEditingValue.copyWith(
        selection: TextSelection(
          baseOffset: ignoredEnd,
          extentOffset: ignoredStart,
        ),
      ),
      SelectionChangedCause.drag,
    );
    await tester.pumpAndSettle();
    expect(find.text('Save changes'), findsNothing);
    await tester.tap(
      find.widgetWithText(OutlinedButton, 'Ignore text'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Save changes'), findsOneWidget);

    final nameField = find.widgetWithText(TextFormField, 'Rule name');
    await tester.scrollUntilVisible(nameField, -120, scrollable: editorScroll);
    await tester.enterText(nameField, 'Updated card payments');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    expect(find.text('Updated card payments'), findsOneWidget);
    expect(find.textContaining(rule.id), findsNothing);
    expect(rows.keys, ['rule/${rule.id}']);
    final edited = MailRule.fromJson(
      jsonDecode(rows['rule/${rule.id}']!) as Map<String, dynamic>,
    );
    expect(edited.id, rule.id);
    final saveLog = logs.singleWhere(
      (line) => line.startsWith('Cointrail INFO rule.saved '),
    );
    expect(saveLog, contains('"ruleId":"${rule.id}"'));
    expect(saveLog, contains('"ruleName":"${edited.name}"'));
    expect(saveLog, contains('"markedSources":["body"]'));
    expect(edited.sample.message.hash, sample.hash);
    expect(edited.sample.marks.map((mark) => mark.toJson()), [
      for (final mark in rule.sample.marks) mark.toJson(),
      TextMark(ignoredStart, ignoredEnd, RuleField.ignore).toJson(),
    ]);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expect(_homeTitle('Transactions'), findsOneWidget);

    await tester.tap(find.byTooltip('App menu'));
    await tester.pumpAndSettle();
    await tester.tap(categoryRules);
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expect(find.byTooltip('Create category rule'), findsOneWidget);
    expect(find.text('Default debit category'), findsOneWidget);
    expect(find.text('Default credit category'), findsOneWidget);
    await tester.tap(find.byType(DropdownButton<TransactionCategory>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Refunds').last);
    await tester.pumpAndSettle();
    final categorySettings = await const CointrailStore()
        .categoryRuleSettings();
    expect(categorySettings.debitDefault, TransactionCategory.others);
    expect(categorySettings.creditDefault, TransactionCategory.refunds);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);
    expect(_homeTitle('Transactions'), findsOneWidget);
  });

  testWidgets('Filters email rules by name below a fixed header', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const names = ['Local Market', 'Weekly shop', 'MARKET delivery'];
    await _pumpEmailRules(tester, [
      ...names,
      for (var index = 1; index <= 9; index++) 'Card $index',
    ], connected: true);

    final search = find.byType(TextField);
    final scan = find.text('Scan mailbox');
    final header = [search, find.text('Create & test rules'), scan];
    final headerRects = header.map(tester.getRect).toList();
    expect(
      tester.widget<TextField>(search).decoration!.hintText,
      'Search by name',
    );
    expect(headerRects.first.width, tester.getSize(find.byType(Card)).width);
    for (final button in headerRects.skip(1)) {
      expect(headerRects.first.bottom, lessThan(button.top));
    }

    final first = find.text(names.first);
    expect(first.hitTestable(), findsOneWidget);
    await tester.drag(first, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(first.hitTestable(), findsNothing);
    expect(header.map(tester.getRect), headerRects);

    await tester.enterText(search, '  mArKeT  ');
    await tester.pumpAndSettle();
    expect(_listedRules(tester), ['Local Market', 'MARKET delivery']);
    expect(first.hitTestable(), findsOneWidget);

    final noMatches = find.text('No email rules match your search.');
    expect(noMatches, findsNothing);
    await tester.enterText(search, 'harborbank');
    await tester.pumpAndSettle();
    expect(_listedRules(tester), isEmpty);
    expect(noMatches, findsOneWidget);
    expect(find.text('No rules yet'), findsNothing);
    await tester.tap(scan);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AlertDialog, 'Scan mailbox'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(noMatches, findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openEmailRules(tester);
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(noMatches, findsNothing);
    expect(first, findsOneWidget);
  });

  testWidgets('Scans at most 31 days of email', (tester) async {
    await _pumpEmailRules(tester, ['Card payment'], connected: true);
    await tester.tap(find.text('Scan mailbox'));
    await tester.pumpAndSettle();
    final scan = find.widgetWithText(FilledButton, 'Scan');
    final error = find.text('Choose a range of 31 days or less.');
    expect(tester.widget<FilledButton>(scan).onPressed, isNotNull);

    for (final (end, allowed) in [
      ('04/01/2025', false),
      ('03/31/2025', true),
    ]) {
      await tester.tap(find.text('Email date range'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Switch to input'));
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(DateRangePickerDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.first, '03/01/2025');
      await tester.enterText(fields.last, end);
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(error, allowed ? findsNothing : findsOneWidget);
      expect(
        tester.widget<FilledButton>(scan).onPressed,
        allowed ? isNotNull : isNull,
      );
    }
  });

  testWidgets('Keeps the no rules message while searching email rules', (
    tester,
  ) async {
    await _pumpEmailRules(tester, []);
    expect(find.text('No rules yet'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'market');
    await tester.pumpAndSettle();
    expect(find.text('No rules yet'), findsOneWidget);
    expect(find.text('No email rules match your search.'), findsNothing);
  });

  testWidgets('Keeps and logs the email rule search while changing rules', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    var failDelete = true;
    final rules = await _pumpEmailRules(
      tester,
      ['Local Market', 'Weekly shop', 'Market delivery'],
      onDelete: () {
        if (failDelete) throw PlatformException(code: 'storage_error');
      },
    );
    Iterable<String> logged(String event) =>
        logs.where((line) => line.startsWith('Cointrail $event '));
    void expectSearchLog({required bool active, required int results}) =>
        expect(
          logged('DEBUG email_rules.search_changed').last,
          endsWith(' {"searchActive":$active,"results":$results}'),
        );

    await tester.tap(find.text('Weekly shop'));
    await tester.pumpAndSettle();
    expect(find.text('Edit rule'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(logged('INFO email_rules.search_result_opened'), isEmpty);

    final search = find.byType(TextField);
    await tester.enterText(search, 'market');
    await tester.pumpAndSettle();
    expect(logged('DEBUG email_rules.search_changed'), hasLength(1));
    expectSearchLog(active: true, results: 2);

    await tester.tap(find.text('Local Market'));
    await tester.pumpAndSettle();
    expect(
      logged('INFO email_rules.search_result_opened').single,
      endsWith(' {"ruleId":"${rules.first.id}"}'),
    );
    final nameField = find.widgetWithText(TextFormField, 'Rule name');
    await tester.scrollUntilVisible(
      nameField,
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(nameField, 'Local bakery');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, 'market');
    expect(_listedRules(tester), ['Market delivery']);

    Future<void> delete() async {
      await tester.tap(find.byTooltip('Delete Market delivery'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
    }

    await delete();
    expect(
      logged('ERROR rule.delete_failed').single,
      contains('"searchActive":true'),
    );
    expect(_listedRules(tester), ['Market delivery']);
    failDelete = false;
    await delete();
    expect(tester.widget<TextField>(search).controller!.text, 'market');
    expect(find.text('No email rules match your search.'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear email rule search'));
    await tester.pumpAndSettle();
    expectSearchLog(active: false, results: 2);
    expect(_listedRules(tester), ['Local bakery', 'Weekly shop']);
    final output = logs
        .where((line) => line.contains(' email_rules.'))
        .join('\n')
        .toLowerCase();
    for (final private in ['market', 'bakery', 'weekly']) {
      expect(output, isNot(contains(private)));
    }
  });

  testWidgets('Opens with the default saved filter applied', (tester) async {
    await _pumpSavedFilters(tester, _sampleSavedFilters(defaultId: 'income'));
    final view = _transactionsView(tester);
    expect(view.filter.savedFilterId, 'income');
    expect(view.filter.options.direction, TransactionDirection.credit);
    expect(view.filter.period, TransactionPeriod.currentMonth);
    expect(view.savedFilters, hasLength(2));
  });

  testWidgets('Opens without a filter when there is no default', (
    tester,
  ) async {
    await _pumpSavedFilters(tester, _sampleSavedFilters());
    final view = _transactionsView(tester);
    expect(view.filter.savedFilterId, isNull);
    expect(view.filter.options.isActive, isFalse);
  });

  testWidgets('Applies edits and deletion of the active saved filter', (
    tester,
  ) async {
    final settings = _sampleSavedFilters(defaultId: 'income');
    await _pumpSavedFilters(tester, settings);

    final edited = settings.withFilter(
      SavedFilter(
        id: 'income',
        name: 'Salary',
        options: TransactionFilterOptions.selected(
          categories: {TransactionCategory.salary},
        ),
      ),
    );
    await _saveFilters(tester, edited);
    var filter = _transactionsView(tester).filter;
    expect(filter.savedFilterId, 'income');
    expect(filter.options, edited.byId('income')!.options);

    await _saveFilters(tester, edited.without({'spends'}));
    expect(_transactionsView(tester).filter, same(filter));

    await _saveFilters(tester, edited.without({'income'}));
    filter = _transactionsView(tester).filter;
    expect(filter.savedFilterId, isNull);
    expect(filter.options.isActive, isFalse);
  });

  testWidgets('Keeps the current filters when a failed disconnect reloads', (
    tester,
  ) async {
    await _pumpEmailRules(
      tester,
      [],
      connected: true,
      onDelete: () => throw PlatformException(code: 'storage_error'),
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    final view = _transactionsView(tester);
    final custom = view.filter.withOptions(
      TransactionFilterOptions.selected(paymentModes: {PaymentMode.upi}),
    );
    view.onFilterChanged(custom);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('App menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Mailboxes'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Disconnect mailbox'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);
    expect(_transactionsView(tester).filter, same(custom));
  });

  testWidgets('Keeps custom filters when saved filters change', (tester) async {
    final settings = _sampleSavedFilters(defaultId: 'income');
    await _pumpSavedFilters(tester, settings);
    final view = _transactionsView(tester);
    final custom = view.filter.withOptions(
      TransactionFilterOptions.selected(paymentModes: {PaymentMode.upi}),
    );
    view.onFilterChanged(custom);
    await tester.pumpAndSettle();

    await _saveFilters(tester, settings.without({'income'}));
    expect(_transactionsView(tester).filter, same(custom));
  });
}

Finder _homeTitle(String title) =>
    find.descendant(of: find.byType(AppBar), matching: find.text(title));

Finder _homeDestination(String label) => find.byWidgetPredicate(
  (widget) => widget is NavigationDestination && widget.label == label,
);

SavedFilterSettings _sampleSavedFilters({String? defaultId}) =>
    SavedFilterSettings(
      filters: [
        SavedFilter(
          id: 'spends',
          name: 'Spends',
          options: TransactionFilterOptions.selected(
            direction: TransactionDirection.debit,
          ),
        ),
        SavedFilter(
          id: 'income',
          name: 'Income',
          options: TransactionFilterOptions.selected(
            direction: TransactionDirection.credit,
          ),
        ),
      ],
      defaultId: defaultId,
    );

Future<void> _pumpSavedFilters(
  WidgetTester tester,
  SavedFilterSettings settings,
) async {
  final rows = {'settings/savedFilters': jsonEncode(settings.toJson())};
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
    switch (call.method) {
      case 'listValues':
        final prefix = call.arguments['prefix'] as String;
        return [
          for (final row in rows.entries)
            if (row.key.startsWith(prefix)) row.value,
        ];
      case 'listTransactions':
        return <String>[];
      case 'writeValue':
        rows[call.arguments['key'] as String] =
            call.arguments['value'] as String;
        return null;
      default:
        throw StateError('Unexpected storage request: ${call.method}');
    }
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
  );
  await tester.pumpWidget(const MyApp());
  await tester.pumpAndSettle();
}

TransactionsView _transactionsView(WidgetTester tester) =>
    tester.widget<TransactionsView>(
      find.byType(TransactionsView, skipOffstage: false),
    );

Future<void> _saveFilters(
  WidgetTester tester,
  SavedFilterSettings settings,
) async {
  await tester.tap(find.byTooltip('App menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, 'Saved Filters'));
  await tester.pumpAndSettle();
  await tester
      .widget<SavedFiltersPage>(find.byType(SavedFiltersPage))
      .onSave(settings);
  await tester.pumpAndSettle();
  await tester.pageBack();
  await tester.pumpAndSettle();
}

void _expectAddMatchesAppIcon(WidgetTester tester) {
  final appIcon = find.byIcon(Icons.route);
  final appIconButton = tester.widget<IconButton>(
    find.ancestor(of: appIcon, matching: find.byType(IconButton)),
  );
  final appIconBadge =
      (appIconButton.icon as Container).decoration as BoxDecoration;
  final add = find.byType(FloatingActionButton);
  final fill = tester.widget<Material>(
    find.descendant(of: add, matching: find.byType(Material)),
  );
  final plus = find.descendant(of: add, matching: find.byIcon(Icons.add));
  expect(fill.color, appIconBadge.color);
  expect(
    IconTheme.of(tester.element(plus)).color,
    tester.widget<Icon>(appIcon).color,
  );
}

Future<ThemeData> _storedTheme(WidgetTester tester, ThemeMode mode) async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    CointrailStore.channel,
    (call) async => switch (call.method) {
      'listValues' => [
        if (call.arguments['prefix'] == 'settings/theme')
          jsonEncode({'mode': mode.name}),
      ],
      'listTransactions' => <String>[],
      _ => throw StateError('Unexpected storage request: ${call.method}'),
    },
  );
  addTearDown(
    () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
  );

  await tester.pumpWidget(const MyApp());
  await tester.pumpAndSettle();
  return Theme.of(tester.element(find.byType(AppBar)));
}

Future<void> _openEmailRules(WidgetTester tester) async {
  await tester.tap(find.byTooltip('App menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Email rules'));
  await tester.pumpAndSettle();
}

Future<List<MailRule>> _pumpEmailRules(
  WidgetTester tester,
  List<String> names, {
  bool connected = false,
  void Function()? onDelete,
}) async {
  const account = MailboxAccount.imap(
    id: 'primary',
    host: 'imap.example.test',
    port: 993,
    username: 'me@example.test',
  );
  final sample = demoMessages.first;
  final amount = sample.body.indexOf('280.00');
  final rules = [
    for (final name in names)
      MailRule.fromSample(
        name: name,
        sample: sample,
        marks: [TextMark(amount, amount + '280.00'.length, RuleField.amount)],
      ),
  ];
  final rows = {
    if (connected) ...{
      'account/${account.id}': jsonEncode(account),
      'cursor/${account.id}': jsonEncode(
        const InboxCursor(generation: '2', token: '18').toJson(),
      ),
    },
    for (final rule in rules) 'rule/${rule.id}': jsonEncode(rule),
  };
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
    switch (call.method) {
      case 'listValues':
        final prefix = call.arguments['prefix'] as String;
        return [
          for (final row in rows.entries)
            if (row.key.startsWith(prefix)) row.value,
        ];
      case 'listTransactions':
        return <String>[];
      case 'writeValue':
        rows[call.arguments['key'] as String] =
            call.arguments['value'] as String;
        return null;
      case 'deleteValue':
        onDelete?.call();
        rows.remove(call.arguments['key'] as String);
        return null;
      case 'inboxCacheDirectory':
        return null;
      case 'readSecret':
        return 'test-password';
      default:
        throw StateError('Unexpected storage request: ${call.method}');
    }
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
  );
  await tester.pumpWidget(
    MyApp(
      openImapSession: (account, password, {onProgress}) =>
          _imapSession(account, password, [], onProgress: onProgress),
    ),
  );
  await tester.pumpAndSettle();
  await _openEmailRules(tester);
  return rules;
}

List<String?> _listedRules(WidgetTester tester) => [
  for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
    (tile.title! as Text).data,
];

Future<EditableTextState> _selectRuleWord(
  WidgetTester tester,
  String word, {
  bool lastOccurrence = false,
}) async {
  final body = find.byKey(const ValueKey('rule-sample-body'));
  if (body.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      body,
      100,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(body);
  await tester.pumpAndSettle();
  final editable = tester.state<EditableTextState>(
    find.descendant(of: body, matching: find.byType(EditableText)),
  );
  final text = editable.textEditingValue.text;
  final offset = lastOccurrence ? text.lastIndexOf(word) : text.indexOf(word);
  final render = editable.renderEditable;
  final caret = render.getLocalRectForCaret(TextPosition(offset: offset + 1));
  await tester.longPressAt(render.localToGlobal(caret.center));
  await tester.pumpAndSettle();
  return editable;
}

Future<void> _labelRuleWord(
  WidgetTester tester,
  String word,
  RuleField field,
) async {
  await _selectRuleWord(tester, word);
  await tester.tap(find.text('Label'));
  await tester.pumpAndSettle();
  final markingOption = find.descendant(
    of: find.byType(BottomSheet),
    matching: find.text(field.label),
  );
  await tester.ensureVisible(markingOption);
  await tester.tap(markingOption);
  await tester.pumpAndSettle();
}

Future<ImapSession> _imapSession(
  MailboxAccount account,
  String password,
  List<String> commands, {
  ImapProgress? onProgress,
  Future<void>? rejectLogin,
  Future<bool> Function()? onDateSearch,
}) {
  const header = 'From: bank@example.test\r\nSubject: An IMAP receipt\r\n\r\n';
  const message = '${header}Amount: 50\r\nPaid to: Acme';
  final server = StreamController<Uint8List>();
  void reply(String text) => server.add(Uint8List.fromList(utf8.encode(text)));
  reply('* OK IMAP test server\r\n');
  return ImapSession.openTransport(
    server.stream,
    username: account.username,
    password: password,
    onProgress: onProgress,
    disconnect: () => unawaited(server.close()),
    write: (bytes) {
      final wire = utf8.decode(bytes).trimRight();
      final split = wire.indexOf(' ');
      final tag = wire.substring(0, split);
      final command = wire.substring(split + 1);
      final login = command.startsWith('LOGIN ');
      commands.add(login ? 'LOGIN' : command);
      if (login && rejectLogin != null) {
        unawaited(
          rejectLogin.then(
            (_) => reply('$tag NO [AUTHENTICATIONFAILED] Login rejected\r\n'),
          ),
        );
        return;
      }
      if (command == 'EXAMINE INBOX') {
        reply('* OK [UIDVALIDITY 2] UIDs are valid\r\n');
        reply('* OK [UIDNEXT 19] Predicted next UID\r\n');
      } else if (command == 'UID SEARCH ALL') {
        reply('* SEARCH 18\r\n');
      } else if (command.startsWith('UID SEARCH SENTSINCE ')) {
        unawaited(
          onDateSearch!().then((succeeded) {
            reply(
              succeeded
                  ? '* SEARCH\r\n$tag OK done\r\n'
                  : '$tag NO Search rejected\r\n',
            );
          }),
        );
        return;
      } else if (command.contains('HEADER.FIELDS')) {
        reply(
          '* 1 FETCH (UID 18 BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {${header.length}}\r\n$header)\r\n',
        );
      } else if (command.contains('RFC822.SIZE')) {
        reply('* 1 FETCH (UID 18 RFC822.SIZE ${message.length})\r\n');
      } else if (command.contains('BODY.PEEK[]')) {
        reply('* 1 FETCH (UID 18 BODY[] {${message.length}}\r\n$message)\r\n');
      }
      reply('$tag OK done\r\n');
    },
  );
}
