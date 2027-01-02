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

  test('removes space-only lines from quoted-printable text', () {
    const padding =
        '=20\r\n =20\r\n  =20\r\n=C2=A0=20\r\n=E2=80=8C=20\r\n    =20\r\n';
    const source =
        'From: alerts@example.test\r\n'
        'Content-Type: text/plain; charset=utf-8\r\n'
        'Content-Transfer-Encoding: quoted-printable\r\n'
        '\r\n'
        '${padding}Dear Customer,=20\r\n'
        '$padding  Amount: 500=20\r\n'
        'Card: 1234\r\n'
        '${padding}Thanks\r\n$padding';
    final mail = MailMessage.parse(
      '12',
      Uint8List.fromList(ascii.encode(source)),
    );

    expect(mail.body, 'Dear Customer,\n\n Amount: 500\nCard: 1234\n\nThanks');
  });

  test('collapses indentation in plain text generated from HTML', () {
    String padding(int from, int to) => [
      for (var indent = from; indent <= to; indent++) '${' ' * indent}=20\r\n',
    ].join();
    final wide = ' ' * 29;
    final wider = ' ' * 36;
    final source =
        'Content-Type: text/plain; charset=iso-8859-1\r\n'
        'Content-Transfer-Encoding: quoted-printable\r\n'
        '\r\n'
        '${padding(0, 30)}'
        '${wide}01-01-2027 Dear Customer, =20\r\n${padding(27, 29)}'
        "${wide}Here's the summary of your Example Bank Credit Ca=\r\n"
        'rd Transaction: =20\r\n${padding(12, 34)}'
        '${wider}Transaction Amount:=20\r\n${padding(34, 36)}'
        '${wider}INR=A050\r\n${padding(29, 35)}'
        '\t=A0 Merchant Name:=20\r\n'
        '${wider}Example  Shop=20\r\n${padding(29, 35)}';
    final mail = MailMessage.parse(
      '12',
      Uint8List.fromList(ascii.encode(source)),
    );

    expect(
      mail.body,
      '01-01-2027 Dear Customer,\n\n'
      " Here's the summary of your Example Bank Credit Card Transaction:\n\n"
      ' Transaction Amount:\n\n'
      ' INR\u00a050\n\n'
      ' Merchant Name:\n'
      ' Example  Shop',
    );
  });

  test('removes lines of special spaces and blank symbols', () {
    for (final blank in [
      '\u2002',
      '\u2003',
      '\u2007',
      '\u2009',
      '\u202f',
      '\u3000',
      '\u2028',
      '\u2029',
      '\v',
      '\f',
      '\u2800',
      '\u3164',
    ]) {
      final reason = 'U+${blank.codeUnitAt(0).toRadixString(16)}';
      for (final (type, source) in [
        ('plain', 'A\n\n$blank\n $blank$blank \n$blank\nB$blank!\n$blank'),
        (
          'html',
          '<p>A</p><div>$blank</div><div>$blank $blank</div><p>B$blank!</p>',
        ),
      ]) {
        final mail = MailMessage.parse(
          '12',
          Uint8List.fromList(
            utf8.encode('Content-Type: text/$type; charset=utf-8\n\n$source'),
          ),
        );
        expect(
          mail.body,
          matches(RegExp('^A\n\nB[ $blank]!\$')),
          reason: '$type $reason',
        );
      }
    }
  });

  test('joins quoted-printable lines with spaces after the line break', () {
    final mail = MailMessage.parse(
      '12',
      ascii.encode(
        'Content-Type: text/plain\r\n'
        'Content-Transfer-Encoding: quoted-printable\r\n'
        '\r\n'
        'Amount: 5= \r\n00.=\t \r\n50=\r\n INR\r\n'
        'Code=3D \r\nEnd',
      ),
    );

    expect(mail.body, 'Amount: 500.50 INR\nCode=\nEnd');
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
    expect(mail.body, contains('2. First\n  • Nested\n3. Next'));
    expect(mail.body, isNot(contains('Ignore')));
    expect(mail.body, isNot(contains('Invisible')));
  });

  group('HTML spacing', () {
    final cases = {
      'puts adjacent blocks on consecutive lines': (
        '<div>A</div><div>B</div><div><div>C</div></div>',
        'A\nB\nC',
      ),
      'keeps blank lines around paragraphs and headings': (
        '<h1>Title</h1><p>One</p><p>Two</p><div>Three</div>',
        'Title\n\nOne\n\nTwo\n\nThree',
      ),
      'keeps explicit blank lines': (
        '<div>A</div><div><br></div><div>B<br><br>C</div>',
        'A\n\nB\n\nC',
      ),
      'does not repeat a line break that ends a block': (
        '<div>A<br></div><div>B</div>',
        'A\nB',
      ),
      'drops source indentation': (
        '<div>\n  <div>\n    Hello\n  </div>\n</div>\n<p>\n  World\n</p>'
            'A<br>\n  B',
        'Hello\n\nWorld\n\nA\nB',
      ),
      'collapses spaces across inline elements': (
        '<p>\n <span> <a> Link </a> </span> <b> text</b></p>',
        'Link text',
      ),
      'keeps single-cell rows together': (
        '<table><tr><td><div>A</div></td></tr>'
            '<tr><td>&nbsp;</td></tr>'
            '<tr><td><div>B</div></td></tr></table>',
        'A\nB',
      ),
      'keeps columns in nested tables': (
        '<table>\n <tr>\n  <td>\n   <table>\n    <tr>\n     <td> Amount </td>'
            '\n     <td> INR 20 </td>\n    </tr>\n   </table>\n  </td>\n </tr>'
            '\n</table>',
        'Amount | INR 20',
      ),
      'keeps separators for empty cells': (
        '<table><tr><td></td><td>Title</td></tr>'
            '<tr><td>A</td><td>B</td></tr></table>',
        '| Title\nA | B',
      ),
      'keeps list items together and nested items indented': (
        '<ul>\n<li> One\n <ul>\n <li> Nested </li>\n </ul>\n</li>\n'
            '<li><p>Two</p></li>\n<li>Three</li>\n</ul>',
        '• One\n  • Nested\n•\nTwo\n• Three',
      ),
      'keeps preformatted indentation': (
        '<div>A</div><pre>  one\n    two</pre><div>B</div>',
        'A\n  one\n    two\nB',
      ),
      'drops lines of invisible padding': (
        '<div>&#8203;&nbsp;&zwnj;</div><p>A</p>'
            '<div>&zwnj;&nbsp;&#8203;&nbsp;&#847;</div><div>&#8203;</div>'
            '<p>B</p><div>&shy;</div>',
        'A\n\nB',
      ),
      'keeps invisible characters within visible text': (
        '<p>👨\u200d👩\u200d👧 क्\u200dष</p>',
        '👨\u200d👩\u200d👧 क्\u200dष',
      ),
      'returns no text for padding alone': ('<div>&#8203;</div>', ''),
    };
    for (final MapEntry(key: name, value: (source, expected))
        in cases.entries) {
      test(name, () => expect(htmlToPlainText(source), expected));
    }
  });
}
