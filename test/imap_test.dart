import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:cointrail/imap_mailbox.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mailbox.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

import 'sent_date.dart';

void main() {
  testWidgets('closes a stalled sign-in at the 25-second deadline', (
    tester,
  ) async {
    final server = StreamController<Uint8List>();
    final progress = <String>[];
    var disconnects = 0;
    final connection = ImapSession.openTransport(
      server.stream,
      username: 'private-user@example.test',
      password: 'private-app-password',
      disconnect: () {
        disconnects++;
        unawaited(server.close());
      },
      write: (_) {},
      onProgress: progress.add,
    );
    final failed = expectLater(
      connection,
      throwsA(
        isA<ImapException>().having(
          (error) => error.toString(),
          'message',
          'The IMAP server did not finish signing in and opening the inbox in time.',
        ),
      ),
    );
    server.add(Uint8List.fromList(ascii.encode('* OK Ready\r\n')));
    await tester.pump();
    expect(progress, ['Signing in…']);
    await tester.pump(const Duration(seconds: 24));
    expect(disconnects, 0);

    await tester.pump(const Duration(seconds: 1));
    expect(disconnects, 1);
    expect(progress, ['Signing in…']);
    await failed;
  });

  test('returns a safe sign-in error when diagnostics end in braces', () async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final server = StreamController<Uint8List>();
    void reply(String line) {
      server.add(Uint8List.fromList(ascii.encode(line)));
    }

    reply('* OK Ready\r\n');
    await expectLater(
      ImapSession.openTransport(
        server.stream,
        username: 'private-user@example.test',
        password: 'private-app-password',
        disconnect: () => unawaited(server.close()),
        write: (_) {
          reply('A1 NO [AUTHENTICATIONFAILED] private-app-password {12}\r\n');
        },
      ),
      throwsA(
        isA<ImapAuthenticationFailed>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('private-app-password')),
        ),
      ),
    );
    expect(logs.single, contains('Cointrail ERROR imap.command_failed'));
    expect(logs.single, contains('"operation":"LOGIN"'));
    expect(logs.single, contains('ImapAuthenticationFailed'));
    expect(logs.single, isNot(contains('private-app-password')));
    expect(logs.single, isNot(contains('private-user@example.test')));
  });

  test(
    'uses read-only inbox and parses UIDs and byte-split FETCH literals',
    () async {
      final server = StreamController<Uint8List>();
      final commands = <String>[];
      const headers = 'From: alerts@example.test\r\nSubject: Receipt\r\n\r\n';
      const body = '${headers}A receipt for ₹12.';
      final bodyBytes = utf8.encode(body);
      const headerSize = headers.length;

      void reply(String wire) {
        final bytes = Uint8List.fromList(utf8.encode(wire));
        for (var offset = 0; offset < bytes.length; offset += 3) {
          final end = offset + 3 < bytes.length ? offset + 3 : bytes.length;
          server.add(Uint8List.sublistView(bytes, offset, end));
        }
      }

      reply('* OK Test IMAP greeting\r\n');
      final session = await ImapSession.openTransport(
        server.stream,
        username: 'account@example.test',
        password: r'password\"',
        disconnect: () => unawaited(server.close()),
        write: (bytes) {
          final wire = utf8.decode(bytes).trimRight();
          commands.add(wire);
          final split = wire.indexOf(' ');
          final tag = wire.substring(0, split);
          final command = wire.substring(split + 1);
          if (command == 'EXAMINE INBOX') {
            reply('* OK Status hint [UIDNEXT 11]\r\n');
            reply('* OK [UIDVALIDITY 78] UIDs are valid\r\n');
            reply('* OK [UIDNEXT 13] Predicted next UID\r\n');
          } else if (command.startsWith('UID SEARCH')) {
            reply('* ESEARCH (TAG "$tag") UID ALL 4:6,12\r\n');
          } else if (command.contains('HEADER.FIELDS')) {
            reply(
              '* 1 FETCH (BODY[HEADER.FIELDS (FROM SUBJECT DATE)] '
              '{$headerSize}\r\n$headers UID 12)\r\n',
            );
          } else if (command.contains('RFC822.SIZE')) {
            reply('* 1 FETCH (UID 12 RFC822.SIZE ${bodyBytes.length})\r\n');
          } else if (command.contains('BODY.PEEK[]')) {
            reply(
              '* 1 FETCH (UID 12 BODY[] {${bodyBytes.length}}\r\n$body)\r\n',
            );
          }
          reply('$tag OK done\r\n');
        },
      );
      addTearDown(session.close);

      expect(session.uidValidity, 78);
      expect(session.uidNext, 13);
      expect(await session.search(afterUid: 4), [5, 6, 12]);
      expect((await session.headers([12])).single.subject, 'Receipt');
      expect((await session.message(12))?.body, 'A receipt for ₹12.');
      expect(commands[0], r'A1 LOGIN "account@example.test" "password\\\""');
      expect(commands[1], 'A2 EXAMINE INBOX');
      expect(commands[2], 'A3 UID SEARCH UID 5:4294967295');
      expect(commands.last, 'A6 UID FETCH 12 (UID BODY.PEEK[])');
    },
  );

  test('does not fetch an oversized body and can continue searching', () async {
    final server = StreamController<Uint8List>();
    final commands = <String>[];
    void reply(String text) =>
        server.add(Uint8List.fromList(ascii.encode(text)));

    reply('* OK Test IMAP greeting\r\n');
    final session = await ImapSession.openTransport(
      server.stream,
      username: 'me',
      password: 'secret',
      disconnect: () => unawaited(server.close()),
      write: (bytes) {
        final wire = ascii.decode(bytes).trimRight();
        commands.add(wire);
        final tag = wire.split(' ').first;
        if (wire.endsWith('EXAMINE INBOX')) {
          reply('* OK [UIDVALIDITY 78] UIDs are valid\r\n');
        } else if (wire.contains('RFC822.SIZE')) {
          reply('* 1 FETCH (UID 12 RFC822.SIZE 2147483647)\r\n');
        } else if (wire.contains('SEARCH')) {
          reply('* SEARCH 3 12\r\n');
        }
        reply('$tag OK done\r\n');
      },
    );
    addTearDown(session.close);

    await expectLater(session.message(12), throwsA(isA<ImapMessageTooLarge>()));
    expect(await session.search(), [3, 12]);
    expect(commands.any((command) => command.contains('BODY.PEEK')), isFalse);
  });

  test('combines sender, escaped subject, and widened sent dates', () async {
    final commands = <String>[];
    final session = await _searchSession((wire, reply) {
      commands.add(wire.trimRight());
      final tag = wire.split(' ').first;
      reply('* SEARCH 12 7 7\r\n$tag OK done\r\n');
    });

    expect(
      await session.searchInbox(
        sender: ' sender@example.test ',
        subject: r'"Receipt" \ order',
        start: DateTime(2025, 12, 30),
        end: DateTime(2025, 12, 31),
      ),
      [7, 12],
    );
    for (final (start, end) in [
      (DateTime(2026, 1, 1), DateTime(2026, 1, 1)),
      (DateTime(2026, 1, 1), null),
      (DateTime(1), DateTime(1)),
      (DateTime(9999, 12, 30), DateTime(9999, 12, 30)),
    ]) {
      expect(await session.searchInbox(start: start, end: end), [7, 12]);
    }
    await expectLater(
      session.searchInbox(subject: 'first\r\nsecond'),
      throwsFormatException,
    );
    await expectLater(
      session.searchInbox(
        start: DateTime(2026, 2, 1),
        end: DateTime(2026, 1, 1),
      ),
      throwsFormatException,
    );
    expect(commands, [
      'A2 UID SEARCH SENTSINCE 29-Dec-2025 SENTBEFORE 2-Jan-2026 '
          r'FROM "sender@example.test" SUBJECT "\"Receipt\" \\ order"',
      'A3 UID SEARCH SENTSINCE 31-Dec-2025 SENTBEFORE 3-Jan-2026',
      'A4 UID SEARCH SENTSINCE 31-Dec-2025',
      'A5 UID SEARCH SENTSINCE 1-Jan-0001 SENTBEFORE 3-Jan-0001',
      'A6 UID SEARCH SENTSINCE 29-Dec-9999 SENTBEFORE 31-Dec-9999',
    ]);
  });

  test('finds mail sent on local days whatever zone stamped it', () async {
    final day = DateTime(2026, 5, 1);
    final nextDay = DateTime(2026, 5, 2);
    const second = Duration(seconds: 1);
    final dates = {
      for (final (index, offset) in sentOffsets.indexed) ...{
        index * 4 + 1: sentDate(day.subtract(second), offset),
        index * 4 + 2: sentDate(day, offset),
        index * 4 + 3: sentDate(nextDay.subtract(second), offset),
        index * 4 + 4: sentDate(nextDay, offset),
      },
      13: 'not a date',
    };
    final commands = <String>[];
    final session = await _datedSession(commands, dates);
    final matches = ['11', '10', '7', '6', '3', '2'];
    final query = MailboxQuery(
      // The server's subject match stands even when the header text differs.
      subject: 'Matched by server',
      start: day,
      end: day,
    );

    expect(await session.search(query), matches);
    expect(commands, [
      startsWith('UID SEARCH SENTSINCE 30-Apr-2026 SENTBEFORE 3-May-2026 '),
      startsWith('UID FETCH ${dates.keys.join(',')} '),
    ]);

    commands.clear();
    final headers = await session.headers(matches);
    expect(headers.map((header) => header.id), matches);
    expect(commands, isEmpty);

    final requested = <List<String>>[];
    final cached = await _datedSession(commands, dates);
    expect(
      await cached.search(
        query,
        readHeaders: (ids) async {
          requested.add(ids);
          return headers;
        },
      ),
      matches.reversed,
    );
    expect(requested, [
      [for (final uid in dates.keys) '$uid'],
    ]);
    expect(commands, [startsWith('UID SEARCH')]);

    commands.clear();
    expect(
      await cached.search(const MailboxQuery(subject: 'Matched by server')),
      [for (final uid in dates.keys.toList().reversed) '$uid'],
    );
    expect(commands, ['UID SEARCH SUBJECT "Matched by server"']);
  });

  test('returns an empty list when a search matches nothing', () async {
    final commands = <String>[];
    final session = ImapMailboxSession(
      await _searchSession((wire, reply) {
        commands.add(wire);
        reply('* SEARCH\r\n${wire.split(' ').first} OK done\r\n');
      }),
    );
    final day = DateTime(2026, 5, 1);

    for (final query in [
      const MailboxQuery(),
      const MailboxQuery(subject: 'Receipt'),
      MailboxQuery(start: day, end: day, scan: true),
    ]) {
      expect(await session.search(query), isEmpty);
    }
    expect(commands, everyElement(contains('UID SEARCH')));
    expect(commands, hasLength(3));
  });

  test('checks sent dates in batches until the search is replaced', () async {
    final day = DateTime(2026, 5, 1);
    final commands = <String>[];
    final session = await _datedSession(commands, {
      for (var uid = 1; uid <= 101; uid++) uid: sentDate(day, 0),
    });
    final query = MailboxQuery(start: day, end: day);
    final first = List.generate(100, (index) => index + 1).join(',');

    expect(
      await session.search(query, isCurrent: () => commands.length < 2),
      isEmpty,
    );
    expect(commands, [
      startsWith('UID SEARCH'),
      startsWith('UID FETCH $first '),
    ]);

    commands.clear();
    expect(await session.search(query), hasLength(101));
    expect(commands, [startsWith('UID SEARCH'), startsWith('UID FETCH 101 ')]);
  });

  test(
    'waits for each UTF-8 literal continuation and uses byte lengths',
    () async {
      final chunks = <String>[];
      final session = await _searchSession((wire, reply) {
        chunks.add(wire);
        if (chunks.length == 1) {
          reply('* 6 EXISTS\r\n+ Ready {17}\r\n');
        } else if (chunks.length == 2) {
          reply('+\r\n');
        } else {
          reply('* SEARCH 9\r\nA2 OK done\r\n');
        }
      });

      expect(
        await session.searchInbox(sender: 'é@example.test', subject: '₹42'),
        [9],
      );
      expect(chunks, [
        'A2 UID SEARCH CHARSET UTF-8 FROM {15}\r\n',
        'é@example.test SUBJECT {5}\r\n',
        '₹42\r\n',
      ]);
    },
  );

  test('can retry without UTF-8 when the server rejects the charset', () async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final commands = <String>[];
    final session = await _searchSession((wire, reply) {
      commands.add(wire);
      if (commands.length == 1) {
        reply('A2 NO [BADCHARSET (US-ASCII)] Private search diagnostic\r\n');
      } else {
        reply('* SEARCH 7\r\nA3 OK done\r\n');
      }
    });

    await expectLater(
      session.searchInbox(subject: 'Private search café'),
      throwsA(isA<ImapSearchCharsetUnsupported>()),
    );
    expect(await session.searchInbox(sender: 'sender@example.test'), [7]);
    expect(commands, [
      'A2 UID SEARCH CHARSET UTF-8 SUBJECT {20}\r\n',
      'A3 UID SEARCH FROM "sender@example.test"\r\n',
    ]);
    expect(logs.join('\n'), contains('"operation":"UID SEARCH"'));
    expect(logs.join('\n'), isNot(contains('Private search')));
  });

  test('downloads several messages at once in the requested order', () async {
    final commands = <String>[];
    final session = await _searchSession((wire, reply) {
      commands.add(wire.trimRight());
      final tag = wire.split(' ').first;
      if (wire.contains('RFC822.SIZE')) {
        reply([7, 3, 5].map((uid) => _sizeReply(uid, 100)).join());
      } else {
        reply(_bodyReply(5, 'Five'));
        reply('* 9 FETCH (FLAGS (\\Seen))\r\n');
        reply(_bodyReply(99, 'Not requested'));
        reply(_bodyReply(7, 'Seven ₹'));
      }
      reply('$tag OK done\r\n');
    });

    final downloads = await session.messages([7, 3, 5]).toList();
    expect(_results(downloads), [
      (7, 'Seven ₹', false),
      (3, null, false),
      (5, 'Five', false),
    ]);
    expect(downloads.first.message?.header.id, '7');
    expect(session.downloadedMessages, 2);
    expect(commands, [
      'A2 UID FETCH 7,3,5 (UID RFC822.SIZE)',
      'A3 UID FETCH 7,3,5 (UID BODY.PEEK[])',
    ]);
  });

  test('splits downloads by size and skips oversized messages', () async {
    final commands = <String>[];
    final session = await _downloadSession(commands, {
      1: 3 * _megabyte,
      2: 3 * _megabyte,
      3: 10 * _megabyte + 1,
      4: _megabyte,
      5: null,
      6: 100,
    });

    expect(_results(await session.messages([1, 2, 3, 4, 5, 6]).toList()), [
      (1, 'Body 1', false),
      (2, 'Body 2', false),
      (3, null, true),
      (4, 'Body 4', false),
      (5, 'Body 5', false),
      (6, 'Body 6', false),
    ]);
    expect(session.downloadedMessages, 5);
    expect(commands, [
      'A2 UID FETCH 1,2,3,4,5,6 (UID RFC822.SIZE)',
      'A3 UID FETCH 1 (UID BODY.PEEK[])',
      'A4 UID FETCH 2,4 (UID BODY.PEEK[])',
      'A5 UID FETCH 5 (UID BODY.PEEK[])',
      'A6 UID FETCH 6 (UID BODY.PEEK[])',
    ]);
  });

  test('downloads the next group only when the listener reaches it', () async {
    final commands = <String>[];
    final session = await _downloadSession(commands, {
      1: 2 * _megabyte,
      2: 2 * _megabyte,
      3: 2 * _megabyte,
    });
    final downloads = StreamIterator(session.messages([1, 2, 3]));
    addTearDown(downloads.cancel);

    for (final uid in [1, 2]) {
      expect(await downloads.moveNext(), isTrue);
      expect(downloads.current.uid, uid);
      await pumpEventQueue();
      expect(commands, [
        'A2 UID FETCH 1,2,3 (UID RFC822.SIZE)',
        'A3 UID FETCH 1,2 (UID BODY.PEEK[])',
      ]);
    }
    expect(await downloads.moveNext(), isTrue);
    expect(downloads.current.uid, 3);
    expect(commands.last, 'A4 UID FETCH 3 (UID BODY.PEEK[])');
    expect(await downloads.moveNext(), isFalse);
  });

  test('a malformed message does not affect the rest of its group', () async {
    final session = await _searchSession((wire, reply) {
      final tag = wire.split(' ').first;
      if (wire.contains('RFC822.SIZE')) {
        reply([1, 2, 3].map((uid) => _sizeReply(uid, 100)).join());
      } else {
        reply(_bodyReply(1, 'One'));
        reply(_literalReply(2, '\x00\x01\x7Fÿþ) no headers {5}\r\nA3 NO\r\n'));
        reply(_bodyReply(3, 'Three'));
      }
      reply('$tag OK done\r\n');
    });

    final downloads = await session.messages([1, 2, 3]).toList();
    expect(_results(downloads), [
      (1, 'One', false),
      (2, '', false),
      (3, 'Three', false),
    ]);
    expect(downloads[1].message?.header.sender, '');
  });

  test('reports a rejected download without logging email content', () async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final session = await _searchSession((wire, reply) {
      if (wire.contains('RFC822.SIZE')) {
        reply('${_sizeReply(1, 100)}A2 OK done\r\n');
      } else {
        reply(_bodyReply(1, 'Private receipt'));
        reply('A3 NO Private diagnostic\r\n');
      }
    });

    await expectLater(
      session.messages([1]).toList(),
      throwsA(isA<ImapException>()),
    );
    expect(logs.join('\n'), contains('imap.messages_download_failed'));
    expect(logs.join('\n'), isNot(contains('Private')));
    expect(logs.join('\n'), isNot(contains('sender@example.test')));
    expect(session.downloadedMessages, 0);
  });

  test('fails when the connection closes inside a message', () async {
    final server = StreamController<Uint8List>();
    final session = await _searchSession(server: server, (wire, reply) {
      if (wire.contains('RFC822.SIZE')) {
        reply('${_sizeReply(1, 100)}A2 OK done\r\n');
      } else {
        reply('* 1 FETCH (UID 1 BODY[] {100}\r\nFrom: sender@');
        unawaited(server.close());
      }
    });

    await expectLater(
      session.messages([1]).toList(),
      throwsA(isA<ImapException>()),
    );
  });

  test('limits a sent date search to ASCII senders in batches', () async {
    const range = 'UID SEARCH SENTSINCE 30-Dec-2026 SENTBEFORE 2-Jan-2027';
    final commands = <String>[];
    final session = await _searchSession((wire, reply) {
      commands.add(wire.trimRight());
      final tag = wire.split(' ').first;
      final found = wire.contains('"s20@example.test"') ? '4 2' : '9 4';
      reply('* SEARCH $found\r\n$tag OK done\r\n');
    });
    final day = DateTime(2026, 12, 31);
    Future<List<int>> search(List<String> senders) =>
        session.searchSentDateRange(day, day, senders: senders);

    expect(await search(['a@example.test']), [4, 9]);
    expect(await search(['a', 'b', 'c']), [4, 9]);
    expect(await search(['a@example.test', 'é@example.test']), [4, 9]);
    expect(commands, [
      'A2 $range FROM "a@example.test"',
      'A3 $range OR OR FROM "a" FROM "b" FROM "c"',
      'A4 $range',
    ]);

    commands.clear();
    final senders = [for (var i = 0; i < 21; i++) 's$i@example.test'];
    expect(await search(senders), [2, 4, 9]);
    final firstBatch = senders.take(20).map((sender) => 'FROM "$sender"');
    expect(commands, [
      'A5 $range ${'OR ' * 19}${firstBatch.join(' ')}',
      'A6 $range FROM "s20@example.test"',
    ]);
  });

  group('a dropped connection', () {
    const ids = ['1', '2', '3', '4'];

    test('resumes downloads without repeating or skipping any', () async {
      final logs = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = previousDebugPrint);
      final server = _DroppingServer();
      final session = await server.open();

      final downloads = await session.messages(ids).toList();
      expect(
        [for (final item in downloads) (item.id, item.message?.body)],
        [for (final id in ids) (id, 'Body $id')],
      );
      expect(server.commands, [
        [
          'A2 UID FETCH 1,2,3,4 (UID RFC822.SIZE)',
          'A3 UID FETCH 1,2 (UID BODY.PEEK[])',
          'A4 UID FETCH 3,4 (UID BODY.PEEK[])',
        ],
        [
          'A2 UID FETCH 3,4 (UID RFC822.SIZE)',
          'A3 UID FETCH 3,4 (UID BODY.PEEK[])',
        ],
      ]);

      session.close();
      final output = logs.join('\n');
      expect(output, contains('Cointrail DEBUG imap.reconnecting'));
      expect(output, contains('Cointrail INFO imap.reconnected'));
      expect(output, contains('mailbox.messages_downloaded {"messages":4,'));
      expect(output, isNot(contains('Body ')));
      expect(output, isNot(contains('sender@example.test')));
    });

    test('fails when the new connection also drops', () async {
      final server = _DroppingServer(drops: 2);
      final session = await server.open();
      final delivered = <String>[];

      await expectLater(
        session.messages(ids).forEach((item) => delivered.add(item.id)),
        throwsA(isA<ImapConnectionLost>()),
      );
      expect(delivered, ['1', '2']);
      expect(server.commands, hasLength(2));
    });

    test('fails when UIDVALIDITY changed', () async {
      final server = _DroppingServer(newValidity: 79);
      final session = await server.open();

      await expectLater(
        session.messages(ids).toList(),
        throwsA(
          isA<ImapException>().having(
            (error) => error.message,
            'message',
            'The mailbox changed while reconnecting. Try again.',
          ),
        ),
      );
      expect(server.commands, hasLength(2));
      expect(server.commands.last, isEmpty);
    });

    test('does not reconnect after the session is closed', () async {
      final session = ImapMailboxSession(
        await _searchSession((_, _) {}),
        reconnect: () => fail('The session is closed.'),
      );

      final failed = expectLater(
        session.messages(ids).toList(),
        throwsA(isA<ImapConnectionLost>()),
      );
      await pumpEventQueue();
      session.close();
      await failed;
    });

    test('closing the session stops a reconnect in progress', () async {
      final server = StreamController<Uint8List>();
      final replacement = Completer<ImapSession>();
      final session = ImapMailboxSession(
        await _searchSession(
          server: server,
          (_, _) => unawaited(server.close()),
        ),
        reconnect: () => replacement.future,
      );

      final failed = expectLater(
        session.headers(ids),
        throwsA(isA<ImapConnectionLost>()),
      );
      await pumpEventQueue();
      session.close();
      await failed;

      final unused = await _searchSession(
        (_, _) => fail('The connection must be closed.'),
      );
      replacement.complete(unused);
      await pumpEventQueue();
      await expectLater(unused.search(), throwsA(isA<ImapException>()));
    });

    testWidgets('reconnects after a search times out', (tester) async {
      var reconnects = 0;
      final session = ImapMailboxSession(
        await _searchSession((_, _) {}),
        reconnect: () {
          reconnects++;
          return _searchSession((wire, reply) {
            reply('* SEARCH 7 9\r\n${wire.split(' ').first} OK done\r\n');
          });
        },
      );

      final found = session.list();
      await tester.pump(const Duration(seconds: 29));
      expect(reconnects, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(await found, ['9', '7']);
      expect(reconnects, 1);
    });

    test('does not reconnect when the server rejects a request', () async {
      final session = ImapMailboxSession(
        await _searchSession((wire, reply) {
          reply('${wire.split(' ').first} NO Rejected\r\n');
        }),
        reconnect: () => fail('The connection is still open.'),
      );

      await expectLater(session.list(), throwsA(isA<ImapException>()));
    });
  });
}

const _megabyte = 1024 * 1024;

String _sizeReply(int uid, int size) =>
    '* 1 FETCH (UID $uid RFC822.SIZE $size)\r\n';

String _bodyReply(int uid, String body) =>
    _literalReply(uid, 'From: sender@example.test\r\n\r\n$body');

String _literalReply(int uid, String content) =>
    '* 1 FETCH (UID $uid BODY[] {${utf8.encode(content).length}}\r\n'
    '$content)\r\n';

List<(int, String?, bool)> _results(List<MailDownload> downloads) => [
  for (final download in downloads)
    (download.uid, download.message?.body, download.tooLarge),
];

/// Reports [sizes], omitting null ones, and sends a short body for each UID
/// requested.
Future<ImapSession> _downloadSession(
  List<String> commands,
  Map<int, int?> sizes,
) => _searchSession((wire, reply) {
  commands.add(wire.trimRight());
  final [tag, _, _, uids, ...] = wire.split(' ');
  for (final uid in uids.split(',').map(int.parse)) {
    if (wire.contains('BODY.PEEK[]')) {
      reply(_bodyReply(uid, 'Body $uid'));
    } else if (sizes[uid] case final size?) {
      reply(_sizeReply(uid, size));
    }
  }
  reply('$tag OK done\r\n');
});

/// Serves four messages in two downloads. The first [drops] connections close
/// partway through the second one.
class _DroppingServer {
  _DroppingServer({this.drops = 1, this.newValidity = 78});

  final int drops;
  final int newValidity;
  final commands = <List<String>>[];

  Future<ImapMailboxSession> open() async =>
      ImapMailboxSession(await _connect(), reconnect: _connect);

  Future<ImapSession> _connect() {
    final received = <String>[];
    commands.add(received);
    final drop = commands.length <= drops;
    final server = StreamController<Uint8List>();
    return _searchSession(
      server: server,
      validity: commands.length == 1 ? 78 : newValidity,
      (wire, reply) {
        received.add(wire.trimRight());
        final [tag, _, _, uids, ...] = wire.split(' ');
        for (final uid in uids.split(',').map(int.parse)) {
          if (wire.contains('RFC822.SIZE')) {
            reply(_sizeReply(uid, 2 * _megabyte));
            continue;
          }
          reply(_bodyReply(uid, 'Body $uid'));
          if (drop && uid == 3) {
            unawaited(server.close());
            return;
          }
        }
        reply('$tag OK done\r\n');
      },
    );
  }
}

/// Serves headers with the given Date values. Like a real server, it compares
/// sent dates as written, without converting their time zones.
Future<ImapMailboxSession> _datedSession(
  List<String> commands,
  Map<int, String> dates,
) async {
  MailHeader parse(String date) =>
      MailHeader.parse(null, ascii.encode('Date: $date\r\n\r\n'));
  bool found(String wire, String date) {
    final header = parse(date);
    final written = header.date?.add(
      Duration(minutes: header.sentOffsetMinutes ?? 0),
    );
    DateTime? limit(String key) {
      final value = RegExp('$key (\\S+)').firstMatch(wire)?[1];
      return value == null
          ? null
          : parse('${value.replaceAll('-', ' ')} 00:00 +0000').date;
    }

    final since = limit('SENTSINCE');
    final before = limit('SENTBEFORE');
    return written == null ||
        (since == null || !written.isBefore(since)) &&
            (before == null || written.isBefore(before));
  }

  return ImapMailboxSession(
    await _searchSession((wire, reply) {
      final [tag, ...rest] = wire.trimRight().split(' ');
      commands.add(rest.join(' '));
      if (rest[1] == 'SEARCH') {
        final uids = dates.keys.where((uid) => found(wire, dates[uid]!));
        reply('* SEARCH ${uids.join(' ')}\r\n');
      } else {
        for (final uid in rest[2].split(',').map(int.parse)) {
          reply(_literalReply(uid, 'Date: ${dates[uid]}\r\n\r\n'));
        }
      }
      reply('$tag OK done\r\n');
    }),
  );
}

Future<ImapSession> _searchSession(
  void Function(String wire, void Function(String reply) respond) write, {
  StreamController<Uint8List>? server,
  int validity = 78,
}) async {
  final input = server ?? StreamController<Uint8List>();
  void reply(String wire) => input.add(Uint8List.fromList(utf8.encode(wire)));

  reply('* PREAUTH Test server\r\n');
  final session = await ImapSession.openTransport(
    input.stream,
    username: 'me',
    password: 'secret',
    disconnect: () => unawaited(input.close()),
    write: (bytes) {
      final wire = utf8.decode(bytes);
      if (wire == 'A1 EXAMINE INBOX\r\n') {
        reply('* OK [UIDVALIDITY $validity] UIDs are valid\r\nA1 OK done\r\n');
      } else {
        write(wire, reply);
      }
    },
  );
  addTearDown(session.close);
  return session;
}
