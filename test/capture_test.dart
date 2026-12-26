import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

const _account = MailboxAccount(
  id: 'capture-account',
  host: 'example.test',
  port: 993,
  username: 'me',
);
const _receiptHeaders =
    'From: bank@example.test\r\nSubject: Receipt\r\n'
    'Date: Thu, 31 Dec 2026 13:00:00 +0000\r\n\r\n';

String _receipt(String merchant, String amount) =>
    '${_receiptHeaders}Amount: $amount\r\n'
    'Merchant: $merchant\r\nDate of purchase: 29/11/2026\r\nReceipt ends.';

void main() {
  test('captures in-range UIDs in batches and retries a partial save', () async {
    final firstReceipt = _receipt('First shop', '1,280.15');
    final secondReceipt = _receipt('Second shop', '900.25');
    final sample = MailMessage.parse(
      2,
      Uint8List.fromList(utf8.encode(firstReceipt)),
    );
    TextMark select(String value, RuleField field) {
      final start = sample.body.indexOf(value);
      return TextMark(start, start + value.length, field);
    }

    final rule = MailRule.fromSample(
      name: 'Purchases',
      sample: sample,
      marks: [
        select('1,280.15', RuleField.amount),
        select('First shop', RuleField.merchant),
        select('29/11/2026', RuleField.transactionDate),
      ],
    );
    final store = _CaptureStore();
    final requests = <List<String>>[];
    var closes = 0;
    final workspace = MailWorkspace(
      store,
      openSession: (account, password, {onProgress}) {
        final commands = <String>[];
        requests.add(commands);
        return _openMailbox(
          commands,
          {2: firstReceipt, 22: secondReceipt},
          onProgress: onProgress,
          onClose: () => closes++,
        );
      },
    );

    final progress = <CaptureProgress>[];
    Future<void> capture() => workspace.captureAccount(
      _account,
      [rule],
      start: DateTime(2026, 12, 31),
      end: DateTime(2026, 12, 31),
      onProgress: progress.add,
    );

    await expectLater(capture(), throwsStateError);
    expect(closes, 1);
    expect(progress.last.total, 21);
    expect(progress.last.processed, 20);
    expect(progress.last.saved, 1);
    expect(progress.last.skipped, 19);
    final first = store.saved.values.single;
    expect(first.date, DateTime.utc(2026, 11, 29, 13));
    expect(first.values.amountMinor, 128015);
    expect(first.direction, TransactionDirection.debit);

    progress.clear();
    await capture();
    expect(closes, 2);
    expect(progress.first.total, isNull);
    expect(progress.last.processed, 21);
    expect(progress.last.saved, 1);
    expect(progress.last.duplicates, 1);
    expect(progress.last.skipped, 19);
    expect(store.saved, hasLength(2));
    expect(store.cursorAccesses, 0);

    final firstBatch = List.generate(20, (index) => index + 2).join(',');
    for (final commands in requests) {
      expect(
        commands[2],
        'UID SEARCH SENTSINCE 31-Dec-2026 SENTBEFORE 1-Jan-2027',
      );
      expect(commands.where((command) => command.contains('HEADER.FIELDS')), [
        'UID FETCH $firstBatch (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
        'UID FETCH 22 (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
      ]);
      expect(
        commands.where((command) => command.endsWith('(UID BODY.PEEK[])')),
        ['UID FETCH 2 (UID BODY.PEEK[])', 'UID FETCH 22 (UID BODY.PEEK[])'],
      );
    }
  });
}

Future<ImapSession> _openMailbox(
  List<String> commands,
  Map<int, String> receipts, {
  ImapProgress? onProgress,
  required void Function() onClose,
}) {
  final server = StreamController<Uint8List>();
  void reply(String line) => server.add(Uint8List.fromList(utf8.encode(line)));

  reply('* OK Test mailbox\r\n');
  return ImapSession.openTransport(
    server.stream,
    username: _account.username,
    password: 'test-password',
    onProgress: onProgress,
    disconnect: () {
      onClose();
      unawaited(server.close());
    },
    write: (bytes) {
      final wire = utf8.decode(bytes).trimRight();
      final boundary = wire.indexOf(' ');
      final tag = wire.substring(0, boundary);
      final command = wire.substring(boundary + 1);
      commands.add(command);
      if (command == 'EXAMINE INBOX') {
        reply('* OK [UIDVALIDITY 9] In test inbox\r\n');
      } else if (command.startsWith('UID SEARCH')) {
        reply('* ESEARCH (TAG "$tag") UID ALL 2:22\r\n');
      } else if (command.startsWith('UID FETCH')) {
        final uids = command.split(' ')[2].split(',').map(int.parse);
        for (final uid in uids) {
          if (command.contains('HEADER.FIELDS')) {
            final headers = receipts.containsKey(uid)
                ? _receiptHeaders
                : _receiptHeaders.replaceFirst('bank@', 'other@');
            reply(
              '* $uid FETCH (UID $uid BODY[HEADER.FIELDS (FROM SUBJECT DATE)] '
              '{${utf8.encode(headers).length}}\r\n$headers)\r\n',
            );
          } else if (command.contains('RFC822.SIZE')) {
            final size = utf8.encode(receipts[uid]!).length;
            reply('* $uid FETCH (UID $uid RFC822.SIZE $size)\r\n');
          } else if (command.endsWith('(UID BODY.PEEK[])')) {
            final body = receipts[uid]!;
            reply(
              '* $uid FETCH (UID $uid BODY[] {${utf8.encode(body).length}}\r\n'
              '$body)\r\n',
            );
          }
        }
      }
      reply('$tag OK done\r\n');
    },
  );
}

class _CaptureStore extends CointrailStore {
  final saved = <String, SavedTransaction>{};
  var cursorAccesses = 0;
  var _failSecondReceipt = true;

  @override
  Future<String?> password(String id) async => 'test-password';

  @override
  Future<InboxCursor?> cursor(String id) async {
    cursorAccesses++;
    return const InboxCursor(8, 30);
  }

  @override
  Future<void> saveCursor(String id, InboxCursor cursor) async {
    cursorAccesses++;
  }

  @override
  Future<bool> saveTransaction(SavedTransaction transaction) async {
    if (transaction.values.merchant == 'Second shop' && _failSecondReceipt) {
      _failSecondReceipt = false;
      throw StateError('Simulated insert failure');
    }
    if (saved.containsKey(transaction.hash)) return false;
    saved[transaction.hash] = transaction;
    return true;
  }
}
