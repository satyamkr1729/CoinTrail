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

  test('a time alone uses the email date and the device time zone', () {
    expect(
      resolveTransactionTimestamp(
        sentAt: sentAt,
        sentOffsetMinutes: 330,
        time: '12:20 AM',
      ),
      DateTime(2026, 12, 26, 0, 20).toUtc(),
    );
    expect(
      resolveTransactionTimestamp(
        sentAt: DateTime.utc(2026, 12, 26, 1),
        sentOffsetMinutes: -300,
        time: '06:00',
      ),
      DateTime(2026, 12, 25, 6).toUtc(),
    );
  });

  test('an unzoned receipt time preserves the local transaction day', () {
    for (final (transactionDate, month) in [
      ('24-12-2026', 12),
      ('24-06-2026', 6),
    ]) {
      final instant = resolveTransactionTimestamp(
        sentAt: sentAt,
        sentOffsetMinutes: 0,
        date: transactionDate,
        time: '08:46 PM',
      );
      final local = DateTime(2026, month, 24, 20, 46);
      expect(instant.isUtc, isTrue);
      expect(instant, local.toUtc());
      expect(instant.toLocal().day, 24);
    }
  });

  test('valid fields survive an invalid value in another field', () {
    expect(
      resolveTransactionTimestamp(
        sentAt: sentAt,
        date: '29/02/2026',
        time: '18:04',
      ),
      DateTime(2026, 12, 25, 18, 4).toUtc(),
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
      '5/12/26': DateTime(2026, 12, 5).toUtc(),
      '12/27/2026': DateTime(2026, 12, 27).toUtc(),
      '27th Dec. 2026': DateTime(2026, 12, 27).toUtc(),
      'December 27, 2026': DateTime(2026, 12, 27).toUtc(),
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
