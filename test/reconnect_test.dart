import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cointrail/gmail_auth.dart';
import 'package:cointrail/imap.dart';
import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mail_sync.dart';
import 'package:cointrail/mailbox.dart';
import 'package:cointrail/main.dart' show MyApp;
import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show AlertDialog, AppBar, FilledButton, TextFormField;

import 'fixtures/sample_mail.dart';

const _gmail = MailboxAccount.gmail(
  id: 'gmail-account',
  username: 'gmail-user@example.test',
);
const _imap = MailboxAccount.imap(
  id: 'imap-account',
  host: 'imap.example.test',
  port: 993,
  username: 'imap-user@example.test',
);
const _token = 'private-access-token';
const _oldPassword = 'old-password';
const _newPassword = 'new-password';
const _banner = 'Mailbox needs reconnecting';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const store = CointrailStore();
  late _Storage storage;

  setUp(() {
    storage = _Storage();
    _mockChannel(CointrailStore.channel, storage.handle);
  });

  group('Background sync', () {
    late _Worker worker;
    late List<String> logs;

    setUp(() {
      storage.addAccount(_gmail, const InboxCursor(token: '100'));
      worker = _Worker();
      logs = _recordLogs();
    });

    void expectPrivateLogs() {
      final output = logs.join('\n');
      expect(output, contains('sync.worker_completed'));
      expect(output, isNot(contains(_gmail.username)));
      expect(output, isNot(contains(_token)));
    }

    test('a rejected Gmail sign-in pauses sync and notifies once', () async {
      final checkpoint = storage.rows['cursor/${_gmail.id}'];

      for (var run = 0; run < 3; run++) {
        expect(await worker.run(), {'retry': false, 'failures': isEmpty});
        expect(await store.reconnectRequired(_gmail.id), isTrue);
      }

      expect(worker.tokenRequests, 1);
      expect(worker.notifiedMailboxes, [_gmail.id]);
      expect(storage.rows['cursor/${_gmail.id}'], checkpoint);
      expect(await store.lastMailboxSync(_gmail.id), isNull);
      expect(logs.join('\n'), contains('sync.mailbox_reconnect_required'));
      expectPrivateLogs();
    });

    test('a blocked notification is tried again on the next run', () async {
      worker.notificationsAllowed = false;
      await worker.run();
      await worker.run();
      expect(worker.notifiedMailboxes, hasLength(2));

      worker.notificationsAllowed = true;
      await worker.run();
      await worker.run();
      expect(worker.notifiedMailboxes, hasLength(3));
      expect(worker.tokenRequests, 1);
      expectPrivateLogs();
    });

    test('a foreground run saves the state without a notification', () async {
      worker.notifyTransactions = false;
      await worker.run();
      await worker.run();

      expect(await store.reconnectRequired(_gmail.id), isTrue);
      expect(worker.notifiedMailboxes, isEmpty);
      expectPrivateLogs();
    });

    test(
      'reload checks only the requested mailbox even if recently synced',
      () async {
        storage.addAccount(
          _imap,
          const InboxCursor(token: '18', generation: '2'),
        );
        await store.markMailboxSynced(_gmail.id, DateTime.now());
        worker.mailboxId = _gmail.id;

        expect(await worker.run(), {
          'retry': false,
          'failures': ['Reconnect this mailbox and try again.'],
        });
        expect(worker.tokenRequests, 1);
        expect(worker.lockedMailboxes, [_gmail.id]);
        expect(worker.notifiedMailboxes, isEmpty);
        expect(await store.reconnectRequired(_gmail.id), isTrue);
        expect(await store.reconnectRequired(_imap.id), isFalse);
        expectPrivateLogs();
        expect(logs.join('\n'), isNot(contains(_gmail.id)));
      },
    );

    test(
      'reload reports a disconnected mailbox without syncing others',
      () async {
        worker.mailboxId = _imap.id;

        expect(await worker.run(), {
          'retry': false,
          'failures': ['This mailbox is no longer connected.'],
        });
        expect(worker.lockedMailboxes, isEmpty);
        expect(worker.tokenRequests, 0);
      },
    );

    test('a new incident after reconnecting notifies again', () async {
      await worker.run();
      await store.clearReconnectRequired(_gmail.id);
      expect(await store.reconnectRequired(_gmail.id), isFalse);

      await worker.run();
      await worker.run();
      expect(worker.tokenRequests, 2);
      expect(worker.notifiedMailboxes, [_gmail.id, _gmail.id]);
      expectPrivateLogs();
    });

    test('a transient sign-in failure asks for a retry', () async {
      worker.authCode = 'transient';
      final checkpoint = storage.rows['cursor/${_gmail.id}'];

      for (var run = 1; run <= 2; run++) {
        final finished = await worker.run();
        expect(finished['retry'], isTrue);
        expect(finished['failures'], hasLength(1));
        expect(worker.tokenRequests, run);
      }

      expect(await store.reconnectRequired(_gmail.id), isFalse);
      expect(worker.notifiedMailboxes, isEmpty);
      expect(storage.rows['cursor/${_gmail.id}'], checkpoint);
      expectPrivateLogs();
    });
  });

  test('an IMAP mailbox reconnects from its saved cursor', () async {
    storage.addAccount(
      _imap,
      const InboxCursor(token: '18', generation: '2'),
      password: _oldPassword,
    );
    final checkpoint = storage.rows['cursor/${_imap.id}'];
    final server = _ImapServer();
    final workspace = MailWorkspace(store, openSession: server.open);
    Future<void> sync() => workspace.syncAccount(
      _imap,
      const [],
      categorySettings: CategoryRuleSettings(),
      cache: InboxCache(store),
    );

    await expectLater(sync(), throwsA(isA<MailboxReconnectRequired>()));
    expect(await store.reconnectRequired(_imap.id), isTrue);
    expect(storage.rows['cursor/${_imap.id}'], checkpoint);

    await expectLater(
      workspace.reconnectImap(_imap, 'wrong-password'),
      throwsA(isA<ImapAuthenticationFailed>()),
    );
    expect(await store.reconnectRequired(_imap.id), isTrue);
    expect(storage.secrets[_imap.id], _oldPassword);

    await workspace.reconnectImap(_imap, _newPassword);
    expect(await store.reconnectRequired(_imap.id), isFalse);
    expect(storage.secrets[_imap.id], _newPassword);
    expect(storage.rows['cursor/${_imap.id}'], checkpoint);

    await sync();
    expect(await store.reconnectRequired(_imap.id), isFalse);
  });

  test('a sign-in rejected after a dropped connection is reported', () async {
    storage.addAccount(
      _imap,
      const InboxCursor(token: '18', generation: '2'),
      password: _newPassword,
    );
    final logs = _recordLogs();
    final server = _ImapServer();
    late ImapSession connection;
    final workspace = MailWorkspace(
      store,
      openSession: (account, password, {onProgress}) async =>
          connection = await server.open(account, password),
    );

    await expectLater(
      workspace.withSession(_imap, (session) async {
        storage.secrets[_imap.id] = _oldPassword;
        final listed = session.list();
        connection.close();
        return await listed;
      }),
      throwsA(isA<MailboxReconnectRequired>()),
    );
    expect(await store.reconnectRequired(_imap.id), isTrue);
    final output = logs.join('\n');
    expect(output, contains('Cointrail ERROR imap.reconnect_failed'));
    expect(output, isNot(contains(_oldPassword)));
    expect(output, isNot(contains(_newPassword)));
  });

  testWidgets('The reconnect banner clears after an IMAP sign-in', (
    tester,
  ) async {
    storage.addAccount(
      _imap,
      const InboxCursor(token: '18', generation: '2'),
      password: _oldPassword,
    );
    await store.setReconnectRequired(_imap.id);
    await tester.pumpWidget(MyApp(openImapSession: _ImapServer().open));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Transactions'), findsOneWidget);
    expect(find.text(_banner), findsOneWidget);

    await tester.tap(find.byTooltip('App menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Email rules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create & test rules'));
    await tester.pumpAndSettle();
    expect(find.text('Inbox'), findsOneWidget);
    expect(find.text(_banner), findsOneWidget);

    await tester.tap(find.text('Reconnect'));
    await tester.pumpAndSettle();
    final dialog = find.widgetWithText(AlertDialog, 'Reconnect mailbox');
    expect(dialog, findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Password or app password'),
      _newPassword,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Reconnect'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(find.text('Inbox'), findsOneWidget);
    expect(find.text(_banner), findsNothing);
    expect(find.text('An IMAP receipt'), findsOneWidget);
    expect(storage.secrets[_imap.id], _newPassword);

    // Back through the Inbox and Email rules.
    for (var page = 0; page < 2; page++) {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    expect(find.widgetWithText(AppBar, 'Transactions'), findsOneWidget);
    expect(find.text(_banner), findsNothing);
  });

  testWidgets('Startup shows existing transactions without a mailbox', (
    tester,
  ) async {
    final sample = demoMessages.first;
    TextMark mark(String value, RuleField field) {
      final start = sample.body.indexOf(value);
      return TextMark(start, start + value.length, field);
    }

    final rule = MailRule.fromSample(
      name: 'Card payment',
      sample: sample,
      marks: [
        mark('280.00', RuleField.amount),
        mark('Northstar Coffee', RuleField.merchant),
      ],
    );
    storage.rows['rule/${rule.id}'] = jsonEncode(rule.toJson());
    storage.transactions.add({
      'hash': 'existing-receipt',
      'merchant': 'Grocer',
      'amountMinor': 4000,
      'occurredAtUtcUs': DateTime.now().microsecondsSinceEpoch,
      'direction': TransactionDirection.debit.name,
      'paymentMode': PaymentMode.others.id,
      'category': TransactionCategory.others.id,
      'description': '',
      'captureMetadata': jsonEncode({
        'subject': 'Receipt',
        'sender': 'bank@example.test',
        'ruleName': rule.name,
        'ruleId': rule.id,
      }),
    });

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('Grocer'), findsOneWidget);
    expect(find.text('Local storage could not be opened.'), findsNothing);
    expect(find.text(_banner), findsNothing);
  });

  test('mailboxes with identical message IDs keep separate caches', () async {
    final directory = await Directory.systemTemp.createTemp(
      'cointrail-reconnect-test',
    );
    addTearDown(() => directory.delete(recursive: true));
    storage.cacheDirectory = directory.path;
    const generation = '1';
    const ids = ['7'];
    MailMessage message(MailboxAccount account) => MailMessage(
      header: MailHeader(
        id: ids.single,
        sender: 'bank@example.test',
        subject: 'Subject for ${account.id}',
      ),
      body: 'Body for ${account.id}',
      hash: 'hash-${account.id}',
    );

    final cache = InboxCache(store);
    for (final account in [_gmail, _imap]) {
      final saved = message(account);
      await cache.validate(account.id, generation);
      await cache.saveHeaders(account.id, generation, [saved.header]);
      await cache.saveIndex(account.id, generation, ids);
      await cache.saveMessage(account.id, generation, saved);
    }
    await cache.maintain([_gmail.id, _imap.id]);

    Future<void> expectCached(InboxCache cache, MailboxAccount account) async {
      final expected = message(account);
      final headers = await cache.headers(account.id, generation, ids);
      expect(headers[ids.single]?.subject, expected.header.subject);
      expect((await cache.index(account.id))?.ids, ids);
      final body = await cache.message(account.id, generation, ids.single);
      expect(body?.body, expected.body);
      expect(body?.hash, expected.hash);
    }

    await expectCached(cache, _gmail);
    await expectCached(cache, _imap);

    await cache.disconnect(_gmail.id);
    // A new cache reads what remains in storage rather than in memory.
    final restarted = InboxCache(store);
    expect(await restarted.headers(_gmail.id, generation, ids), isEmpty);
    expect(await restarted.index(_gmail.id), isNull);
    expect(await restarted.message(_gmail.id, generation, ids.single), isNull);
    await expectCached(cache, _imap);
    await expectCached(restarted, _imap);
  });
}

void _mockChannel(
  MethodChannel channel,
  Future<Object?> Function(MethodCall call) handler,
) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, handler);
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

List<String> _recordLogs() {
  final logs = <String>[];
  final previousDebugPrint = debugPrint;
  debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
  addTearDown(() => debugPrint = previousDebugPrint);
  return logs;
}

class _Storage {
  final rows = <String, String>{};
  final secrets = <String, String>{};
  final transactions = <Map<String, Object?>>[];
  String? cacheDirectory;

  void addAccount(
    MailboxAccount account,
    InboxCursor cursor, {
    String? password,
  }) {
    rows['account/${account.id}'] = jsonEncode(account.toJson());
    rows['cursor/${account.id}'] = jsonEncode(cursor.toJson());
    if (password != null) secrets[account.id] = password;
  }

  Future<Object?> handle(MethodCall call) async {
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
      case 'readSecret':
        return secrets[args['id']];
      case 'writeSecret':
        secrets[args['id'] as String] = args['password'] as String;
        return null;
      case 'listTransactions':
        return transactions;
      case 'inboxCacheDirectory':
        return cacheDirectory;
      default:
        fail('Unexpected storage operation: ${call.method}');
    }
  }
}

/// Runs the background worker against a Gmail account that cannot sign in.
class _Worker {
  _Worker() {
    _mockChannel(AndroidMailSync.channel, _handleSync);
    _mockChannel(GmailAuth.channel, _handleAuth);
  }

  String authCode = 'reauthorization_required';
  String? mailboxId;
  bool notifyTransactions = true;
  bool notificationsAllowed = true;
  int tokenRequests = 0;
  final lockedMailboxes = <String>[];
  final notifiedMailboxes = <String>[];
  final _finished = <Map<Object?, Object?>>[];

  Future<Map<Object?, Object?>> run() async {
    _finished.clear();
    await const AndroidMailSync().runWorker();
    return _finished.single;
  }

  Future<Object?> _handleSync(MethodCall call) async {
    switch (call.method) {
      case 'ready':
        return {
          'force': false,
          'notifyTransactions': notifyTransactions,
          'mailboxId': mailboxId,
        };
      case 'acquireMailbox':
        lockedMailboxes.add(call.arguments['id'] as String);
        return null;
      case 'releaseMailbox':
        return null;
      case 'notifyMailboxReconnectRequired':
        notifiedMailboxes.add(call.arguments['mailboxId'] as String);
        return notificationsAllowed;
      case 'finished':
        _finished.add(call.arguments as Map<Object?, Object?>);
        return null;
      default:
        fail('Unexpected sync operation: ${call.method}');
    }
  }

  Future<Object?> _handleAuth(MethodCall call) async {
    expect(call.method, 'accessToken');
    tokenRequests++;
    throw PlatformException(
      code: authCode,
      message: 'Rejected $_token for ${_gmail.username}',
    );
  }
}

/// Accepts only [_newPassword] and holds one message.
class _ImapServer {
  Future<ImapSession> open(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) {
    final server = StreamController<Uint8List>();
    void reply(String text) =>
        server.add(Uint8List.fromList(utf8.encode(text)));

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
        if (command.startsWith('LOGIN ') && !command.contains(_newPassword)) {
          reply('$tag NO [AUTHENTICATIONFAILED] Login rejected\r\n');
          return;
        }
        if (command == 'EXAMINE INBOX') {
          reply('* OK [UIDVALIDITY 2] UIDs are valid\r\n');
        } else if (command.startsWith('UID SEARCH')) {
          reply('* SEARCH 18\r\n');
        } else if (command.contains('HEADER.FIELDS')) {
          const header =
              'From: bank@example.test\r\nSubject: An IMAP receipt\r\n\r\n';
          reply(
            '* 1 FETCH (UID 18 BODY[HEADER.FIELDS (FROM SUBJECT DATE)] '
            '{${header.length}}\r\n$header)\r\n',
          );
        }
        reply('$tag OK done\r\n');
      },
    );
  }
}
