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
