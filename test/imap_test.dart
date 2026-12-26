import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
            reply('* OK [UIDVALIDITY 78] UIDs are valid\r\n');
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
}
