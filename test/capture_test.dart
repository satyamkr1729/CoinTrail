import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:cointrail/inbox.dart';
import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/inbox_search.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mailbox.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

import 'sent_date.dart';

const _account = MailboxAccount.imap(
  id: 'capture-account',
  host: 'example.test',
  port: 993,
  username: 'me',
);
const _receiptHeaders =
    'From: bank@example.test\r\nSubject: Receipt\r\n'
    'Date: Thu, 31 Dec 2026 13:00:00 +0000\r\n\r\n';

String _receipt(String merchant, String amount) =>
    '${_receiptHeaders}Amount: $amount\r\n'
    'Merchant: $merchant\r\nDate of purchase: 29/11/2026\r\nReceipt ends.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'stores NA for an amount-only rule with a configured instrument',
    () async {
      final logs = _recordDebugLogs();
      const instrument = 'Private card';
      const description = 'Private note';
      const receipt = '${_receiptHeaders}Amount: 30.25';
      final rule = MailRule.fromSample(
        name: 'Amount only',
        sample: MailMessage.parse(
          '2',
          Uint8List.fromList(utf8.encode(receipt)),
        ),
        marks: const [TextMark(8, 13, RuleField.amount)],
        configuredValues: const {
          RuleField.instrument: instrument,
          RuleField.description: description,
        },
        paymentMode: PaymentMode.upiRupay,
      );
      final storedValues = <String, String>{};
      final storedTransactions = <Map<Object?, Object?>>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
        switch (call.method) {
          case 'readSecret':
            return 'test-password';
          case 'writeValue':
            storedValues[call.arguments['key'] as String] =
                call.arguments['value'] as String;
            return null;
          case 'listValues':
            final prefix = call.arguments['prefix'] as String;
            return [
              for (final entry in storedValues.entries)
                if (entry.key.startsWith(prefix)) entry.value,
            ];
          case 'insertTransaction':
            storedTransactions.add(
              Map<Object?, Object?>.from(call.arguments as Map),
            );
            return true;
          case 'updateTransaction':
            storedTransactions.single.addAll(
              Map<Object?, Object?>.from(call.arguments as Map),
            );
            return null;
          case 'listTransactions':
            return storedTransactions;
          default:
            throw StateError('Unexpected storage request: ${call.method}');
        }
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
      );

      const store = CointrailStore();
      final workspace = MailWorkspace(
        store,
        openSession: (_, _, {onProgress}) => _openMailbox(
          [],
          {2: receipt},
          searchUids: '2',
          onProgress: onProgress,
          onClose: () {},
        ),
      );
      await store.saveRule(rule);
      await workspace.captureAccount(
        _account,
        await store.rules(),
        categorySettings: CategoryRuleSettings(
          rules: [
            CategoryRule(
              id: 'instrument-rule',
              name: 'Card purchases',
              category: TransactionCategory.shopping,
              conditions: const [
                CategoryCondition(
                  operator: CategoryOperator.equals,
                  field: RuleField.instrument,
                  value: instrument,
                ),
                CategoryCondition(
                  operator: CategoryOperator.equals,
                  field: RuleField.merchant,
                  value: 'NA',
                  connector: CategoryConnector.and,
                ),
              ],
            ),
          ],
        ),
        start: DateTime(2026, 12, 31),
        end: DateTime(2027, 1, 1),
        onProgress: (_) {},
      );

      expect(storedTransactions.single['merchant'], 'NA');
      expect(storedTransactions.single['paymentInstrument'], instrument);
      expect(storedTransactions.single['paymentMode'], 'upi_rupay');
      expect(storedTransactions.single['description'], description);
      final transaction = (await store.transactions()).single;
      expect(transaction.values.merchant, 'NA');
      expect(transaction.values.instrument, instrument);
      expect(transaction.paymentMode, PaymentMode.upiRupay);
      expect(transaction.category, TransactionCategory.shopping);
      final evaluation = _captureEntries(logs, 'rule_evaluated').single;
      expect(evaluation['merchantSource'], 'defaulted');
      expect(evaluation['configuredFields'], ['instrument', 'description']);
      expect(evaluation['hasDescription'], isTrue);
      expect(logs.join('\n'), isNot(contains(instrument)));
      expect(logs.join('\n'), isNot(contains(description)));

      await store.updateTransaction(
        transaction.copyWith(description: 'Updated'),
      );
      expect(storedTransactions.single['merchant'], 'NA');
      expect(storedTransactions.single['paymentMode'], 'upi_rupay');
      expect(
        (await store.transactions()).single.paymentMode,
        PaymentMode.upiRupay,
      );
    },
  );

  test('sets category and payment mode on direct saves', () async {
    final receipt = _receipt('First shop', '30.25');
    final message = MailMessage.parse(
      '2',
      Uint8List.fromList(utf8.encode(receipt)),
    );
    final rule = _receiptRule(
      receipt,
      'First shop',
      '30.25',
      paymentMode: PaymentMode.debitCard,
    );
    final values = rule.match(message)!;
    final categoryMatch = CategoryRuleSettings(
      debitDefault: TransactionCategory.shopping,
    ).resolve(values, rule.direction);
    final store = _CaptureStore();
    final workspace = MailWorkspace(store);

    expect(
      await workspace.saveMatch(
        message,
        rule,
        values,
        categoryMatch: categoryMatch,
      ),
      isTrue,
    );
    expect(store.saved.values.single.category, TransactionCategory.shopping);
    expect(store.saved.values.single.paymentMode, PaymentMode.debitCard);
  });

  test(
    'captures fields from both sections and rejects either mismatch',
    () async {
      final logs = _recordDebugLogs();
      String headers(String subject) =>
          _receiptHeaders.replaceFirst('Subject: Receipt', 'Subject: $subject');
      final sample = MailMessage.parse(
        '1',
        Uint8List.fromList(
          utf8.encode(
            '${headers('Paid: 12.30')}Merchant: Acme\r\nNote: Team lunch',
          ),
        ),
      );
      final rule = MailRule.fromSample(
        name: 'Mixed purchases',
        sample: sample,
        marks: const [
          TextMark(6, 11, RuleField.amount, source: RuleTextSource.subject),
          TextMark(10, 14, RuleField.merchant),
          TextMark(21, 31, RuleField.description),
        ],
      );
      final matchingHeaders = headers('Paid: 45.60');
      final wrongSubject = headers('Refund: 45.60');
      final store = _CaptureStore();
      final workspace = MailWorkspace(
        store,
        openSession: (_, _, {onProgress}) => _openMailbox(
          [],
          {
            1: '${matchingHeaders}Merchant: Northstar\r\nNote: Client dinner',
            2: '${wrongSubject}Merchant: Northstar',
            3: '${matchingHeaders}Store: Northstar',
          },
          searchUids: '1:3',
          headers: {1: matchingHeaders, 2: wrongSubject, 3: matchingHeaders},
          onProgress: onProgress,
          onClose: () {},
        ),
      );

      await workspace.captureAccount(
        _account,
        [rule],
        categorySettings: CategoryRuleSettings(),
        start: DateTime(2026, 12, 31),
        end: DateTime(2027, 1, 1),
        onProgress: (_) {},
      );

      final saved = store.saved.values.single.values;
      expect(saved.amountMinor, 4560);
      expect(saved.merchant, 'Northstar');
      expect(store.saved.values.single.description, 'Client dinner');
      expect(logs.join('\n'), isNot(contains('Client dinner')));
      final rejections = _captureEntries(
        logs,
        'rule_evaluated',
      ).where((entry) => entry['matched'] == false);
      expect(rejections.map((entry) => entry['source']), ['subject', 'body']);
    },
  );

  test('captures in-range UIDs in batches and retries a partial save', () async {
    final logs = _recordDebugLogs();
    final firstReceipt = _receipt('First shop', '1,280.15');
    final secondReceipt = _receipt('Second shop', '900.25');
    final sample = MailMessage.parse(
      '2',
      Uint8List.fromList(utf8.encode(firstReceipt)),
    );
    TextMark select(String value, RuleField field) {
      final start = sample.body.indexOf(value);
      return TextMark(start, start + value.length, field);
    }

    final rule = MailRule.fromSample(
      name: 'Purchases',
      sample: sample,
      paymentMode: PaymentMode.creditCard,
      configuredValues: const {RuleField.description: 'Private note'},
      marks: [
        select('1,280.15', RuleField.amount),
        select('First shop', RuleField.merchant),
        select('29/11/2026', RuleField.transactionDate),
      ],
    );
    final categorySettings = CategoryRuleSettings(
      debitDefault: TransactionCategory.billsAndUtilities,
      rules: [
        CategoryRule(
          id: 'first-shop-rule',
          name: 'First shop',
          category: TransactionCategory.shopping,
          conditions: const [
            CategoryCondition(
              operator: CategoryOperator.equals,
              field: RuleField.merchant,
              value: 'First shop',
            ),
          ],
        ),
      ],
    );
    final store = _CaptureStore();
    final requests = <List<String>>[];
    var closes = 0;
    final workspace = MailWorkspace(
      store,
      openSession: (account, password, {onProgress}) {
        final commands = <String>[];
        requests.add(commands);
        return _openMailbox(
          commands,
          {2: firstReceipt, 102: secondReceipt},
          searchUids: '2:102',
          headers: {for (var uid = 3; uid < 102; uid++) uid: _receiptHeaders},
          onProgress: onProgress,
          onClose: () => closes++,
        );
      },
    );

    final progress = <CaptureProgress>[];
    Future<void> capture(MailRule rule) => workspace.captureAccount(
      _account,
      [rule],
      categorySettings: categorySettings,
      start: DateTime(2026, 12, 31),
      end: DateTime(2027, 1, 1),
      onProgress: progress.add,
    );

    await expectLater(capture(rule), throwsStateError);
    expect(closes, 1);
    expect(progress.last.total, 101);
    expect(progress.last.processed, 100);
    expect(progress.last.saved, 1);
    expect(progress.last.skipped, 99);
    final first = store.saved.values.single;
    expect(first.date, DateTime(2026, 11, 29).toUtc());
    expect(first.values.amountMinor, 128015);
    expect(first.direction, TransactionDirection.debit);
    expect(first.category, TransactionCategory.shopping);
    expect(first.paymentMode, PaymentMode.creditCard);
    expect(first.description, 'Private note');
    expect(
      logs,
      anyElement(startsWith('Cointrail DEBUG transaction.timestamp_resolved ')),
    );
    expect(
      logs.where(
        (line) => line.startsWith('Cointrail INFO transaction.match_saved '),
      ),
      hasLength(1),
    );
    final failed = _captureEntries(logs, 'message_outcome').last;
    expect(failed, containsPair('outcome', 'failed'));
    expect(failed, containsPair('reason', 'save_failed'));
    expect(failed, containsPair('ruleId', rule.id));
    expect(
      logs.singleWhere(
        (line) =>
            line.startsWith('Cointrail ERROR capture.transaction_save_failed '),
      ),
      allOf(
        contains('"dateCaptured":true'),
        contains('"timeCaptured":false'),
        contains('"hasDescription":true'),
      ),
    );
    expect(logs.join('\n'), isNot(contains('Private note')));

    store.saved[first.hash] = first.copyWith(
      category: TransactionCategory.groceries,
      paymentMode: PaymentMode.wallet,
    );
    progress.clear();
    final updatedRule = MailRule.fromSample(
      name: rule.name,
      sample: rule.sample.message,
      marks: rule.sample.marks,
      paymentMode: PaymentMode.upi,
      previous: rule,
    );
    await capture(updatedRule);
    expect(closes, 2);
    expect(progress.first.total, isNull);
    expect(progress.last.processed, 101);
    expect(progress.last.saved, 1);
    expect(progress.last.duplicates, 1);
    expect(progress.last.skipped, 99);
    expect(store.saved, hasLength(2));
    expect(store.saved[first.hash]?.category, TransactionCategory.groceries);
    expect(store.saved[first.hash]?.paymentMode, PaymentMode.wallet);
    expect(store.saved.values.last.paymentMode, PaymentMode.upi);
    expect(store.saved.values.last.description, '');
    expect(
      store.saved.values.last.category,
      TransactionCategory.billsAndUtilities,
    );
    final fallback = _captureEntries(logs, 'rule_evaluated').last;
    expect(
      fallback,
      containsPair('categoryId', TransactionCategory.billsAndUtilities.id),
    );
    expect(fallback, containsPair('categoryFallback', true));
    expect(fallback, isNot(contains('categoryRulePosition')));
    expect(fallback, containsPair('hasDescription', false));
    expect(store.cursorAccesses, 0);

    final firstBatch = List.generate(100, (index) => index + 2).join(',');
    for (final commands in requests) {
      expect(
        commands[2],
        'UID SEARCH SENTSINCE 30-Dec-2026 SENTBEFORE 3-Jan-2027 '
        'FROM "bank@example.test"',
      );
      expect(commands.where((command) => command.contains('HEADER.FIELDS')), [
        'UID FETCH $firstBatch (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
        'UID FETCH 102 (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
      ]);
      expect(
        commands.where((command) => command.endsWith('(UID BODY.PEEK[])')),
        [
          'UID FETCH $firstBatch (UID BODY.PEEK[])',
          'UID FETCH 102 (UID BODY.PEEK[])',
        ],
      );
    }
  });

  test('scans local days and downloads only matching mail', () async {
    final logs = _recordDebugLogs();
    final day = DateTime(2026, 5, 1);
    final nextDay = DateTime(2026, 5, 2);
    const second = Duration(seconds: 1);
    final dates = [
      for (final offset in sentOffsets) ...[
        sentDate(day.subtract(second), offset),
        sentDate(day, offset),
        sentDate(nextDay.subtract(second), offset),
        sentDate(nextDay, offset),
      ],
    ];
    final headers = {
      for (final (index, date) in dates.indexed)
        index + 1: 'From: bank@example.test\r\nDate: $date\r\n\r\n',
      13: 'From: mybank@example.test\r\nDate: ${dates[1]}\r\n\r\n',
      14: 'From: bank@example.test\r\n\r\n',
    };
    String receipt(int uid) =>
        '${headers[uid]}Amount: 30.25\r\nMerchant: Shop $uid';
    final store = _CaptureStore();
    final commands = <String>[];
    final progress = <CaptureProgress>[];
    final workspace = MailWorkspace(
      store,
      openSession: (_, _, {onProgress}) => _openMailbox(
        commands,
        {for (final uid in headers.keys) uid: receipt(uid)},
        searchUids: '1:14',
        headers: headers,
        onClose: () {},
      ),
    );

    await workspace.captureAccount(
      _account,
      [_receiptRule(receipt(1), 'Shop 1', '30.25')],
      categorySettings: CategoryRuleSettings(),
      start: day,
      end: day,
      onProgress: progress.add,
    );

    expect(store.saved.values.map((saved) => saved.values.merchant), [
      for (final uid in [2, 3, 6, 7, 10, 11]) 'Shop $uid',
    ]);
    expect(progress.last.total, 6);
    expect(progress.last.saved, 6);
    expect(commands.skip(2), [
      'UID SEARCH SENTSINCE 30-Apr-2026 SENTBEFORE 3-May-2026 '
          'FROM "bank@example.test"',
      'UID FETCH ${headers.keys.join(',')} '
          '(UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
      'UID FETCH 2,3,6,7,10,11 (UID RFC822.SIZE)',
      'UID FETCH 2,3,6,7,10,11 (UID BODY.PEEK[])',
    ]);
    expect(
      logs,
      contains(
        startsWith(
          'Cointrail DEBUG inbox.search_completed '
          '{"candidates":14,"matches":6,',
        ),
      ),
    );
  });

  test('logs per-email capture decisions with safe rule diagnostics', () async {
    final logs = _recordDebugLogs();
    final receipt = _receipt('Private shop', '97.25');
    MailRule makeRule(String name, String source) {
      final message = MailMessage.parse(
        '1',
        Uint8List.fromList(utf8.encode(source)),
      );
      TextMark mark(String value, RuleField field) {
        final start = message.body.indexOf(value);
        return TextMark(start, start + value.length, field);
      }

      return MailRule.fromSample(
        name: name,
        sample: message,
        marks: [
          mark('97.25', RuleField.amount),
          mark('Private shop', RuleField.merchant),
        ],
      );
    }

    final rule = makeRule('Purchases', receipt);
    final categorySettings = CategoryRuleSettings(
      rules: [
        CategoryRule(
          id: 'groceries-rule',
          name: 'Private category rule name',
          category: TransactionCategory.groceries,
          conditions: const [
            CategoryCondition(
              operator: CategoryOperator.equals,
              field: RuleField.merchant,
              value: 'Private rule operand',
            ),
          ],
        ),
        CategoryRule(
          id: 'shopping-rule',
          name: 'Private fallback rule name',
          category: TransactionCategory.shopping,
          conditions: const [
            CategoryCondition(operator: CategoryOperator.always),
          ],
        ),
      ],
    );
    final otherRule = makeRule(
      'Other layout',
      receipt.replaceFirst('Merchant:', 'Private template literal:'),
    );
    final rules = [rule, otherRule];
    final workspace = MailWorkspace(
      _CaptureStore(),
      openSession: (account, password, {onProgress}) => _openMailbox(
        [],
        {
          1: receipt,
          6: receipt.replaceFirst('Merchant:', 'Private different label:'),
          7: receipt.replaceFirst('97.25', 'Private invalid value'),
        },
        searchUids: '1:7',
        headers: {
          2: null,
          3: _receiptHeaders.replaceFirst('bank@', 'mybank@'),
          4: _receiptHeaders,
          5: _receiptHeaders,
        },
        oversized: {5},
        onProgress: onProgress,
        onClose: () {},
      ),
    );

    final progress = <CaptureProgress>[];
    Future<void> capture() => workspace.captureAccount(
      _account,
      rules,
      categorySettings: categorySettings,
      start: DateTime(2026, 12, 31),
      end: DateTime(2027, 1, 1),
      onProgress: progress.add,
    );
    await capture();

    final emails = _captureEntries(logs, 'message_outcome');
    // The search leaves out mail without a header or from another sender.
    expect(emails, hasLength(5));
    expect(emails.first, {
      'emailPosition': 1,
      'sender': 'bank@example.test',
      'subject': 'Receipt',
      'sentDate': '2026-12-31T13:00:00.000Z',
      'outcome': 'saved',
      'ruleId': rule.id,
      'ruleName': rule.name,
    });
    expect(emails.skip(1).map((email) => email['reason']), [
      'missing_message',
      'message_too_large',
      'no_matching_rule',
      'no_matching_rule',
    ]);
    expect(progress.last.saved, 1);
    expect(progress.last.skipped, 4);

    final attempts = _captureEntries(logs, 'rule_evaluated');
    expect(attempts.map((attempt) => attempt['emailPosition']), [
      1,
      1,
      4,
      4,
      5,
      5,
    ]);
    expect(attempts.first, containsPair('ruleId', otherRule.id));
    expect(attempts.first, containsPair('ruleName', otherRule.name));
    expect(attempts.first, containsPair('matched', false));
    expect(attempts.first, containsPair('reason', 'template_mismatch'));
    expect(attempts.first, containsPair('block', 1));
    expect(attempts.first, isNot(contains('categoryId')));
    expect(attempts.first, isNot(contains('hasDescription')));
    expect(attempts[1], containsPair('ruleId', rule.id));
    expect(attempts[1], containsPair('matched', true));
    expect(
      attempts[1],
      containsPair('categoryId', TransactionCategory.shopping.id),
    );
    expect(attempts[1], containsPair('categoryRulePosition', 2));
    expect(attempts[1], containsPair('categoryRuleId', 'shopping-rule'));
    expect(attempts[1], isNot(contains('categoryFallback')));
    expect(attempts.last, containsPair('reason', 'invalid_amount'));
    expect(attempts.last, containsPair('field', 'amount'));
    expect(
      logs.join('\n'),
      isNot(
        matches(
          RegExp(
            r'Private shop|Private template literal|Private different label|'
            r'Private invalid value|Private rule operand|Private category rule name|'
            r'Private fallback rule name|97\.25|Receipt ends\.|test-password',
          ),
        ),
      ),
    );

    logs.clear();
    await capture();
    final duplicate = _captureEntries(logs, 'message_outcome').first;
    expect(duplicate, containsPair('outcome', 'duplicate'));
    expect(duplicate, containsPair('ruleId', rule.id));
    expect(progress.last.duplicates, 1);

    logs.clear();
    await workspace.syncAccount(
      _account,
      rules,
      categorySettings: categorySettings,
    );
    expect(_captureEntries(logs, 'message_outcome'), isEmpty);
    expect(_captureEntries(logs, 'rule_evaluated'), isEmpty);
    expect(logs.join('\n'), isNot(contains('bank@example.test')));
  });

  test(
    'scheduled sync indexes all mail and reuses headers for import',
    () async {
      final firstReceipt = _receipt('First shop', '1,280.15');
      final secondReceipt = _receipt(
        'Second shop',
        '900.25',
      ).replaceFirst('Amount:', 'Refund total:');
      final thirdReceipt = _receipt(
        'Third shop',
        '8.10',
      ).replaceFirst('Amount:', 'Card charge:');
      final rules = [
        _receiptRule(firstReceipt, 'First shop', '1,280.15'),
        _receiptRule(
          secondReceipt,
          'Second shop',
          '900.25',
          direction: TransactionDirection.credit,
        ),
        _receiptRule(thirdReceipt, 'Third shop', '8.10'),
      ];
      final categorySettings = CategoryRuleSettings(
        rules: [
          CategoryRule(
            id: 'refund-rule',
            name: 'Refunds',
            category: TransactionCategory.refunds,
            conditions: const [
              CategoryCondition(operator: CategoryOperator.always),
            ],
          ),
          CategoryRule(
            id: 'shopping-rule',
            name: 'Shopping',
            category: TransactionCategory.shopping,
            conditions: const [
              CategoryCondition(operator: CategoryOperator.always),
            ],
          ),
        ],
      );
      final store = _CaptureStore(
        initialCursor: const InboxCursor(generation: '9', token: '1'),
      );
      final reported = <SavedTransaction>[];
      final committedBeforeReporting = <bool>[];
      Future<void> report(SavedTransaction transaction) async {
        committedBeforeReporting.add(
          identical(store.saved[transaction.hash], transaction),
        );
        reported.add(transaction);
      }

      final cache = InboxCache(store, shared: true);
      final commands = <String>[];
      var lastUid = 102;
      final workspace = MailWorkspace(
        store,
        openSession: (account, password, {onProgress}) => _openMailbox(
          commands,
          {
            2: firstReceipt,
            102: secondReceipt,
            103: firstReceipt,
            104: thirdReceipt,
          },
          searchUids: '1:$lastUid',
          onClose: () {},
        ),
      );

      // A foreground page can publish the mailbox listing after caching just
      // its visible headers. The worker still needs earlier arriving mail.
      final foreground = await InboxLoader(workspace, cache).load(
        _account,
        const InboxSearch(),
        page: 0,
        ids: [],
        generation: null,
        refresh: true,
        isCurrent: () => true,
      );
      expect(foreground?.headers.map((header) => header.id), [
        for (var uid = 102; uid >= 83; uid--) uid.toString(),
      ]);
      commands.clear();

      await workspace.syncAccount(
        _account,
        [],
        categorySettings: categorySettings,
        cache: cache,
        onTransactionSaved: report,
      );
      final initial = await cache.index(_account.id);
      expect(initial?.generation, '9');
      expect(
        initial?.ids,
        List.generate(102, (index) => (102 - index).toString()),
      );
      expect((await cache.headers(_account.id, '9', ['2', '3', '102'])).keys, [
        '2',
        '3',
        '102',
      ]);
      expect(store.currentCursor.token, '1');
      expect(store.saved, isEmpty);
      expect(reported, isEmpty);
      final uncached = List.generate(81, (index) => index + 2).join(',');
      expect(commands.where((command) => command.startsWith('UID SEARCH')), [
        'UID SEARCH ALL',
      ]);
      expect(commands.where((command) => command.contains('HEADER.FIELDS')), [
        'UID FETCH $uncached '
            '(UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
      ]);
      expect(
        commands.where((command) => command.endsWith('(UID BODY.PEEK[])')),
        isEmpty,
      );

      commands.clear();
      await expectLater(
        workspace.syncAccount(
          _account,
          rules,
          categorySettings: categorySettings,
          cache: cache,
          onTransactionSaved: report,
        ),
        throwsStateError,
      );
      expect(store.currentCursor.token, '101');
      expect(store.saved.values.single.values.merchant, 'First shop');
      expect(reported, [store.saved.values.single]);
      expect(
        commands.where((command) => command.contains('HEADER.FIELDS')),
        isEmpty,
      );

      commands.clear();
      lastUid = 104;
      await workspace.syncAccount(
        _account,
        rules,
        categorySettings: categorySettings,
        cache: cache,
        onTransactionSaved: report,
      );
      final indexed = await cache.index(_account.id);
      expect(indexed?.ids.first, '104');
      expect(store.currentCursor.token, '104');
      expect(store.saved.values.map((txn) => txn.values.merchant), [
        'First shop',
        'Second shop',
        'Third shop',
      ]);
      expect(committedBeforeReporting, [true, true, true]);
      expect(reported.map((txn) => txn.hash), store.saved.keys);
      expect(reported.map((txn) => txn.ruleId), rules.map((rule) => rule.id));
      expect(reported.map((txn) => txn.category), [
        TransactionCategory.shopping,
        TransactionCategory.refunds,
        TransactionCategory.shopping,
      ]);
      expect(
        reported.map(
          (txn) => (txn.values.merchant, txn.values.amount, txn.direction),
        ),
        [
          ('First shop', '1,280.15', TransactionDirection.debit),
          ('Second shop', '900.25', TransactionDirection.credit),
          ('Third shop', '8.10', TransactionDirection.debit),
        ],
      );
      expect(commands.where((command) => command.startsWith('UID SEARCH')), [
        'UID SEARCH ALL',
      ]);
      expect(commands.where((command) => command.contains('HEADER.FIELDS')), [
        'UID FETCH 103,104 (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
      ]);
      expect(
        commands.where((command) => command.endsWith('(UID BODY.PEEK[])')),
        ['UID FETCH 102,103,104 (UID BODY.PEEK[])'],
      );
    },
  );

  test('sync retries a batch that failed after saving some mail', () async {
    final logs = _recordDebugLogs();
    final receipt = _receipt('First shop', '1,280.15');
    final store = _CaptureStore(
      initialCursor: const InboxCursor(generation: '9', token: '1'),
    );
    final reported = <String>[];
    final commands = <String>[];
    final workspace = MailWorkspace(
      store,
      openSession: (account, password, {onProgress}) => _openMailbox(
        commands,
        {
          2: receipt,
          3: _receipt('Second shop', '900.25'),
          4: _receipt('Third shop', '8.10'),
        },
        searchUids: '2:4',
        onClose: () {},
      ),
    );
    Future<void> sync() => workspace.syncAccount(
      _account,
      [
        _receiptRule(
          receipt,
          'First shop',
          '1,280.15',
          paymentMode: PaymentMode.netBanking,
        ),
      ],
      categorySettings: CategoryRuleSettings(),
      onTransactionSaved: (transaction) async =>
          reported.add(transaction.values.merchant),
    );

    await expectLater(sync(), throwsStateError);
    expect(store.currentCursor.token, '1');
    expect(reported, ['First shop']);

    await sync();
    expect(store.currentCursor.token, '4');
    expect(store.saved, hasLength(3));
    expect(
      store.saved.values.map((transaction) => transaction.paymentMode),
      everyElement(PaymentMode.netBanking),
    );
    expect(reported, ['First shop', 'Second shop', 'Third shop']);
    expect(
      commands.where(
        (command) =>
            command.contains('RFC822.SIZE') ||
            command.endsWith('(UID BODY.PEEK[])'),
      ),
      [
        for (var attempt = 0; attempt < 2; attempt++) ...[
          'UID FETCH 2,3,4 (UID RFC822.SIZE)',
          'UID FETCH 2,3,4 (UID BODY.PEEK[])',
        ],
      ],
    );
    expect(
      logs.where(
        (line) => line.startsWith(
          'Cointrail INFO mailbox.messages_downloaded {"messages":3,',
        ),
      ),
      hasLength(2),
    );
  });

  test('sync continues and checkpoints after a notification fails', () async {
    final logs = _recordDebugLogs();
    final receipt = _receipt('First shop', '1,280.15');
    final store = _CaptureStore(
      initialCursor: const InboxCursor(generation: '9', token: '1'),
    );
    final reported = <String>[];
    final workspace = MailWorkspace(
      store,
      openSession: (account, password, {onProgress}) => _openMailbox(
        [],
        {2: receipt, 3: _receipt('Third shop', '8.10')},
        searchUids: '2:3',
        onClose: () {},
      ),
    );

    await workspace.syncAccount(
      _account,
      [_receiptRule(receipt, 'First shop', '1,280.15')],
      categorySettings: CategoryRuleSettings(
        debitDefault: TransactionCategory.shopping,
      ),
      onTransactionSaved: (transaction) async {
        reported.add(transaction.values.merchant);
        if (transaction.values.merchant == 'First shop') {
          throw StateError('Simulated notification failure');
        }
      },
    );

    expect(reported, ['First shop', 'Third shop']);
    expect(store.saved, hasLength(2));
    expect(
      store.saved.values.map((txn) => txn.category),
      everyElement(TransactionCategory.shopping),
    );
    expect(store.currentCursor.token, '3');
    expect(
      logs.where(
        (line) => line.startsWith(
          'Cointrail ERROR sync.transaction_notification_failed ',
        ),
      ),
      hasLength(1),
    );
  });

  test(
    'scheduled sync rebuilds the first page after UIDVALIDITY changes',
    () async {
      final store = _CaptureStore(
        initialCursor: const InboxCursor(generation: '9', token: '1'),
      );
      final cache = InboxCache(store, shared: true);
      var validity = 9;
      final workspace = MailWorkspace(
        store,
        openSession: (account, password, {onProgress}) => _openMailbox(
          [],
          {},
          searchUids: validity == 9 ? '2:3' : '1:21',
          headers: validity == 9 ? const {} : const {21: null},
          validity: validity,
          onClose: () {},
        ),
      );

      final categorySettings = CategoryRuleSettings();
      await workspace.syncAccount(
        _account,
        [],
        categorySettings: categorySettings,
        cache: cache,
      );
      expect((await cache.index(_account.id))?.ids, ['3', '2']);

      validity++;
      await workspace.syncAccount(
        _account,
        [],
        categorySettings: categorySettings,
        cache: cache,
      );
      final current = await cache.index(_account.id);
      expect(current?.generation, '10');
      expect(current?.ids, [
        for (var uid = 20; uid >= 1; uid--) uid.toString(),
      ]);
      expect(await cache.headers(_account.id, '9', ['2', '3']), isEmpty);
      expect((await cache.headers(_account.id, '10', ['1'])).keys, ['1']);
      expect(store.currentCursor.generation, '9');
      expect(store.currentCursor.token, '1');
    },
  );
}

MailRule _receiptRule(
  String receipt,
  String merchant,
  String amount, {
  TransactionDirection direction = TransactionDirection.debit,
  Map<RuleField, String> configuredValues = const {},
  PaymentMode paymentMode = PaymentMode.others,
}) {
  final sample = MailMessage.parse(
    '2',
    Uint8List.fromList(utf8.encode(receipt)),
  );
  TextMark select(String value, RuleField field) {
    final start = sample.body.indexOf(value);
    return TextMark(start, start + value.length, field);
  }

  return MailRule.fromSample(
    name: direction.label,
    direction: direction,
    paymentMode: paymentMode,
    sample: sample,
    configuredValues: configuredValues,
    marks: [
      select(amount, RuleField.amount),
      select(merchant, RuleField.merchant),
    ],
  );
}

List<String> _recordDebugLogs() {
  final logs = <String>[];
  final previousDebugPrint = debugPrint;
  debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
  addTearDown(() => debugPrint = previousDebugPrint);
  return logs;
}

List<Map<String, dynamic>> _captureEntries(List<String> logs, String event) {
  final prefix = 'Cointrail DEBUG capture.$event ';
  return [
    for (final line in logs)
      if (line.startsWith(prefix))
        jsonDecode(line.substring(prefix.length)) as Map<String, dynamic>,
  ];
}

Future<ImapSession> _openMailbox(
  List<String> commands,
  Map<int, String> receipts, {
  String searchUids = '2:22',
  Map<int, String?> headers = const {},
  Set<int> oversized = const {},
  int validity = 9,
  ImapProgress? onProgress,
  required void Function() onClose,
}) {
  final server = StreamController<Uint8List>();
  void reply(String line) => server.add(Uint8List.fromList(utf8.encode(line)));

  reply('* OK Test mailbox\r\n');
  return ImapSession.openTransport(
    server.stream,
    username: _account.username,
    password: 'test-password',
    onProgress: onProgress,
    disconnect: () {
      onClose();
      unawaited(server.close());
    },
    write: (bytes) {
      final wire = utf8.decode(bytes).trimRight();
      final boundary = wire.indexOf(' ');
      final tag = wire.substring(0, boundary);
      final command = wire.substring(boundary + 1);
      commands.add(command);
      if (command == 'EXAMINE INBOX') {
        reply('* OK [UIDVALIDITY $validity] In test inbox\r\n');
      } else if (command.startsWith('UID SEARCH')) {
        reply('* ESEARCH (TAG "$tag") UID ALL $searchUids\r\n');
      } else if (command.startsWith('UID FETCH')) {
        final uids = command.split(' ')[2].split(',').map(int.parse);
        for (final uid in uids) {
          if (command.contains('HEADER.FIELDS')) {
            final header = headers.containsKey(uid)
                ? headers[uid]
                : receipts.containsKey(uid)
                ? _receiptHeaders
                : _receiptHeaders.replaceFirst('bank@', 'other@');
            if (header == null) continue;
            reply(
              '* $uid FETCH (UID $uid BODY[HEADER.FIELDS (FROM SUBJECT DATE)] '
              '{${utf8.encode(header).length}}\r\n$header)\r\n',
            );
          } else if (command.contains('RFC822.SIZE')) {
            final body = receipts[uid];
            final size = oversized.contains(uid)
                ? 11 * 1024 * 1024
                : body == null
                ? 0
                : utf8.encode(body).length;
            reply('* $uid FETCH (UID $uid RFC822.SIZE $size)\r\n');
          } else if (command.endsWith('(UID BODY.PEEK[])')) {
            final body = receipts[uid];
            if (body == null) continue;
            reply(
              '* $uid FETCH (UID $uid BODY[] {${utf8.encode(body).length}}\r\n'
              '$body)\r\n',
            );
          }
        }
      }
      reply('$tag OK done\r\n');
    },
  );
}

class _CaptureStore extends CointrailStore {
  _CaptureStore({
    InboxCursor initialCursor = const InboxCursor(generation: '8', token: '30'),
  }) : currentCursor = initialCursor;

  final saved = <String, SavedTransaction>{};
  final _cachedHeaders = <String, String>{};
  InboxCursor currentCursor;
  var cursorAccesses = 0;
  var _failSecondReceipt = true;

  @override
  Future<String?> password(String id) async => 'test-password';

  @override
  Future<InboxCursor?> cursor(String id) async {
    cursorAccesses++;
    return currentCursor;
  }

  @override
  Future<void> saveCursor(String id, InboxCursor cursor) async {
    cursorAccesses++;
    currentCursor = cursor;
  }

  @override
  Future<String?> inboxHeaders(String accountId) async =>
      _cachedHeaders[accountId];

  @override
  Future<void> saveInboxHeaders(String accountId, String value) async {
    _cachedHeaders[accountId] = value;
  }

  @override
  Future<void> deleteInboxHeaders(String accountId) async {
    _cachedHeaders.remove(accountId);
  }

  @override
  Future<String?> inboxCacheDirectory() async => null;

  @override
  Future<bool> saveTransaction(SavedTransaction transaction) async {
    if (transaction.values.merchant == 'Second shop' && _failSecondReceipt) {
      _failSecondReceipt = false;
      throw StateError('Simulated insert failure');
    }
    if (saved.containsKey(transaction.hash)) return false;
    saved[transaction.hash] = transaction;
    return true;
  }
}
