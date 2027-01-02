import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/mail_content.dart';
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/sample_mail.dart';

TextMark mark(
  String text,
  String selection,
  RuleField field, {
  RuleTextSource source = RuleTextSource.body,
}) {
  final start = text.indexOf(selection);
  expect(start, isNonNegative, reason: selection);
  return TextMark(start, start + selection.length, field, source: source);
}

MailMessage emailWithText(String subject, String body) => MailMessage(
  header: MailHeader(id: '1', sender: 'bank@example.test', subject: subject),
  body: body,
  hash: '$subject\n$body',
);

void main() {
  group('Subject and body matching', () {
    const amount = 'Amount: 15';
    const merchant = 'Vendor: Acme';

    test(
      'Combines captures with overlapping offsets in different sections',
      () {
        final sample = emailWithText(amount, merchant);
        final rule = MailRule.fromSample(
          name: 'Card receipt',
          sample: sample,
          marks: [
            mark(
              amount,
              '15',
              RuleField.amount,
              source: RuleTextSource.subject,
            ),
            mark(merchant, 'Acme', RuleField.merchant),
          ],
        );
        final restored = MailRule.fromJson(
          jsonDecode(jsonEncode(rule)) as Map<String, dynamic>,
        );

        expect(
          restored.sample.marks.map((mark) => (mark.source, mark.start)),
          unorderedEquals([
            (RuleTextSource.subject, 8),
            (RuleTextSource.body, 8),
          ]),
        );
        final match = restored.match(
          emailWithText('Amount: 20', 'Vendor: Cafe'),
        );
        expect(match?.amountMinor, 2000);
        expect(match?.merchant, 'Cafe');
        final failures = <Map<String, Object>>[];
        expect(
          restored.match(
            emailWithText('Payment: 20', 'Vendor: Cafe'),
            trace: (event, fields) {
              if (event == 'block_failed') failures.add(fields);
            },
          ),
          isNull,
        );
        expect(failures.single['source'], 'subject');
        expect(failures.single, isNot(contains('expected')));
        expect(
          restored.match(emailWithText('Amount: 20', 'Account: Cafe')),
          isNull,
        );
      },
    );

    test('Older rules now require the exact saved subject', () {
      const body = '$amount\n$merchant';
      final sample = emailWithText('Card receipt', body);
      final rule = MailRule.fromSample(
        name: 'Card receipt',
        sample: sample,
        marks: [
          mark(body, '15', RuleField.amount),
          mark(body, 'Acme', RuleField.merchant),
        ],
      );
      final legacyJson = rule.toJson()..remove('subjectBlocks');
      final sampleJson = legacyJson['sample'] as Map<String, dynamic>;
      for (final mark in sampleJson['marks'] as List) {
        (mark as Map<String, dynamic>).remove('source');
      }
      final restored = MailRule.fromJson(legacyJson);

      expect(restored.match(sample)?.amountMinor, 1500);
      expect(
        restored
            .match(emailWithText('Card receipt', 'Amount: 20\nVendor: Cafe'))
            ?.merchant,
        'Cafe',
      );
      for (final subject in [
        'card receipt',
        'Card  receipt',
        'Card receipt!',
        '',
      ]) {
        expect(
          restored.match(emailWithText(subject, body)),
          isNull,
          reason: subject,
        );
      }
    });

    test('Compares an unmarked body exactly, including an empty body', () {
      const subject = '$amount | $merchant';
      for (final body in ['', 'Payment received.']) {
        final rule = MailRule.fromSample(
          name: 'Card receipt',
          sample: emailWithText(subject, body),
          marks: [
            mark(
              subject,
              '15',
              RuleField.amount,
              source: RuleTextSource.subject,
            ),
            mark(
              subject,
              'Acme',
              RuleField.merchant,
              source: RuleTextSource.subject,
            ),
          ],
        );
        final restored = MailRule.fromJson(rule.toJson());

        expect(restored.match(emailWithText(subject, body))?.merchant, 'Acme');
        for (final differentBody in [
          if (body.isNotEmpty) '',
          '$body ',
          'payment received.',
          'Payment received!',
        ]) {
          expect(
            restored.match(emailWithText(subject, differentBody)),
            isNull,
            reason: differentBody,
          );
        }
      }
    });

    test('Allows the body to vary when explicitly marked as ignored', () {
      const subject = '$amount | $merchant';
      const body = 'Boilerplate';
      final rule = MailRule.fromSample(
        name: 'Card receipt',
        sample: emailWithText(subject, body),
        marks: [
          mark(subject, '15', RuleField.amount, source: RuleTextSource.subject),
          mark(
            subject,
            'Acme',
            RuleField.merchant,
            source: RuleTextSource.subject,
          ),
          mark(body, body, RuleField.ignore),
        ],
      );
      final restored = MailRule.fromJson(rule.toJson());

      expect(restored.match(emailWithText(subject, ''))?.merchant, 'Acme');
      expect(
        restored.match(emailWithText(subject, 'Another body'))?.merchant,
        'Acme',
      );
      expect(restored.match(emailWithText('Different subject', body)), isNull);
    });

    test('Keeps both sections checked when a body timestamp row is absent', () {
      const subject = '$amount | $merchant';
      const body = 'Transaction time: 6:40 PM';
      final rule = MailRule.fromSample(
        name: 'Card receipt',
        sample: emailWithText(subject, body),
        marks: [
          mark(subject, '15', RuleField.amount, source: RuleTextSource.subject),
          mark(
            subject,
            'Acme',
            RuleField.merchant,
            source: RuleTextSource.subject,
          ),
          mark(body, '6:40 PM', RuleField.transactionTime),
        ],
      );

      expect(
        rule.match(emailWithText(subject, body))?.transactionTime,
        '6:40 PM',
      );
      expect(rule.match(emailWithText(subject, ''))?.merchant, 'Acme');
      expect(rule.match(emailWithText(subject, 'Other body')), isNull);
      expect(rule.match(emailWithText('Different subject', '')), isNull);
    });

    test(
      'Keeps fixed subject text when a subject timestamp value is absent',
      () {
        const subject = 'Card alert time: 6:40 PM';
        const body = '$amount\n$merchant';
        final rule = MailRule.fromSample(
          name: 'Card receipt',
          sample: emailWithText(subject, body),
          marks: [
            mark(
              subject,
              '6:40 PM',
              RuleField.transactionTime,
              source: RuleTextSource.subject,
            ),
            mark(body, '15', RuleField.amount),
            mark(body, 'Acme', RuleField.merchant),
          ],
        );

        final match = rule.match(emailWithText('Card alert time:', body));
        expect(match?.merchant, 'Acme');
        expect(match?.transactionTime, isNull);
        expect(rule.match(emailWithText('Card alert', body)), isNull);
      },
    );
  });

  group('Spacing differences', () {
    const padding = '\u200c \u200b \u034f';
    const padded =
        '$padding\n\n\n  Card  payment\n\n$padding\n\n'
        ' Amount:  280\n\n\n\n Merchant:   Acme\n$padding\n Thank you\n$padding';
    const clean = 'Card payment\n\nAmount: 280\n\nMerchant: Acme\nThank you';
    const subjectOnly = 'Amount: 280 | Merchant: Acme';

    MailRule ruleFor(String subject, String body, List<TextMark> marks) =>
        MailRule.fromJson(
          jsonDecode(
            jsonEncode(
              MailRule.fromSample(
                name: 'Card payment',
                sample: emailWithText(subject, body),
                marks: marks,
              ),
            ),
          ) as Map<String, dynamic>,
        );

    MailRule bodyRule(String body) => ruleFor('Receipt', body, [
      mark(body, '280', RuleField.amount),
      mark(body, 'Acme', RuleField.merchant),
    ]);

    MailRule subjectRule(String body, [List<TextMark> bodyMarks = const []]) =>
        ruleFor(subjectOnly, body, [
          mark(
            subjectOnly,
            '280',
            RuleField.amount,
            source: RuleTextSource.subject,
          ),
          mark(
            subjectOnly,
            'Acme',
            RuleField.merchant,
            source: RuleTextSource.subject,
          ),
          ...bodyMarks,
        ]);

    String withValues(String body) =>
        body.replaceFirst('280', '1,250.50').replaceFirst('Acme', 'Cafe');

    test('Body rules match padded and clean mail without being rewritten', () {
      for (final saved in [padded, clean]) {
        final rule = bodyRule(saved);
        for (final body in [padded, clean]) {
          final values = rule.match(emailWithText('Receipt', withValues(body)));
          expect(values?.amountMinor, 125050);
          expect(values?.merchant, 'Cafe');
        }
        for (final body in [
          clean.replaceFirst('Card payment', 'Card refund'),
          clean.replaceFirst('Thank you', 'Declined'),
          clean.replaceFirst('Thank you', ''),
          clean.replaceFirst('\n\nMerchant', ' Merchant'),
        ]) {
          expect(
            rule.match(emailWithText('Receipt', body)),
            isNull,
            reason: body,
          );
        }
      }

      final json = bodyRule(padded).toJson();
      expect((json['sample'] as Map)['body'], padded);
      final literals = [
        for (final part in (json['blocks'] as List).single as List)
          (part as Map)['text'] as String?,
      ];
      expect(literals, [
        '$padding\n\n\n  Card  payment\n\n$padding\n\n Amount:  ',
        null,
        '\n\n\n\n Merchant:   ',
        null,
        '\n$padding\n Thank you\n$padding',
      ]);
    });

    test('Fields next to padding at the block edges keep their boundaries', () {
      const body = '$padding\nAcme\npaid you 280\n$padding';
      final rule = bodyRule(body);
      for (final next in [
        'Cafe Uno\npaid you 1,250.50',
        '$padding\nCafe Uno\n$padding\npaid you 1,250.50\n$padding',
      ]) {
        final values = rule.match(emailWithText('Receipt', next));
        expect(values?.amountMinor, 125050, reason: next);
        expect(values?.merchant, 'Cafe Uno', reason: next);
      }
      expect(
        rule.match(emailWithText('Receipt', 'Cafe\npaid you 20 points')),
        isNull,
      );
    });

    test('Unmarked bodies ignore spacing but not words or line breaks', () {
      for (final saved in [padded, clean]) {
        final rule = subjectRule(saved);
        for (final body in [padded, clean]) {
          expect(
            rule.match(emailWithText(subjectOnly, body))?.merchant,
            'Acme',
          );
        }
        for (final body in [
          clean.replaceFirst('payment', 'refund'),
          clean.replaceFirst('Card payment', 'payment Card'),
          clean.replaceFirst('\nThank', ' Thank'),
          clean.replaceFirst('Card payment', 'Card\npayment'),
          '$clean ',
        ]) {
          expect(
            rule.match(emailWithText(subjectOnly, body)),
            isNull,
            reason: body,
          );
        }
      }
      final invisible = subjectRule(padding);
      expect(invisible.match(emailWithText(subjectOnly, '')), isNotNull);
      expect(invisible.match(emailWithText(subjectOnly, ' ')), isNull);
      expect(invisible.match(emailWithText(subjectOnly, 'Hello')), isNull);
    });

    test('A padding-only block before ignored text matches any mail', () {
      const body = '$padding\nPromotion\nAmount: 280\nMerchant: Acme';
      final rule = ruleFor('Receipt', body, [
        mark(body, 'Promotion', RuleField.ignore),
        mark(body, '280', RuleField.amount),
        mark(body, 'Acme', RuleField.merchant),
      ]);
      final values = rule.match(
        emailWithText('Receipt', 'Offer\nAmount: 20\nMerchant: Cafe'),
      );
      expect(values?.amountMinor, 2000);
      expect(values?.merchant, 'Cafe');
      expect(
        rule.match(emailWithText('Receipt', 'Offer\nTotal: 20\nFrom: Cafe')),
        isNull,
      );
    });

    test('Padding left by an absent timestamp row does not match any body', () {
      const body = '$padding\nTransaction time: 6:40 PM';
      final rule = subjectRule(body, [
        mark(body, '6:40 PM', RuleField.transactionTime),
      ]);
      for (final absent in ['', padding]) {
        expect(
          rule.match(emailWithText(subjectOnly, absent))?.merchant,
          'Acme',
        );
      }
      expect(rule.match(emailWithText(subjectOnly, 'Other body')), isNull);
    });

    group('Space-only lines saved from older plain text mail', () {
      const saved =
          'Dear Customer, \n \n  \n \u00a0 \n   \n  Amount: 280 \n \n    \n  \n'
          'Paid to: Acme \n  \n \nThanks';
      const tidied =
          'Dear Customer,\n\n  Amount: 280\n\nPaid to: Acme\n\nThanks';

      test('match tidied mail', () {
        final values = bodyRule(saved)
            .match(emailWithText('Receipt', withValues(tidied)));
        expect(values?.amountMinor, 125050);
        expect(values?.merchant, 'Cafe');

        final rule = subjectRule(saved);
        expect(rule.match(emailWithText(subjectOnly, tidied)), isNotNull);
        expect(
          rule.match(
            emailWithText(
              subjectOnly,
              tidied.replaceFirst('Customer', 'Member'),
            ),
          ),
          isNull,
        );
      });

      test('match tidied mail with or without a timestamp row', () {
        final body = saved.replaceFirst(
          'Paid to',
          'Paid on: 25/12/2026 6:40 PM \n  \n \u00a0 \n \nPaid to',
        );
        final rule = ruleFor('Receipt', body, [
          mark(body, '280', RuleField.amount),
          mark(body, '25/12/2026', RuleField.transactionDate),
          mark(body, '6:40 PM', RuleField.transactionTime),
          mark(body, 'Acme', RuleField.merchant),
        ]);
        for (final (row, date, time) in [
          ('Paid on: 26/12/2026 7:15 AM\n\n', '26/12/2026', '7:15 AM'),
          ('', null, null),
        ]) {
          final next = withValues(tidied)
              .replaceFirst('Paid to', '${row}Paid to');
          final values = rule.match(emailWithText('Receipt', next));
          expect(values?.amountMinor, 125050, reason: next);
          expect(values?.merchant, 'Cafe', reason: next);
          expect(values?.transactionDate, date, reason: next);
          expect(values?.transactionTime, time, reason: next);
        }
      });
    });

    test('Deeply indented plain text mail matches collapsed indentation', () {
      String indented(String date, String amount, String merchant) {
        final indent = ' ' * 36;
        return [
          '$date Dear Customer,',
          "${' ' * 29}Here's the summary of your Credit Card Transaction:",
          '${indent}Transaction Amount:',
          '${indent}INR\u00a0$amount',
          '${indent}Merchant Name:',
          '$indent$merchant',
        ].join('\n\n');
      }

      String collapsed(String body) => body.replaceAll(RegExp(' +'), ' ');

      final old = indented('01-01-2027', '50', 'Example Shop');
      final next = indented('02-01-2027', '315', 'Corner Cafe');
      for (final (saved, body) in [
        (old, collapsed(next)),
        (collapsed(old), next),
      ]) {
        for (final (field, date) in [
          (RuleField.transactionDate, '02-01-2027'),
          (RuleField.ignore, null),
        ]) {
          final values = ruleFor('Receipt', saved, [
            mark(saved, '01-01-2027', field),
            mark(saved, '50', RuleField.amount),
            mark(saved, 'Example Shop', RuleField.merchant),
          ]).match(emailWithText('Receipt', body));
          expect(values?.amountMinor, 31500, reason: body);
          expect(values?.merchant, 'Corner Cafe', reason: body);
          expect(values?.transactionDate, date, reason: body);
        }
      }

      final rule = subjectRule(old);
      final tidied = collapsed(old);
      expect(rule.match(emailWithText(subjectOnly, tidied)), isNotNull);
      expect(
        rule.match(
          emailWithText(subjectOnly, tidied.replaceFirst('Credit', 'Debit')),
        ),
        isNull,
      );
    });

    test('Lines of special spaces or blank symbols match tidied mail', () {
      for (final character in [
        '\u2003',
        '\u202f',
        '\u3000',
        '\u2028',
        '\f',
        '\u2800',
        '\u3164',
      ]) {
        final reason = 'U+${character.codeUnitAt(0).toRadixString(16)}';
        final line = '$character$character\n';
        final spaced = '$line${clean.replaceAll('\n', '\n$line')}\n$line';
        for (final (saved, next) in [(spaced, clean), (clean, spaced)]) {
          final values = bodyRule(saved)
              .match(emailWithText('Receipt', withValues(next)));
          expect(values?.amountMinor, 125050, reason: reason);
          expect(values?.merchant, 'Cafe', reason: reason);

          final rule = subjectRule(saved);
          expect(
            rule.match(emailWithText(subjectOnly, next)),
            isNotNull,
            reason: reason,
          );
          expect(
            rule.match(
              emailWithText(
                subjectOnly,
                next.replaceFirst('payment', 'refund'),
              ),
            ),
            isNull,
            reason: reason,
          );
        }
      }
    });

    test('Long padding is matched quickly', () {
      final long = '${'\u200c ' * 2000}\n' * 20;
      final rule = bodyRule('$long$clean');
      final stopwatch = Stopwatch()..start();
      expect(rule.match(emailWithText('Receipt', '$long$clean')), isNotNull);
      expect(
        rule.match(emailWithText('Receipt', 'Card payment\n${long}Other')),
        isNull,
      );
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    });
  });

  test('Keeps date and time captures separated on the same line', () {
    MailMessage email(String timestamp) => MailMessage(
      header: MailHeader(
        id: '1',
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

  test('Saves captured timestamps with date and time defaults', () async {
    const body =
        'Card payment\nAmount: 280\nMerchant: Northstar Coffee\n'
        'Transaction date: 25/12/2026\nTransaction time: 6:40 PM\nReceipt ends.';
    MailMessage email(String text) => MailMessage.parse(
      '1',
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
        DateTime(2026, 12, 25).toUtc(),
      ),
      (
        body.replaceFirst('Transaction time: 6:40 PM', 'Transaction time:'),
        '25/12/2026',
        null,
        DateTime(2026, 12, 25).toUtc(),
      ),
      (
        body.replaceFirst('6:40 PM', '12:60'),
        '25/12/2026',
        '12:60',
        DateTime(2026, 12, 25).toUtc(),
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
      expect(saved.date, expected, reason: candidate);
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
        mark(
          sample.header.subject,
          'Northstar Coffee',
          RuleField.ignore,
          source: RuleTextSource.subject,
        ),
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
    expect(
      restored.sample.marks.map((mark) => mark.field),
      unorderedEquals([
        RuleField.ignore,
        RuleField.amount,
        RuleField.merchant,
        RuleField.instrument,
        RuleField.ignore,
      ]),
    );
    final match = restored.match(demoMessages[1]);
    expect(match?.amount, '1,250.50');
    expect(match?.amountMinor, 125050);
    expect(match?.merchant, 'Metro Market');
    expect(match?.instrument, '•• 7384');
    expect(restored.match(demoMessages[3]), isNull);

    final otherSender = MailMessage(
      header: const MailHeader(
        id: '10',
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
          mark(
            northstar.header.subject,
            'Northstar Coffee',
            RuleField.ignore,
            source: RuleTextSource.subject,
          ),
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
        id: '1',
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
        id: '2',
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
        id: '1',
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
      configuredValues: {
        RuleField.instrument: '  Travel card  ',
        RuleField.description: '  Monthly top-up  ',
      },
    );
    final json = jsonDecode(jsonEncode(rule)) as Map<String, dynamic>;
    expect(json['configuredValues'], {
      'instrument': 'Travel card',
      'description': 'Monthly top-up',
    });
    final restored = MailRule.fromJson(json);
    expect(restored.configuredValues, {
      RuleField.instrument: 'Travel card',
      RuleField.description: 'Monthly top-up',
    });
    expect(restored.match(sample)?.instrument, 'Travel card');
    expect(restored.match(sample)?.description, 'Monthly top-up');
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
    expect(legacy.match(sample)!.description, isNull);
    final updated = MailRule.fromSample(
      name: restored.name,
      sample: restored.sample.message,
      marks: restored.sample.marks,
      configuredValues: {
        RuleField.instrument: '  ',
        RuleField.description: '  ',
      },
      previous: restored,
    );
    expect(updated.id, restored.id);
    expect(updated.configuredValues, isEmpty);
    expect(updated.toJson(), isNot(contains('configuredValues')));
    expect(updated.match(sample)?.instrument, isNull);
    expect(updated.match(sample)!.description, isNull);
  });

  test('Defaults an omitted or blank merchant to NA for amount-only rules', () {
    const subject = 'Wallet receipt';
    const body = 'Amount: 12.30';
    const merchantOptions = <Map<RuleField, String>>[
      {},
      {RuleField.merchant: '  '},
    ];
    for (final configuredValues in merchantOptions) {
      final rule = MailRule.fromSample(
        name: 'Wallet receipt',
        sample: emailWithText(subject, body),
        marks: [mark(body, '12.30', RuleField.amount)],
        configuredValues: configuredValues,
      );
      final restored = MailRule.fromJson(rule.toJson());
      final merchantEvents = <Map<String, Object>>[];
      final match = restored.match(
        emailWithText(subject, 'Amount: 34.56'),
        trace: (event, fields) {
          if (event == 'merchant_resolved') merchantEvents.add(fields);
        },
      );
      expect(restored.configuredValues, isEmpty);
      expect(restored.merchantSource, 'defaulted');
      expect(merchantEvents, [
        {'merchantSource': 'defaulted'},
      ]);
      expect(match?.amountMinor, 3456);
      expect(match?.merchant, 'NA');
      expect(match?.merchantDisplayName, 'Not Available');
      expect(match?.toJson()['merchant'], 'NA');
      expect(restored.match(emailWithText(subject, 'Amount: invalid')), isNull);
    }
  });

  test('Resolves a trimmed configured merchant after a rule round trip', () {
    const subject = 'Wallet receipt';
    const body = 'Amount: 12.30';
    final rule = MailRule.fromSample(
      name: 'Wallet receipt',
      sample: emailWithText(subject, body),
      marks: [mark(body, '12.30', RuleField.amount)],
      configuredValues: {RuleField.merchant: '  My Wallet  '},
    );
    final saved = jsonDecode(jsonEncode(rule)) as Map<String, dynamic>;
    final restored = MailRule.fromJson(saved);
    final match = restored.match(emailWithText(subject, 'Amount: 34.56'));

    expect(saved['configuredValues'], {'merchant': 'My Wallet'});
    expect(restored.merchantSource, 'configured');
    expect(match?.merchant, 'My Wallet');
    expect(match?.merchantDisplayName, 'My Wallet');
    expect(restored.match(emailWithText('Monthly statement', body)), isNull);
  });

  test('Keeps a labeled merchant part of the matching template', () {
    const subject = 'Wallet receipt';
    const body = 'Amount: 12.30\nMerchant: Acme';
    final rule = MailRule.fromSample(
      name: 'Wallet receipt',
      sample: emailWithText(subject, body),
      marks: [
        mark(body, '12.30', RuleField.amount),
        mark(body, 'Acme', RuleField.merchant),
      ],
    );
    final match = rule.match(
      emailWithText(subject, 'Amount: 34.56\nMerchant: Cafe'),
    );

    expect(rule.merchantSource, 'captured');
    expect(match?.merchant, 'Cafe');
    expect(rule.match(emailWithText(subject, 'Amount: 34.56')), isNull);
    expect(
      rule.match(emailWithText(subject, 'Amount: 34.56\nMerchant:   ')),
      isNull,
    );
  });

  test('Keeps a labeled description part of the matching template', () {
    const subject = 'Wallet receipt';
    const body = 'Amount: 12.30\nNote: Team lunch';
    final rule = MailRule.fromSample(
      name: 'Wallet receipt',
      sample: emailWithText(subject, body),
      marks: [
        mark(body, '12.30', RuleField.amount),
        mark(body, 'Team lunch', RuleField.description),
      ],
    );
    final restored = MailRule.fromJson(
      jsonDecode(jsonEncode(rule)) as Map<String, dynamic>,
    );
    final match = restored.match(
      emailWithText(subject, 'Amount: 34.56\nNote: Client dinner'),
    )!;

    expect(match.description, 'Client dinner');
    expect(RuleValues.fromJson(match.toJson()).description, 'Client dinner');
    expect(restored.match(emailWithText(subject, 'Amount: 34.56')), isNull);
    expect(
      restored.match(emailWithText(subject, 'Amount: 34.56\nNote:   ')),
      isNull,
    );
  });

  test('Rejects unsupported or email-labeled configured values', () {
    final sample = demoMessages.first;
    final marks = [
      mark(sample.body, '280.00', RuleField.amount),
      mark(sample.body, 'Northstar Coffee', RuleField.merchant),
      mark(sample.body, '•• 4821', RuleField.instrument),
      mark(sample.body, 'HB-10494', RuleField.description),
    ];
    final rule = MailRule.fromSample(
      name: 'Card payments',
      sample: sample,
      marks: marks,
    );

    for (final field in [
      RuleField.transactionDate,
      RuleField.instrument,
      RuleField.merchant,
      RuleField.description,
    ]) {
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
        id: '1',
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
          description: ' Team LUNCH ',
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
          (RuleField.description, CategoryOperator.equals, 'team lunch', true),
          (RuleField.description, CategoryOperator.equals, 'lunch', false),
          (
            RuleField.description,
            CategoryOperator.notEquals,
            'team lunch',
            false,
          ),
          (RuleField.description, CategoryOperator.notEquals, 'dinner', true),
          (RuleField.description, CategoryOperator.contains, ' Lunch ', true),
          (RuleField.description, CategoryOperator.contains, 'dinner', false),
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

    test('never matches a missing description', () {
      for (final operator in CategoryOperator.forField(RuleField.description)) {
        final settings = CategoryRuleSettings(
          rules: [
            CategoryRule(
              id: 'description',
              name: 'Description',
              category: cafeRule.category,
              conditions: [
                CategoryCondition(
                  field: RuleField.description,
                  operator: operator,
                  value: 'lunch',
                ),
              ],
            ),
          ],
        );
        expect(
          resolve(settings, cafeValues).rulePosition,
          isNull,
          reason: operator.name,
        );
      }
    });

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
