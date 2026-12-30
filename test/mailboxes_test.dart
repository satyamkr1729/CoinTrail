import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mail_sync.dart';
import 'package:cointrail/main.dart' show MyApp;
import 'package:cointrail/rules.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures/sample_mail.dart';

const _primary = MailboxAccount.imap(
  id: 'primary',
  host: 'imap.example.test',
  port: 993,
  username: 'primary@example.test',
);
const _secondary = MailboxAccount.imap(
  id: 'secondary',
  host: 'imap.example.test',
  port: 993,
  username: 'secondary@example.test',
);

void main() {
  testWidgets('Adds a mailbox using the shared provider and connection flow', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const []);
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');
    expect(find.text('No mailboxes connected'), findsOneWidget);
    expect(find.byType(Card), findsNothing);

    await tester.tap(find.text('Add mailbox'));
    await tester.pumpAndSettle();
    expect(find.text('Gmail'), findsOneWidget);
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'IMAP server'),
      _primary.host!,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Username or email address'),
      _primary.username,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Password or app password'),
      'app-password',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(AppBar, 'Mailboxes'), findsOneWidget);
    expect(_cardFor(_primary), findsOneWidget);
    expect(workspace.commands.values.single, contains('EXAMINE INBOX'));
  });

  testWidgets('Opens each Inbox and disconnects the selected card only', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.cacheInbox(_primary, 'Primary receipt');
    await workspace.cacheInbox(_secondary, 'Secondary receipt');
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');
    expect(_cardFor(_primary), findsOneWidget);
    expect(_cardFor(_secondary), findsOneWidget);

    await tester.tap(find.text(_secondary.username));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Inbox'), findsOneWidget);
    expect(find.text(_secondary.label), findsOneWidget);
    expect(find.text('Secondary receipt'), findsOneWidget);
    expect(find.text('Primary receipt'), findsNothing);
    expect(find.text('Add mailbox'), findsOneWidget);
    expect(find.byTooltip('Disconnect mailbox'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Mailboxes'), findsOneWidget);

    await tester.tap(_action(_primary, 'Disconnect mailbox'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Remove the saved sign-in'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(_cardFor(_primary), findsOneWidget);

    await _disconnect(tester, _primary);
    expect(_cardFor(_primary), findsNothing);
    expect(_cardFor(_secondary), findsOneWidget);
    expect(workspace.removedPasswords, [_primary.id]);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openMenuItem(tester, 'Email rules');
    await tester.tap(find.text('Create & test rules'));
    await tester.pumpAndSettle();
    expect(find.text('Secondary receipt'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _openMenuItem(tester, 'Mailboxes');
    await _disconnect(tester, _secondary);
    expect(find.byType(Card), findsNothing);
    expect(find.text('Add mailbox'), findsOneWidget);
    expect(workspace.removedPasswords, [_primary.id, _secondary.id]);
  });

  testWidgets('Reloads the tapped mailbox and keeps other cards usable', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.cacheInbox(_primary, 'Primary receipt');
    await workspace.cacheInbox(_secondary, 'Earlier receipt');
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');

    final reload = workspace.holdReload();
    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pump();
    expect(workspace.requestedMailboxes, [null, _secondary.id]);
    final otherReload = tester.widget<IconButton>(
      _action(_primary, 'Reload mailbox'),
    );
    expect(otherReload.onPressed, isNull);
    expect(
      tester
          .widget<IconButton>(_action(_primary, 'Disconnect mailbox'))
          .onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<IconButton>(_action(_secondary, 'Disconnect mailbox'))
          .onPressed,
      isNull,
    );
    expect(
      find.descendant(of: _cardFor(_secondary), matching: _reloadProgress),
      findsOneWidget,
    );

    await tester.tap(find.text(_primary.username));
    await tester.pumpAndSettle();
    expect(find.text('Primary receipt'), findsOneWidget);
    await tester.pageBack();
    await _finishNavigation(tester);

    await workspace.cacheInbox(_secondary, 'New receipt');
    await const CointrailStore().saveTransaction(
      SavedTransaction.manualDraft(DateTime.now()).copyWith(
        values: const RuleValues(amountMinor: 1200, merchant: 'New merchant'),
      ),
    );
    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(find.text('Sync completed'), findsOneWidget);
    expect(_reloadProgress, findsNothing);

    await tester.tap(find.text(_secondary.username));
    await tester.pumpAndSettle();
    expect(find.text('New receipt'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('New merchant'), findsOneWidget);
  });

  testWidgets('A failed reload clears progress and can be retried', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary]);
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');

    final reload = workspace.holdReload();
    await tester.tap(_action(_primary, 'Reload mailbox'));
    await tester.pump();
    const failure = 'Mail sync delayed.';
    reload.complete({
      'failures': [failure],
    });
    await tester.pumpAndSettle();
    expect(find.textContaining(failure), findsOneWidget);
    expect(_reloadProgress, findsNothing);

    await tester.tap(_action(_primary, 'Reload mailbox'));
    await tester.pumpAndSettle();
    expect(workspace.requestedMailboxes, [null, _primary.id, _primary.id]);
  });

  testWidgets('Foreground reload refreshes Inbox with no email rules', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.cacheInbox(_secondary, 'An old receipt');
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');
    expect(workspace.commands, isEmpty);

    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pumpAndSettle();
    expect(find.text('Sync completed'), findsOneWidget);
    expect(workspace.commands.keys, [_secondary.id]);
    expect(workspace.commands[_secondary.id], contains('UID SEARCH ALL'));
    expect((await const CointrailStore().cursor(_secondary.id))?.token, '1');

    await tester.tap(find.text(_secondary.username));
    await tester.pumpAndSettle();
    expect(find.text('This inbox is empty'), findsOneWidget);
    expect(find.text('An old receipt'), findsNothing);
    expect(
      workspace.commands[_secondary.id]!.where((cmd) => cmd == 'EXAMINE INBOX'),
      hasLength(1),
    );
  });

  testWidgets('Foreground reload captures matching mail only once', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    const receipt =
        'From: bank@example.test\r\nSubject: Card purchase\r\n\r\n'
        'Amount: 12.00\r\nMerchant: Corner Bakery\r\n';
    final sample = MailMessage.parse(
      '2',
      Uint8List.fromList(receipt.codeUnits),
    );
    TextMark mark(String value, RuleField field) {
      final start = sample.body.indexOf(value);
      return TextMark(start, start + value.length, field);
    }

    const store = CointrailStore();
    await store.saveRule(
      MailRule.fromSample(
        name: 'Card purchase',
        sample: sample,
        marks: [
          mark('12.00', RuleField.amount),
          mark('Corner Bakery', RuleField.merchant),
        ],
      ),
    );
    await workspace.start(tester);
    workspace.commands.clear();
    workspace.messages[_primary.id] = {2: receipt};
    workspace.messages[_secondary.id] = {2: receipt};
    await _openMenuItem(tester, 'Mailboxes');
    await _reloadWithMessageParsing(tester, _secondary);

    expect(workspace.commands.keys, [_secondary.id]);
    expect((await store.cursor(_secondary.id))?.token, '2');
    expect((await store.cursor(_primary.id))?.token, '1');
    expect(
      (await store.transactions()).single.values.merchant,
      'Corner Bakery',
    );

    // Replay the receipt as if sync stopped after saving it but before
    // recording its checkpoint.
    await store.saveCursor(
      _secondary.id,
      const InboxCursor(token: '1', generation: '1'),
    );
    await _reloadWithMessageParsing(tester, _secondary);
    expect(workspace.insertAttempts, 2);
    expect(await store.transactions(), hasLength(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Corner Bakery'), findsOneWidget);
  });

  testWidgets('A historical scan waits for a mailbox reload to finish', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    final sample = demoMessages.first;
    final amount = sample.body.indexOf('280.00');
    await const CointrailStore().saveRule(
      MailRule.fromSample(
        name: 'Card payment',
        sample: sample,
        marks: [TextMark(amount, amount + '280.00'.length, RuleField.amount)],
      ),
    );
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');
    final reload = workspace.holdReload();
    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pump();

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openMenuItem(tester, 'Email rules');
    await tester.tap(find.text('Scan mailbox'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Scan'));
    await _finishNavigation(tester);
    expect(find.text('Waiting for mailbox sync…'), findsOneWidget);
    expect(workspace.commands, isEmpty);

    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(find.text('Waiting for mailbox sync…'), findsNothing);
    expect(find.text('Transactions'), findsOneWidget);
    expect(workspace.commands.keys, [_primary.id]);
    expect(
      workspace.commands[_primary.id],
      contains(startsWith('UID SEARCH SENTSINCE')),
    );
  });
}

Finder _cardFor(MailboxAccount account) =>
    find.widgetWithText(Card, account.username);

final _reloadProgress = find.byWidgetPredicate(
  (widget) =>
      widget is CircularProgressIndicator &&
      widget.semanticsLabel == 'Reloading mailbox',
);

Finder _action(MailboxAccount account, String tooltip) => find.descendant(
  of: _cardFor(account),
  matching: find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == tooltip,
  ),
);

Future<void> _openMenuItem(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('App menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<void> _finishNavigation(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _reloadWithMessageParsing(
  WidgetTester tester,
  MailboxAccount account,
) async {
  await tester.tap(_action(account, 'Reload mailbox'));
  await tester.pump();
  await tester.runAsync(() async {
    // The IMAP parser runs in an isolate outside the widget test clock.
    final timeout = Stopwatch()..start();
    while (_reloadProgress.evaluate().isNotEmpty &&
        timeout.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  expect(_reloadProgress, findsNothing);
  await tester.pumpAndSettle();
}

Future<void> _disconnect(WidgetTester tester, MailboxAccount account) async {
  await tester.tap(_action(account, 'Disconnect mailbox'));
  await tester.pumpAndSettle();
  expect(find.textContaining(account.username), findsWidgets);
  await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
  await tester.pumpAndSettle();
}

class _TestWorkspace {
  _TestWorkspace(List<MailboxAccount> accounts) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [CointrailStore.channel, AndroidMailSync.channel]) {
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final rows = {
      for (final account in accounts)
        'account/${account.id}': jsonEncode(account.toJson()),
      for (final account in accounts)
        'cursor/${account.id}': jsonEncode(
          const InboxCursor(token: '1', generation: '1').toJson(),
        ),
    };
    final transactions = <String, Map<String, Object?>>{};
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'listValues':
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(args['prefix'] as String)) row.value,
          ];
        case 'writeValue':
          rows[args['key'] as String] = args['value'] as String;
          return null;
        case 'deleteValue':
          rows.remove(args['key']);
          return null;
        case 'listTransactions':
          return transactions.values.toList();
        case 'insertTransaction':
          insertAttempts++;
          final hash = args['hash'] as String;
          if (transactions.containsKey(hash)) return false;
          transactions[hash] = Map<String, Object?>.from(args);
          return true;
        case 'readSecret':
          return 'test-password';
        case 'deleteSecret':
          removedPasswords.add(args['id'] as String);
          return null;
        case 'inboxCacheDirectory' || 'writeSecret':
          return null;
        default:
          fail('Unexpected storage operation: ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(AndroidMailSync.channel, (call) async {
      switch (call.method) {
        case 'request':
          final mailboxId = call.arguments['mailboxId'] as String?;
          requestedMailboxes.add(mailboxId);
          if (mailboxId != null) {
            expect(call.arguments['force'], isTrue);
            if (_pendingReload case final pending?) {
              _pendingReload = null;
              return pending.future;
            }
          }
          return {'failures': <String>[]};
        case 'schedule' ||
            'acquireMailbox' ||
            'releaseMailbox' ||
            'cancelReconnectNotification':
          return null;
        default:
          fail('Unexpected sync operation: ${call.method}');
      }
    });
  }

  final commands = <String, List<String>>{};
  final messages = <String, Map<int, String>>{};
  final removedPasswords = <String>[];
  final requestedMailboxes = <String?>[];
  var insertAttempts = 0;
  final _cache = InboxCache(const CointrailStore(), shared: true);
  Completer<Map<String, Object>>? _pendingReload;

  Future<void> start(WidgetTester tester, {bool android = false}) async {
    await tester.pumpWidget(
      MyApp(androidSync: android, openImapSession: _openSession),
    );
    await tester.pumpAndSettle();
  }

  Future<void> cacheInbox(MailboxAccount account, String subject) async {
    await _cache.saveHeaders(account.id, '1', [
      MailHeader(id: '1', sender: 'bank@example.test', subject: subject),
    ]);
    await _cache.saveIndex(account.id, '1', ['1']);
  }

  Completer<Map<String, Object>> holdReload() =>
      _pendingReload = Completer<Map<String, Object>>();

  Future<ImapSession> _openSession(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) {
    final mailboxCommands = commands.putIfAbsent(account.id, () => []);
    final mailboxMessages = messages[account.id] ?? const {};
    final server = StreamController<Uint8List>();
    void reply(String line) =>
        server.add(Uint8List.fromList(utf8.encode(line)));

    reply('* OK Test mailbox\r\n');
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
        if (!command.startsWith('LOGIN ')) mailboxCommands.add(command);
        if (command == 'EXAMINE INBOX') {
          reply('* OK [UIDVALIDITY 1] Inbox generation\r\n');
          reply('* OK [UIDNEXT 2] Next UID\r\n');
        } else if (command.startsWith('UID SEARCH')) {
          reply('* SEARCH ${mailboxMessages.keys.join(' ')}\r\n');
        } else if (command.startsWith('UID FETCH')) {
          final uids = command.split(' ')[2].split(',').map(int.parse);
          for (final uid in uids) {
            final raw = mailboxMessages[uid];
            if (raw == null) continue;
            if (command.contains('HEADER.FIELDS')) {
              final header = raw.substring(0, raw.indexOf('\r\n\r\n') + 4);
              reply(
                '* $uid FETCH (UID $uid BODY[HEADER.FIELDS (FROM SUBJECT DATE)] '
                '{${utf8.encode(header).length}}\r\n$header)\r\n',
              );
            } else if (command.contains('RFC822.SIZE')) {
              reply(
                '* $uid FETCH (UID $uid RFC822.SIZE ${utf8.encode(raw).length})\r\n',
              );
            } else if (command.endsWith('(UID BODY.PEEK[])')) {
              reply(
                '* $uid FETCH (UID $uid BODY[] {${utf8.encode(raw).length}}\r\n$raw)\r\n',
              );
            }
          }
        }
        reply('$tag OK done\r\n');
      },
    );
  }
}
