import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/demo_mail.dart';
import 'package:cointrail/imap.dart';
import 'package:cointrail/main.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Shows Gmail sign-in progress, errors, and the connected inbox', (
    tester,
  ) async {
    final rows = <String, String>{};
    final secrets = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'listValues':
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(args['prefix'] as String)) row.value,
          ];
        case 'listTransactions':
          return <String>[];
        case 'writeValue':
          rows[args['key'] as String] = args['value'] as String;
          return null;
        case 'writeSecret':
          secrets[args['id'] as String] = args['password'] as String;
          return null;
        case 'readSecret':
          return secrets[args['id'] as String];
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    final rejectFirstLogin = Completer<void>();
    final commands = <List<String>>[];
    await tester.pumpWidget(
      MyApp(
        openImapSession: (account, password, {onProgress}) {
          expect(account.host, 'imap.gmail.com');
          expect(account.port, 993);
          expect(password, 'abcdefghijklmnop');
          final firstAttempt = commands.isEmpty;
          final currentCommands = <String>[];
          commands.add(currentCommands);
          return _gmailSession(
            account,
            password,
            currentCommands,
            onProgress: onProgress,
            rejectLogin: firstAttempt ? rejectFirstLogin.future : null,
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add mailbox'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Connect'));
    await tester.pump();
    expect(
      find.text('Check the highlighted fields and try again.'),
      findsOneWidget,
    );
    expect(commands, isEmpty);

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'imap.gmail.com');
    await tester.enterText(fields.at(2), 'me@gmail.com');
    await tester.enterText(fields.at(3), 'abcd efgh ijkl mnop');
    await tester.tap(find.text('Connect'));
    await tester.pump();
    expect(find.text('Signing in…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Connecting…'), findsOneWidget);

    rejectFirstLogin.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('Gmail rejected sign-in.'), findsOneWidget);
    expect(secrets, isEmpty);
    await tester.enterText(fields.at(3), 'abcdefghijklmnop');
    await tester.pumpAndSettle();
    expect(find.textContaining('Gmail rejected sign-in.'), findsNothing);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Add IMAP mailbox'), findsNothing);
    expect(find.text('me@gmail.com · imap.gmail.com'), findsOneWidget);
    expect(find.text('A Gmail receipt'), findsOneWidget);
    expect(secrets.values, ['abcdefghijklmnop']);
    expect(commands[1], ['LOGIN', 'EXAMINE INBOX']);
    expect(commands[2], contains('UID SEARCH ALL'));
    final cursor = jsonDecode(rows['cursor/${secrets.keys.single}']!) as Map;
    expect(cursor['uid'], 18);
  });

  testWidgets('Follows the system by default and remembers theme overrides', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);

    final rows = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      switch (call.method) {
        case 'listValues':
          final prefix = call.arguments['prefix'] as String;
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(prefix)) row.value,
          ];
        case 'listTransactions':
          return <String>[];
        case 'writeValue':
          rows[call.arguments['key'] as String] =
              call.arguments['value'] as String;
          return null;
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    Brightness appearance() =>
        Theme.of(tester.element(find.text('Cointrail'))).brightness;

    Future<void> choose(String option) async {
      await tester.tap(find.byTooltip('Appearance'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<ThemeMode>, option),
      );
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.dark);
    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.light);

    await choose('Dark');
    expect(appearance(), Brightness.dark);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.dark);

    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();
    await choose('Light');
    expect(appearance(), Brightness.light);
    await choose('System default');
    expect(appearance(), Brightness.dark);
    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(appearance(), Brightness.light);
  });

  testWidgets('Pages through the demo inbox and opens a sample', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' || 'listTransactions' => <String>[],
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('Card payment at Northstar Coffee'), findsOneWidget);

    final next = find.byTooltip('Next page');
    await tester.scrollUntilVisible(
      next,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Page 1 of 2'), findsOneWidget);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 2'), findsOneWidget);
    expect(find.text('Card payment at Northstar Coffee'), findsNothing);

    await tester.tap(find.text('Card payment at River Books'));
    await tester.pumpAndSettle();
    expect(find.text('Create rule'), findsOneWidget);
    expect(find.text('Test rules'), findsOneWidget);
  });

  for (final legacy in [false, true]) {
    testWidgets(
      legacy
          ? 'Attaches the original email to an older rule'
          : 'Edits a saved rule in place using its original email',
      (tester) async {
        final sample = demoMessages.first;
        TextMark select(String text, RuleField field) {
          final start = sample.body.indexOf(text);
          return TextMark(start, start + text.length, field);
        }

        final rule = MailRule.fromSample(
          name: 'Card payments',
          sample: sample,
          marks: [
            select('INR 280.00', RuleField.amount),
            select('Northstar Coffee', RuleField.merchant),
            select('•• 4821', RuleField.instrument),
            select('HB-10494', RuleField.ignore),
          ],
        );
        final stored = rule.toJson();
        if (legacy) stored.remove('sample');
        final rows = {'rule/${rule.id}': jsonEncode(stored)};
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(CointrailStore.channel, (
          call,
        ) async {
          switch (call.method) {
            case 'listValues':
              final prefix = call.arguments['prefix'] as String;
              return [
                for (final row in rows.entries)
                  if (row.key.startsWith(prefix)) row.value,
              ];
            case 'listTransactions':
              return <String>[];
            case 'writeValue':
              rows[call.arguments['key'] as String] =
                  call.arguments['value'] as String;
              return null;
            default:
              throw StateError('Unexpected storage request: ${call.method}');
          }
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(CointrailStore.channel, null),
        );

        await tester.pumpWidget(const MyApp());
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rules'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Edit Card payments'));
        await tester.pumpAndSettle();
        if (legacy) {
          final original = find.text(sample.header.subject);
          await tester.scrollUntilVisible(
            original,
            120,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(original);
          await tester.pumpAndSettle();
        }
        expect(find.text('Edit rule'), findsOneWidget);
        expect(find.text(sample.header.subject), findsOneWidget);
        expect(find.byTooltip('Remove Amount label'), findsOneWidget);
        expect(find.byTooltip('Remove Ignore text label'), findsOneWidget);
        final highlights = tester
            .widget<SelectableText>(find.byType(SelectableText))
            .textSpan!
            .children!
            .whereType<TextSpan>();
        for (final (field, value) in [
          (RuleField.amount, 'INR 280.00'),
          (RuleField.merchant, 'Northstar Coffee'),
          (RuleField.instrument, '•• 4821'),
        ]) {
          final chip = tester.widget<InputChip>(
            find.widgetWithText(InputChip, field.label),
          );
          final highlight = highlights.singleWhere(
            (span) => span.text == value,
          );
          expect(chip.backgroundColor, isNotNull);
          expect(chip.backgroundColor, highlight.style!.backgroundColor);
          expect(chip.labelStyle!.color, highlight.style!.color);
        }
        await tester.enterText(
          find.byType(TextFormField),
          'Updated card payments',
        );
        await tester.tap(find.text('Save changes'));
        await tester.pumpAndSettle();

        expect(find.text('Updated card payments'), findsOneWidget);
        expect(rows.keys, ['rule/${rule.id}']);
        final edited = MailRule.fromJson(
          jsonDecode(rows.values.single) as Map<String, dynamic>,
        );
        expect(edited.sample?.message.hash, sample.hash);
        expect(
          edited.sample?.marks.any((mark) => mark.field == RuleField.ignore),
          isTrue,
        );
      },
    );
  }
}

Future<ImapSession> _gmailSession(
  MailboxAccount account,
  String password,
  List<String> commands, {
  ImapProgress? onProgress,
  Future<void>? rejectLogin,
}) {
  final server = StreamController<Uint8List>();
  void reply(String text) => server.add(Uint8List.fromList(utf8.encode(text)));
  reply('* OK Gmail test server\r\n');
  return ImapSession.openTransport(
    server.stream,
    username: account.username,
    password: password,
    onProgress: onProgress,
    disconnect: () => unawaited(server.close()),
    write: (bytes) {
      final wire = utf8.decode(bytes).trimRight();
      final split = wire.indexOf(' ');
      final tag = wire.substring(0, split);
      final command = wire.substring(split + 1);
      final login = command.startsWith('LOGIN ');
      commands.add(login ? 'LOGIN' : command);
      if (login && rejectLogin != null) {
        unawaited(
          rejectLogin.then(
            (_) => reply('$tag NO [AUTHENTICATIONFAILED] Login rejected\r\n'),
          ),
        );
        return;
      }
      if (command == 'EXAMINE INBOX') {
        reply('* OK [UIDVALIDITY 2] UIDs are valid\r\n');
        reply('* OK [UIDNEXT 19] Predicted next UID\r\n');
      } else if (command == 'UID SEARCH ALL') {
        reply('* SEARCH 18\r\n');
      } else if (command.contains('HEADER.FIELDS')) {
        const header =
            'From: bank@example.test\r\nSubject: A Gmail receipt\r\n\r\n';
        reply(
          '* 1 FETCH (UID 18 BODY[HEADER.FIELDS (FROM SUBJECT DATE)] {${header.length}}\r\n$header)\r\n',
        );
      }
      reply('$tag OK done\r\n');
    },
  );
}
