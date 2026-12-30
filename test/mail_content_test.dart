import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/mail_content.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('preserves UTF-8 sender addresses and subjects for inbox search', () {
    final header = MailHeader.parse(
      '1',
      utf8.encode(
        'From: Alerts <Àlerts@bücher.example>\r\nSubject: Résumé\r\n\r\n',
      ),
    );
    expect(header.sender, 'àlerts@bücher.example');
    expect(header.subject, 'Résumé');
  });

  test('keeps the sent time in UTC and preserves its original offset', () {
    final dates = [
      ('Thu, 25 Dec 2025 01:15 +0530', DateTime.utc(2025, 12, 24, 19, 45), 330),
      (
        '26 Dec 2025 23:40:20 -0430',
        DateTime.utc(2025, 12, 27, 4, 10, 20),
        -270,
      ),
      ('26 Dec 2025 09:15:00 UTC', DateTime.utc(2025, 12, 26, 9, 15), 0),
      ('26 Dec 2025 09:15:00 -0000', DateTime.utc(2025, 12, 26, 9, 15), null),
      ('31 Dec 99 23:00 EST', DateTime.utc(2000, 1, 1, 4), -300),
      ('12 Jun 26 01:00 PDT', DateTime.utc(2026, 6, 12, 8), -420),
    ];

    for (final (date, expectedTime, expectedOffset) in dates) {
      final header = MailHeader.parse(
        '12',
        ascii.encode('Date: $date\r\n\r\n'),
      );
      expect(header.date, expectedTime, reason: date);
      expect(header.date!.isUtc, isTrue, reason: date);
      expect(header.sentOffsetMinutes, expectedOffset, reason: date);
    }
  });

  test('prefers the text MIME alternative and decodes quoted-printable', () {
    const source =
        'From: Example Bank <alerts@example.test>\r\n'
        'Subject: =?UTF-8?Q?Payment_=E2=82=B9?=\r\n'
        'Content-Type: multipart/alternative; boundary=notice\r\n'
        '\r\n'
        '--notice\r\n'
        'Content-Type: text/plain; charset=utf-8\r\n'
        'Content-Transfer-Encoding: quoted-printable\r\n'
        '\r\n'
        'Amount: =E2=82=B9123.45\r\n'
        '--notice\r\n'
        'Content-Type: text/html; charset=utf-8\r\n'
        '\r\n'
        '<p>Amount from the HTML alternative</p>\r\n'
        '--notice--\r\n';
    final mail = MailMessage.parse(
      '12',
      Uint8List.fromList(utf8.encode(source)),
    );

    expect(mail.header.sender, 'alerts@example.test');
    expect(mail.header.subject, 'Payment ₹');
    expect(mail.body, 'Amount: ₹123.45');
  });

  test('falls back to HTML and preserves rows, lists and line breaks', () {
    const source =
        'From: alerts@example.test\n'
        'Content-Type: multipart/mixed; boundary=notice\n\n'
        '--notice\n'
        'Content-Type: text/plain; name="statement.txt"\n'
        'Content-Disposition: attachment; filename="statement.txt"\n\n'
        'Ignore the text file\n'
        '--notice\n'
        'Content-Type: text/html; charset=UTF-8\n\n'
        '<p>Transaction confirmed</p>'
        '<p style="display: none;">Invisible preheader</p>'
        '<table><tr><th>Field</th><th>Value</th></tr>'
        '<tr><td>Amount</td><td>₹20.00</td></tr>'
        '<tr><td>Card</td><td>Visa<br>1234</td></tr></table>'
        '<ol start="2"><li>First <ul><li>Nested</li></ul></li>'
        '<li>Next</li></ol><script>Ignore script</script>\n'
        '--notice--\n';
    final mail = MailMessage.parse(
      '7',
      Uint8List.fromList(utf8.encode(source)),
    );

    expect(
      mail.body,
      contains('Field | Value\nAmount | ₹20.00\nCard | Visa\n | 1234'),
    );
    expect(mail.body, contains('2. First\n  • Nested\n\n3. Next'));
    expect(mail.body, isNot(contains('Ignore')));
    expect(mail.body, isNot(contains('Invisible')));
  });
}
