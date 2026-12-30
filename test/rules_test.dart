import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/mail_content.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/sample_mail.dart';

TextMark mark(String body, String selection, RuleField field) {
  final start = body.indexOf(selection);
  expect(start, isNonNegative, reason: selection);
  return TextMark(start, start + selection.length, field);
}

void main() {
  test('Keeps date and time captures separated on the same line', () {
    MailMessage email(String timestamp) => MailMessage(
      header: MailHeader(
        uid: 1,
        sender: 'bank@example.test',
        subject: 'Receipt',
        date: DateTime.utc(2026, 12, 28),
      ),
      body: 'Amount: 280\nMerchant: Northstar Coffee\nPaid on $timestamp',
      hash: timestamp,
    );

    final sample = email('2026-12-27 10:23:49');
    final rule = MailRule.fromSample(
      name: 'Card payment',
      sample: sample,
      marks: [
        mark(sample.body, '280', RuleField.amount),
        mark(sample.body, 'Northstar Coffee', RuleField.merchant),
        mark(sample.body, '2026-12-27', RuleField.transactionDate),
        mark(sample.body, '10:23:49', RuleField.transactionTime),
      ],
    );
    final restored = MailRule.fromJson(rule.toJson());
    final examples = [
      ('2026-12-27 10:23:49', '2026-12-27', '10:23:49'),
      ('28 Dec 2026 6:40 PM', '28 Dec 2026', '6:40 PM'),
      ('2026-12-29 unavailable', '2026-12-29', 'unavailable'),
      ('unavailable 10:23:49', 'unavailable', '10:23:49'),
      ('28 Dec 2026', '28 Dec 2026', null),
      ('6:40 PM', null, '6:40 PM'),
    ];
    for (final (timestamp, date, time) in examples) {
      final message = email(timestamp);
      final values = restored.match(message);
      expect(values, isNotNull, reason: timestamp);
      expect(values!.transactionDate, date, reason: timestamp);
      expect(values.transactionTime, time, reason: timestamp);
    }
  });

  test('Saves captured timestamps and independently falls back to sent time', () async {
    const body =
        'Card payment\nAmount: 280\nMerchant: Northstar Coffee\n'
        'Transaction date: 25/12/2026\nTransaction time: 6:40 PM\nReceipt ends.';
    MailMessage email(String text) => MailMessage.parse(
      1,
      Uint8List.fromList(
        utf8.encode(
          'From: bank@example.test\r\nSubject: Receipt\r\n'
          'Date: Sat, 26 Dec 2026 00:15:23 +0530\r\n\r\n$text',
        ),
      ),
    );

    final sample = email(body);
    final original = MailRule.fromSample(
      name: 'Card payment',
      sample: sample,
      marks: [
        mark(body, '280', RuleField.amount),
        mark(body, 'Northstar Coffee', RuleField.merchant),
        mark(body, '25/12/2026', RuleField.transactionDate),
        mark(body, '6:40 PM', RuleField.transactionTime),
      ],
    );
    final restored = MailRule.fromJson(
      jsonDecode(jsonEncode(original)) as Map<String, dynamic>,
    );
    expect(restored.sample.message.header.sentOffsetMinutes, 330);

    final store = _RecordingStore();
    final workspace = MailWorkspace(store);
    final cases = [
      (body, '25/12/2026', '6:40 PM', DateTime(2026, 12, 25, 18, 40).toUtc()),
      (
        body.replaceFirst('Transaction date: 25/12/2026\n', ''),
        null,
        '6:40 PM',
        DateTime(2026, 12, 26, 18, 40).toUtc(),
      ),
      (
        body.replaceFirst('Transaction time: 6:40 PM\n', ''),
        '25/12/2026',
        null,
        DateTime.utc(2026, 12, 24, 18, 45, 23),
      ),
      (
        body.replaceFirst(
          'Transaction date: 25/12/2026\nTransaction time: 6:40 PM\n',
          '',
        ),
        null,
        null,
        DateTime.utc(2026, 12, 25, 18, 45, 23),
      ),
      (
        body.replaceFirst('Transaction date: 25/12/2026', 'Transaction date:'),
        null,
        '6:40 PM',
        DateTime(2026, 12, 26, 18, 40).toUtc(),
      ),
      (
        body.replaceFirst('25/12/2026', 'unavailable'),
        'unavailable',
        '6:40 PM',
        DateTime(2026, 12, 26, 18, 40).toUtc(),
      ),
    ];
    for (final (candidate, date, time, expected) in cases) {
      final message = email(candidate);
      final values = restored.match(message);
      expect(values, isNotNull, reason: candidate);
      expect(values!.transactionDate, date);
      expect(values.transactionTime, time);
      await workspace.saveMatch(
        message,
        restored,
        values,
        categoryMatch: CategoryRuleSettings().resolve(
          values,
          restored.direction,
        ),
      );
      final saved = store.saved!;
      expect(saved.date, expected);
      expect(saved.values.transactionDate, date);
      expect(saved.values.transactionTime, time);
      expect(saved.ruleId, restored.id);
      expect(saved.ruleName, restored.name);
      expect(saved.emailBody, message.body);
    }
    expect(
      restored.match(
        email(body.replaceFirst('Merchant: Northstar Coffee\n', '')),
      ),
      isNull,
    );
  });

  test('A serialized rule captures changed values and skips ignored text', () {
    final sample = demoMessages.first;
    final rule = MailRule.fromSample(
      name: 'Harbor card payment',
      sample: sample,
      marks: [
        mark(sample.body, '280.00', RuleField.amount),
        mark(sample.body, 'Northstar Coffee', RuleField.merchant),
        mark(sample.body, '•• 4821', RuleField.instrument),
        mark(sample.body, 'HB-10494', RuleField.ignore),
      ],
    );

    final restored = MailRule.fromJson(
      jsonDecode(jsonEncode(rule)) as Map<String, dynamic>,
    );
    expect(restored.sample.message.hash, sample.hash);
    expect(restored.sample.message.body, sample.body);
    expect(restored.sample.marks.map((mark) => mark.field), [
      RuleField.amount,
      RuleField.merchant,
      RuleField.instrument,
      RuleField.ignore,
    ]);
    final match = restored.match(demoMessages[1]);
    expect(match?.amount, '1,250.50');
    expect(match?.amountMinor, 125050);
    expect(match?.merchant, 'Metro Market');
    expect(match?.instrument, '•• 7384');
    expect(restored.match(demoMessages[3]), isNull);

    final otherSender = MailMessage(
      header: const MailHeader(
        uid: 10,
        sender: 'someone@example.com',
        subject: 'An identical message',
      ),
      body: sample.body,
      hash: 'sample',
    );
    expect(restored.match(otherSender), isNull);
  });

  test(
    'Editing a stored rule retains its ID and requires its original email',
    () {
      final northstar = demoMessages.first;
      final metro = demoMessages[1];
      final original = MailRule.fromSample(
        name: 'Card payments',
        sample: northstar,
        paymentMode: PaymentMode.creditCard,
        marks: [
          mark(northstar.body, '280.00', RuleField.amount),
          mark(northstar.body, 'Northstar Coffee', RuleField.merchant),
          mark(northstar.body, '•• 4821', RuleField.instrument),
        ],
      );
      final json = original.toJson();
      expect(json['paymentMode'], 'credit_card');
      final restored = MailRule.fromJson(json);
      expect(restored.paymentMode, PaymentMode.creditCard);
      expect(
        MailRule.fromJson({...json}..remove('paymentMode')).paymentMode,
        PaymentMode.others,
      );
      final updated = MailRule.fromSample(
        name: 'Updated card payments',
        sample: restored.sample.message,
        marks: [
          ...restored.sample.marks,
          mark(northstar.body, 'HB-10494', RuleField.ignore),
        ],
        previous: restored,
      );
      expect(updated.id, original.id);
      expect(updated.paymentMode, PaymentMode.creditCard);
      expect(updated.match(metro)?.merchant, 'Metro Market');
      expect(updated.sample.message.hash, northstar.hash);
      expect(
        () => MailRule.fromSample(
          name: updated.name,
          sample: metro,
          marks: updated.sample.marks,
          previous: updated,
        ),
        throwsFormatException,
      );
    },
  );

  test('Payment instrument can be omitted and fixed text must match', () {
    const sample = MailMessage(
      header: MailHeader(
        uid: 1,
        sender: 'wallet@example.com',
        subject: 'Payment',
      ),
      body: 'Wallet credit received\n\nAmount: INR 700.00\nFrom: Priya Rao',
      hash: 'sample',
    );
    final rule = MailRule.fromSample(
      name: 'Wallet credit',
      sample: sample,
      direction: TransactionDirection.credit,
      marks: [
        mark(sample.body, '700.00', RuleField.amount),
        mark(sample.body, 'Priya Rao', RuleField.merchant),
      ],
    );
    const next = MailMessage(
      header: MailHeader(
        uid: 2,
        sender: 'wallet@example.com',
        subject: 'Payment',
      ),
      body: 'Wallet credit received\n\nAmount: INR 86.50\nFrom: Alex Patel',
      hash: 'next',
    );
    expect(rule.match(next)?.amount, '86.50');
    expect(
      MailRule.fromJson(rule.toJson()).direction,
      TransactionDirection.credit,
    );
    expect(rule.match(next)?.merchant, 'Alex Patel');
    expect(rule.match(next)?.instrument, isNull);
    expect(rule.paymentMode, PaymentMode.others);
    final changedFixedText = MailMessage(
      header: next.header,
      body: next.body.replaceFirst(
        'Wallet credit received',
        'Wallet credit reversed',
      ),
      hash: 'reversal',
    );
    expect(rule.match(changedFixedText), isNull);
  });

  test('Configured values round trip and only apply to matching mail', () {
    const sample = MailMessage(
      header: MailHeader(
        uid: 1,
        sender: 'wallet@example.com',
        subject: 'Payment',
      ),
      body: 'Wallet credit received\nAmount: INR 700.00\nFrom: Priya Rao',
      hash: 'sample',
    );
    final rule = MailRule.fromSample(
      name: 'Wallet credit',
      sample: sample,
      marks: [
        mark(sample.body, '700.00', RuleField.amount),
        mark(sample.body, 'Priya Rao', RuleField.merchant),
      ],
      configuredValues: {RuleField.instrument: '  Travel card  '},
    );
    final json = jsonDecode(jsonEncode(rule)) as Map<String, dynamic>;
    expect(json['configuredValues'], {'instrument': 'Travel card'});
    final restored = MailRule.fromJson(json);
    expect(restored.configuredValues, {RuleField.instrument: 'Travel card'});
    expect(restored.match(sample)?.instrument, 'Travel card');
    expect(
      restored.match(
        MailMessage(
          header: sample.header,
          body: sample.body.replaceFirst('credit received', 'credit reversed'),
          hash: 'reversal',
        ),
      ),
      isNull,
    );

    final legacy = MailRule.fromJson(json..remove('configuredValues'));
    expect(legacy.configuredValues, isEmpty);
    expect(legacy.match(sample)?.instrument, isNull);
    final updated = MailRule.fromSample(
      name: restored.name,
      sample: restored.sample.message,
      marks: restored.sample.marks,
      configuredValues: {RuleField.instrument: '  '},
      previous: restored,
    );
    expect(updated.id, restored.id);
    expect(updated.configuredValues, isEmpty);
    expect(updated.toJson(), isNot(contains('configuredValues')));
    expect(updated.match(sample)?.instrument, isNull);
  });

  test('Rejects unsupported or email-labeled configured values', () {
    final sample = demoMessages.first;
    final marks = [
      mark(sample.body, '280.00', RuleField.amount),
      mark(sample.body, 'Northstar Coffee', RuleField.merchant),
      mark(sample.body, '•• 4821', RuleField.instrument),
    ];
    final rule = MailRule.fromSample(
      name: 'Card payments',
      sample: sample,
      marks: marks,
    );

    for (final field in [RuleField.transactionDate, RuleField.instrument]) {
      expect(
        () => MailRule.fromSample(
          name: rule.name,
          sample: sample,
          marks: marks,
          configuredValues: {field: 'Configured text'},
        ),
        throwsFormatException,
      );
      expect(
        () => MailRule.fromJson({
          ...rule.toJson(),
          'configuredValues': {field.name: 'Configured text'},
        }),
        throwsFormatException,
      );
    }
  });

  test('Validates captured amounts and stores exact hundredths', () {
    MailMessage email(String amount) => MailMessage(
      header: const MailHeader(
        uid: 1,
        sender: 'bank@example.com',
        subject: 'Payment',
      ),
      body: 'Amount: $amount\nPaid to: Acme',
      hash: amount,
    );

    MailRule ruleFor(String amount) {
      final sample = email(amount);
      return MailRule.fromSample(
        name: 'Payment',
        sample: sample,
        marks: [
          mark(sample.body, amount, RuleField.amount),
          mark(sample.body, 'Acme', RuleField.merchant),
        ],
      );
    }

    final rule = ruleFor('15');
    expect(rule.direction, TransactionDirection.debit);
    expect(
      MailRule.fromJson(rule.toJson()..remove('direction')).direction,
      TransactionDirection.debit,
    );
    for (final (input, amountMinor) in [
      ('0.05', 5),
      ('45.5', 4550),
      ('1,234,567.89', 123456789),
      ('12,34,567.89', 123456789),
    ]) {
      final values = rule.match(email(input))!;
      expect(values.amountMinor, amountMinor);
      final json = values.toJson();
      expect(json['amountMinor'], amountMinor);
      expect(json, isNot(contains('amount')));
      expect(RuleValues.fromJson(json).amountMinor, amountMinor);
    }
    for (final input in ['INR 50', '50 paid', '1,25', '2.555', '-12', '1e3']) {
      expect(() => ruleFor(input), throwsFormatException);
      expect(rule.match(email(input)), isNull, reason: input);
    }
  });

  group('Category rules', () {
    const always = CategoryCondition(operator: CategoryOperator.always);
    const cafe = CategoryCondition(
      field: RuleField.merchant,
      operator: CategoryOperator.equals,
      value: ' cafe ',
    );
    final cafeRule = CategoryRule(
      id: 'cafe',
      name: 'Lunch',
      category: TransactionCategory.foodAndDining,
      conditions: [cafe],
    );
    final catchAll = CategoryRule(
      id: 'fallback',
      name: 'Catch all',
      category: TransactionCategory.others,
      conditions: [always],
    );
    const cafeValues = RuleValues(amountMinor: 1201, merchant: 'CafE');

    CategoryMatch resolve(CategoryRuleSettings settings, RuleValues values) =>
        settings.resolve(values, TransactionDirection.debit);

    test('keeps category priority and explicit Always through storage', () {
      const otherValues = RuleValues(amountMinor: 1201, merchant: 'Market');
      final original = CategoryRuleSettings(
        rules: [cafeRule, catchAll],
        debitDefault: TransactionCategory.groceries,
        creditDefault: TransactionCategory.salary,
      );
      final encoded = jsonDecode(jsonEncode(original)) as Map<String, dynamic>;
      expect(encoded, {
        'defaults': {'debit': 'groceries', 'credit': 'salary'},
        'rules': [
          {
            'id': 'cafe',
            'name': 'Lunch',
            'category': 'food_and_dining',
            'conditions': [
              {'operator': 'equals', 'field': 'merchant', 'value': ' cafe '},
            ],
          },
          {
            'id': 'fallback',
            'name': 'Catch all',
            'category': 'others',
            'conditions': [
              {'operator': 'always'},
            ],
          },
        ],
      });
      final restored = CategoryRuleSettings.fromJson(encoded);
      final cafeMatch = resolve(restored, cafeValues);
      expect(cafeMatch.category, cafeRule.category);
      expect(cafeMatch.ruleId, cafeRule.id);
      expect(cafeMatch.rulePosition, 1);
      final otherMatch = resolve(restored, otherValues);
      expect(otherMatch.category, catchAll.category);
      expect(otherMatch.ruleId, catchAll.id);
      expect(otherMatch.rulePosition, 2);

      final reversed = restored.copyWith(rules: [catchAll, cafeRule]);
      expect(resolve(reversed, cafeValues).ruleId, catchAll.id);
      expect(resolve(reversed, cafeValues).rulePosition, 1);
      expect(reversed.debitDefault, TransactionCategory.groceries);
      expect(reversed.creditDefault, TransactionCategory.salary);
    });

    test('skips incompatible rules and uses direction-specific defaults', () {
      final rules = CategoryRuleSettings(
        rules: [cafeRule, catchAll],
        debitDefault: TransactionCategory.travel,
        creditDefault: TransactionCategory.salary,
      );
      final credit = rules.resolve(cafeValues, TransactionDirection.credit);
      expect(credit.category, TransactionCategory.others);
      expect(credit.ruleId, catchAll.id);
      expect(credit.rulePosition, 2);

      final defaults = rules.copyWith(rules: []);
      expect(
        resolve(defaults, cafeValues).category,
        TransactionCategory.travel,
      );
      final creditFallback = defaults.resolve(
        cafeValues,
        TransactionDirection.credit,
      );
      expect(creditFallback.category, TransactionCategory.salary);
      expect(creditFallback.ruleId, isNull);
      expect(creditFallback.rulePosition, isNull);
      final empty = CategoryRuleSettings();
      for (final direction in TransactionDirection.values) {
        expect(
          empty.resolve(cafeValues, direction).category,
          TransactionCategory.others,
        );
      }
    });

    test(
      'compares exact amounts and normalized text and handles missing fields',
      () {
        const values = RuleValues(
          amountMinor: 123456789,
          merchant: '  CAFE ',
          transactionDate: ' 2026-12-28 ',
          transactionTime: '6:40 PM',
        );
        for (final (field, operator, operand, matches) in [
          (RuleField.amount, CategoryOperator.equals, '1,234,567.89', true),
          (RuleField.amount, CategoryOperator.notEquals, '12,34,567.89', false),
          (RuleField.amount, CategoryOperator.notEquals, '1,234,567.90', true),
          (
            RuleField.amount,
            CategoryOperator.greaterThan,
            '1,234,567.88',
            true,
          ),
          (
            RuleField.amount,
            CategoryOperator.greaterThan,
            '1,234,567.89',
            false,
          ),
          (RuleField.amount, CategoryOperator.lessThan, '1,234,567.90', true),
          (RuleField.amount, CategoryOperator.lessThan, '1,234,567.89', false),
          (RuleField.merchant, CategoryOperator.equals, ' cafe ', true),
          (RuleField.merchant, CategoryOperator.notEquals, 'cafe', false),
          (RuleField.merchant, CategoryOperator.notEquals, 'market', true),
          (RuleField.merchant, CategoryOperator.contains, ' Af ', true),
          (
            RuleField.transactionDate,
            CategoryOperator.equals,
            '2026-12-28',
            true,
          ),
          (RuleField.transactionTime, CategoryOperator.contains, ' pm ', true),
          (RuleField.instrument, CategoryOperator.equals, 'Visa', false),
          (RuleField.instrument, CategoryOperator.contains, 'Visa', false),
          (RuleField.instrument, CategoryOperator.notEquals, 'Visa', false),
        ]) {
          final settings = CategoryRuleSettings(
            rules: [
              CategoryRule(
                id: 'comparison',
                name: 'Comparison',
                category: cafeRule.category,
                conditions: [
                  CategoryCondition(
                    field: field,
                    operator: operator,
                    value: operand,
                  ),
                ],
              ),
            ],
          );
          final result = resolve(settings, values);
          expect(result.rulePosition, matches ? 1 : isNull);
          expect(
            result.category,
            matches ? cafeRule.category : TransactionCategory.others,
            reason: '${field.name} ${operator.name}',
          );
        }
      },
    );

    test('folds mixed connectors left to right', () {
      final settings = CategoryRuleSettings(
        rules: [
          CategoryRule(
            id: 'mixed',
            name: 'Mixed conditions',
            category: cafeRule.category,
            conditions: [
              cafe,
              const CategoryCondition(
                field: RuleField.amount,
                operator: CategoryOperator.greaterThan,
                value: '10',
                connector: CategoryConnector.and,
              ),
              const CategoryCondition(
                field: RuleField.instrument,
                operator: CategoryOperator.contains,
                value: 'visa',
                connector: CategoryConnector.or,
              ),
              const CategoryCondition(
                field: RuleField.transactionTime,
                operator: CategoryOperator.contains,
                value: 'PM',
                connector: CategoryConnector.and,
              ),
            ],
          ),
        ],
      );
      final restored = CategoryRuleSettings.fromJson(settings.toJson());
      final missingTime = resolve(
        restored,
        const RuleValues(amountMinor: 1201, merchant: 'Cafe'),
      );
      expect(missingTime.rulePosition, isNull);
      final rescuedByOr = resolve(
        restored,
        const RuleValues(
          amountMinor: 1201,
          merchant: 'Market',
          instrument: 'Visa',
          transactionTime: '6:40 PM',
        ),
      );
      expect(rescuedByOr.rulePosition, 1);
    });

    test('rejects invalid conditions on save and load', () {
      for (final conditions in <List<CategoryCondition>>[
        [],
        [always, cafe],
        [cafe, cafe],
        [
          const CategoryCondition(
            operator: CategoryOperator.equals,
            field: RuleField.amount,
            value: '12.001',
          ),
        ],
        [
          const CategoryCondition(
            operator: CategoryOperator.contains,
            field: RuleField.amount,
            value: '2',
          ),
        ],
      ]) {
        expect(
          () => CategoryRule(
            id: 'invalid',
            name: 'Invalid',
            category: cafeRule.category,
            conditions: conditions,
          ),
          throwsFormatException,
        );
        expect(
          () => CategoryRuleSettings.fromJson({
            ...CategoryRuleSettings().toJson(),
            'rules': [
              {
                ...cafeRule.toJson(),
                'conditions': [
                  for (final condition in conditions) condition.toJson(),
                ],
              },
            ],
          }),
          throwsFormatException,
        );
      }
    });

    test('validates compatible defaults and stable unique rule IDs', () {
      expect(
        () => CategoryRuleSettings(debitDefault: TransactionCategory.salary),
        throwsFormatException,
      );
      expect(
        () => CategoryRuleSettings(rules: [cafeRule, cafeRule]),
        throwsFormatException,
      );
      expect(
        () => CategoryRule(
          id: 'empty-name',
          name: ' ',
          category: cafeRule.category,
          conditions: [always],
        ),
        throwsFormatException,
      );
      final duplicateName = CategoryRule(
        id: 'second-cafe',
        name: ' Lunch ',
        category: cafeRule.category,
        conditions: [cafe],
      );
      expect(duplicateName.name, cafeRule.name);
      expect(
        CategoryRuleSettings(rules: [cafeRule, duplicateName]).rules,
        hasLength(2),
      );
    });
  });
}

class _RecordingStore extends CointrailStore {
  SavedTransaction? saved;

  @override
  Future<bool> saveTransaction(SavedTransaction transaction) async {
    saved = transaction;
    return true;
  }
}
