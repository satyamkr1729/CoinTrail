import 'dart:convert';

import 'package:cointrail/demo_mail.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/rules.dart';
import 'package:flutter_test/flutter_test.dart';

TextMark mark(String body, String selection, RuleField field) {
  final start = body.indexOf(selection);
  expect(start, isNonNegative, reason: selection);
  return TextMark(start, start + selection.length, field);
}

void main() {
  test('A serialized rule captures changed values and skips ignored text', () {
    final sample = demoMessages.first;
    final rule = MailRule.fromSample(
      name: 'Harbor card payment',
      sample: sample,
      marks: [
        mark(sample.body, 'INR 280.00', RuleField.amount),
        mark(sample.body, 'Northstar Coffee', RuleField.merchant),
        mark(sample.body, '•• 4821', RuleField.instrument),
        mark(sample.body, 'HB-10494', RuleField.ignore),
      ],
    );

    final restored = MailRule.fromJson(
      jsonDecode(jsonEncode(rule)) as Map<String, dynamic>,
    );
    expect(restored.sample?.message.hash, sample.hash);
    expect(restored.sample?.message.body, sample.body);
    expect(restored.sample?.marks.map((mark) => mark.field), [
      RuleField.amount,
      RuleField.merchant,
      RuleField.instrument,
      RuleField.ignore,
    ]);
    final match = restored.match(demoMessages[1]);
    expect(match?.amount, 'INR 1,250.50');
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
    'An older rule recovers labels from the original and keeps its ID on edit',
    () {
      final northstar = demoMessages.first;
      final metro = demoMessages[1];
      final original = MailRule.fromSample(
        name: 'Card payments',
        sample: northstar,
        marks: [
          mark(northstar.body, 'INR 280.00', RuleField.amount),
          mark(northstar.body, 'Northstar Coffee', RuleField.merchant),
          mark(northstar.body, '•• 4821', RuleField.instrument),
        ],
      );
      final legacy = MailRule.fromJson(original.toJson()..remove('sample'));
      expect(legacy.sample, isNull);
      expect(legacy.recoverMarks(metro), isNull);

      final recovered = legacy.recoverMarks(northstar)!;
      expect(
        recovered.map((mark) => northstar.body.substring(mark.start, mark.end)),
        ['INR 280.00', 'Northstar Coffee', '•• 4821'],
      );
      final updated = MailRule.fromSample(
        name: 'Card payments',
        sample: northstar,
        marks: [
          ...recovered,
          mark(northstar.body, 'HB-10494', RuleField.ignore),
        ],
        previous: legacy,
      );
      expect(updated.id, legacy.id);
      expect(updated.match(metro)?.merchant, 'Metro Market');
      expect(updated.sample?.message.hash, northstar.hash);
      expect(
        () => MailRule.fromSample(
          name: updated.name,
          sample: metro,
          marks: recovered,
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
      marks: [
        mark(sample.body, 'INR 700.00', RuleField.amount),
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
    expect(rule.match(next)?.amount, 'INR 86.50');
    expect(rule.match(next)?.merchant, 'Alex Patel');
    expect(rule.match(next)?.instrument, isNull);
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
}
