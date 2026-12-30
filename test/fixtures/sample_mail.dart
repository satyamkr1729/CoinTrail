import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/mail_content.dart';

const _bank = 'alerts@harborbank.example';

final demoMessages = <MailMessage>[
  _html(
    uid: 5,
    sender: _bank,
    subject: 'Card payment at Northstar Coffee',
    amount: 'INR 280.00',
    merchant: 'Northstar Coffee',
    instrument: '•• 4821',
    reference: 'HB-10494',
    day: 25,
  ),
  _html(
    uid: 4,
    sender: _bank,
    subject: 'Card payment at Metro Market',
    amount: 'INR 1,250.50',
    merchant: 'Metro Market',
    instrument: '•• 7384',
    reference: 'HB-10481',
    day: 24,
  ),
  _plain(
    uid: 3,
    sender: 'receipts@swiftwallet.example',
    subject: 'You received a payment from Priya Rao',
    body:
        'Wallet credit received\n\n'
        'Amount: INR 700.00\n'
        'From: Priya Rao\n'
        'Wallet: Personal\n\n'
        'Keep this email for your records.',
    day: 23,
  ),
  _plain(
    uid: 2,
    sender: _bank,
    subject: 'Your statement is ready',
    body: 'Your December statement is ready. Log in to view your balance.',
    day: 22,
  ),
  _html(
    uid: 1,
    sender: _bank,
    subject: 'Card payment at River Books',
    amount: 'INR 865.00',
    merchant: 'River Books',
    instrument: '•• 4821',
    reference: 'HB-10466',
    day: 21,
  ),
];

MailMessage _html({
  required int uid,
  required String sender,
  required String subject,
  required String amount,
  required String merchant,
  required String instrument,
  required String reference,
  required int day,
}) => _message(
  uid: uid,
  sender: sender,
  subject: subject,
  day: day,
  type: 'text/html',
  body:
      '''
<html><body>
<h2>Card purchase confirmed</h2>
<p>Your card was used for the following payment.</p>
<table>
  <tr><th>Amount</th><td>$amount</td></tr>
  <tr><th>Merchant</th><td>$merchant</td></tr>
  <tr><th>Card</th><td>$instrument</td></tr>
</table>
<p>Reference: $reference</p>
<ul><li>Keep this reference for your records.</li>
<li>Contact us if you don’t recognize this payment.</li></ul>
</body></html>
''',
);

MailMessage _plain({
  required int uid,
  required String sender,
  required String subject,
  required String body,
  required int day,
}) => _message(
  uid: uid,
  sender: sender,
  subject: subject,
  body: body,
  day: day,
  type: 'text/plain',
);

MailMessage _message({
  required int uid,
  required String sender,
  required String subject,
  required String body,
  required int day,
  required String type,
}) => MailMessage.parse(
  uid.toString(),
  Uint8List.fromList(
    utf8.encode(
      'From: <$sender>\r\n'
      'Subject: $subject\r\n'
      'Date: $day Dec 2026 10:30:00 +0530\r\n'
      'Content-Type: $type; charset=utf-8\r\n'
      '\r\n$body',
    ),
  ),
);
