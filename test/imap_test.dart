import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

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
}
