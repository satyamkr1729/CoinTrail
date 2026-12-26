import 'package:cointrail/transaction_timestamp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final sentAt = DateTime.utc(2026, 12, 25, 20, 15, 45, 231, 17);

  test('preserves the source email instant when neither label is valid', () {
    expect(resolveTransactionTimestamp(sentAt: sentAt), same(sentAt));
    expect(
      resolveTransactionTimestamp(
        sentAt: sentAt,
        sentOffsetMinutes: 330,
        date: '31/04/2026',
        time: '24:00',
      ),
      same(sentAt),
    );
  });

  test('a date alone uses the email wall clock at its original offset', () {
    expect(
      resolveTransactionTimestamp(
        sentAt: sentAt,
        sentOffsetMinutes: 330,
        date: '2026-12-27',
      ),
      DateTime.utc(2026, 12, 26, 20, 15, 45, 231, 17),
    );
  });

  test('a time alone uses the email date even across an offset boundary', () {
    expect(
      resolveTransactionTimestamp(
        sentAt: sentAt,
        sentOffsetMinutes: 330,
        time: '12:20 AM',
      ),
      DateTime.utc(2026, 12, 25, 18, 50),
    );
    expect(
      resolveTransactionTimestamp(
        sentAt: DateTime.utc(2026, 12, 26, 1),
        sentOffsetMinutes: -300,
        time: '06:00',
      ),
      DateTime.utc(2026, 12, 25, 11),
    );
  });

  test('valid fields survive an invalid value in another field', () {
    expect(
      resolveTransactionTimestamp(
        sentAt: sentAt,
        date: '29/02/2026',
        time: '18:04',
      ),
      DateTime.utc(2026, 12, 25, 18, 4),
    );
    expect(
      resolveTransactionTimestamp(
        sentAt: sentAt,
        date: '29/02/2024',
        time: '12:60',
      ),
      DateTime.utc(2024, 2, 29, 20, 15, 45, 231, 17),
    );
  });

  test('reads day-first dates, unambiguous US dates and month names', () {
    final examples = {
      '5/12/26': DateTime.utc(2026, 12, 5),
      '12/27/2026': DateTime.utc(2026, 12, 27),
      '27th Dec. 2026': DateTime.utc(2026, 12, 27),
      'December 27, 2026': DateTime.utc(2026, 12, 27),
    };
    for (final entry in examples.entries) {
      expect(
        resolveTransactionTimestamp(
          sentAt: sentAt,
          date: entry.key,
          time: '00:00',
        ),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('parses explicit time offsets, meridiem, seconds and fractions', () {
    final examples = {
      '11:59:58.123456 p.m. Z': DateTime.utc(
        2026,
        12,
        26,
        23,
        59,
        58,
        123,
        456,
      ),
      '12:30 -0330': DateTime.utc(2026, 12, 26, 16),
      '12:30 PM UTC+05:30': DateTime.utc(2026, 12, 26, 7),
      '03:00 GMT': DateTime.utc(2026, 12, 26, 3),
    };
    for (final entry in examples.entries) {
      expect(
        resolveTransactionTimestamp(
          sentAt: sentAt,
          sentOffsetMinutes: 330,
          time: entry.key,
        ),
        entry.value,
        reason: entry.key,
      );
    }
  });
}
