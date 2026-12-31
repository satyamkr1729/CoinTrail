import 'dart:convert';

import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mailbox.dart';
import 'package:flutter_test/flutter_test.dart';

import 'sent_date.dart';

void main() {
  MailHeader sent(DateTime instant, int offset) => MailHeader.parse(
    '1',
    ascii.encode('Date: ${sentDate(instant, offset)}\r\n\r\n'),
  );

  test('matches sent dates as whole days in the device time zone', () {
    // The last two change to and from daylight saving time in the US.
    for (final day in [
      DateTime(2026, 5, 1),
      DateTime(2026, 3, 8),
      DateTime(2026, 11, 1),
    ]) {
      final nextDay = DateTime(day.year, day.month, day.day + 1);
      final before = day.subtract(const Duration(seconds: 1));
      final last = nextDay.subtract(const Duration(seconds: 1));
      final single = MailboxQuery(start: day, end: day);
      final from = MailboxQuery(start: day);
      final until = MailboxQuery(end: day);
      for (final offset in sentOffsets) {
        for (final (instant, expected) in [
          (before, (single: false, from: false, until: true)),
          (day, (single: true, from: true, until: true)),
          (last, (single: true, from: true, until: true)),
          (nextDay, (single: false, from: true, until: false)),
        ]) {
          final header = sent(instant, offset);
          expect(
            (
              single: single.matches(header),
              from: from.matches(header),
              until: until.matches(header),
            ),
            expected,
            reason: '$instant stamped $offset minutes from UTC',
          );
        }
      }
    }
  });

  test('matches mail without a sent date only when no date is given', () {
    const header = MailHeader(sender: 'bank@example.test', subject: 'Receipt');
    final day = DateTime(2026, 5, 1);
    expect(const MailboxQuery(subject: 'receipt').matches(header), isTrue);
    expect(MailboxQuery(start: day).matches(header), isFalse);
    expect(MailboxQuery(end: day).matches(header), isFalse);
  });
}
