import 'package:cointrail/app_log.dart';
import 'package:cointrail/mail_content.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('logs only aggregate counts for parsed messages', () {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);

    AppLog.mailParsed('gmail', const []);
    expect(logs, isEmpty);

    AppLog.mailParsed('gmail', [
      for (final body in ['Private one\n\n \nPrivate two', 'Private three', ''])
        MailMessage(
          header: const MailHeader(
            id: 'private-id',
            sender: 'private@example.test',
            subject: 'Private subject',
          ),
          body: body,
          hash: 'private-hash',
        ),
    ]);
    expect(logs, [
      'Cointrail DEBUG gmail.message_text_parsed '
          '{"messages":3,"lines":5,"blankLines":2}',
      'Cointrail INFO gmail.messages_parsed {"messages":3}',
    ]);
  });
}
