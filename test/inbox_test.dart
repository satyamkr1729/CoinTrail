import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:cointrail/inbox.dart';
import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/inbox_search.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mail_sync.dart';
import 'package:cointrail/main.dart' show MyApp;
import 'package:cointrail/workspace.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart'
    show MethodCall, PlatformException, StandardMethodCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    show
        AppBar,
        DropdownMenu,
        LinearProgressIndicator,
        ListView,
        Offset,
        OutlineInputBorder,
        Scrollable,
        ScrollableState,
        Size,
        SnackBar,
        SnackBarBehavior,
        TextFormField;

const _account = MailboxAccount.imap(
  id: 'inbox-test-account',
  host: 'imap.example.test',
  port: 993,
  username: 'me@example.test',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const store = CointrailStore();
  late Directory directory;
  Completer<String?>? pendingCacheDirectory;
  var requestedCacheDirectory = false;
  var failHeaderReads = false;
  var headerReads = 0;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('cointrail-inbox-test');
    pendingCacheDirectory = null;
    requestedCacheDirectory = false;
    failHeaderReads = false;
    headerReads = 0;
    final rows = {'account/${_account.id}': jsonEncode(_account.toJson())};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'listValues':
          final prefix = args['prefix'] as String;
          if (prefix.startsWith('inboxCache/')) {
            headerReads++;
            if (failHeaderReads) {
              throw PlatformException(
                code: 'storage_error',
                message: 'Private cached sender and subject',
              );
            }
          }
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(prefix)) row.value,
          ];
        case 'writeValue':
          rows[args['key'] as String] = args['value'] as String;
          return null;
        case 'deleteValue':
          rows.remove(args['key']);
          return null;
        case 'readSecret':
          return 'test-password';
        case 'listTransactions':
          return <String>[];
        case 'inboxCacheDirectory':
          requestedCacheDirectory = true;
          if (pendingCacheDirectory case final pending?) {
            return await pending.future;
          }
          return directory.path;
        default:
          fail('Unexpected storage operation: ${call.method}');
      }
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(CointrailStore.channel, null);
      await directory.delete(recursive: true);
    });
  });

  testWidgets('Android shows Inbox updates committed by the worker', (
    tester,
  ) async {
    pendingCacheDirectory = Completer<String?>()..complete(null);
    final server = _InboxServer();
    final cache = InboxCache(store, shared: true);
    const existing = MailHeader(
      id: '12',
      sender: 'bank@example.test',
      subject: 'Earlier email',
    );
    await cache.saveHeaders(_account.id, '1', [existing]);
    await cache.saveIndex(_account.id, '1', ['12']);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requested = <MethodCall>[];
    messenger.setMockMethodCallHandler(AndroidMailSync.channel, (call) async {
      requested.add(call);
      return switch (call.method) {
        'schedule' => null,
        'request' => {'failures': <String>[]},
        _ => fail('Unexpected Android sync operation: ${call.method}'),
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(AndroidMailSync.channel, null),
    );

    await tester.pumpWidget(
      MyApp(androidSync: true, openImapSession: server.open),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Transactions'), findsOneWidget);
    expect(requested.map((call) => call.method), ['schedule', 'request']);
    expect(requested.first.arguments, {'enabled': true});
    expect(requested.last.arguments['force'], isFalse);
    expect(server.connections, 0);

    final readsBeforeOpen = headerReads;
    await _openInbox(tester);
    expect(find.text('Earlier email'), findsOneWidget);
    expect(headerReads - readsBeforeOpen, 1);

    await cache.saveHeaders(_account.id, '1', [
      const MailHeader(
        id: '13',
        sender: 'other@example.test',
        subject: 'New email from worker',
      ),
    ]);
    await cache.saveIndex(_account.id, '1', ['13', '12']);
    final readsBeforeUpdate = headerReads;
    await messenger.handlePlatformMessage(
      AndroidMailSync.channel.name,
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('completed'),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('New email from worker'), findsOneWidget);
    expect(find.text('1–2 of 2'), findsOneWidget);
    expect(headerReads - readsBeforeUpdate, 1);

    await tester.pageBack();
    await tester.pumpAndSettle();
    final readsBeforeReopen = headerReads;
    await _openInboxFromRules(tester);
    expect(find.text('New email from worker'), findsOneWidget);
    expect(headerReads - readsBeforeReopen, lessThanOrEqualTo(1));
    expect(server.connections, 0);
    expect(requested, hasLength(2));
  });

  testWidgets('Inbox joins the first load and reopens the current page', (
    tester,
  ) async {
    pendingCacheDirectory = Completer<String?>()..complete(null);
    final server = _InboxServer();
    final allowConnection = Completer<void>();
    var connectionAttempts = 0;
    await tester.pumpWidget(
      MyApp(
        openImapSession: (account, password, {onProgress}) async {
          connectionAttempts++;
          await allowConnection.future;
          return server.open(account, password, onProgress: onProgress);
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Transactions'), findsOneWidget);
    expect(connectionAttempts, 0);

    await _openEmailRules(tester);
    expect(find.text('Email rules'), findsOneWidget);
    expect(connectionAttempts, 1);

    await tester.tap(find.text('Create & test rules'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Inbox'), findsOneWidget);
    expect(find.text('Loading inbox…'), findsOneWidget);
    expect(connectionAttempts, 1);
    expect(server.connections, 0);

    allowConnection.complete();
    await tester.pumpAndSettle();
    expect(find.text('1–20 of 45'), findsOneWidget);
    expect(server.connections, 1);

    final nextPage = find.byTooltip('Next page');
    await tester.scrollUntilVisible(
      nextPage,
      350,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(nextPage);
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 3'), findsOneWidget);
    expect(server.connections, 2);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openInboxFromRules(tester);
    expect(find.text('21–40 of 45'), findsOneWidget);
    expect(server.connections, 2);
    expect(
      server.commands.where((command) => command == 'UID SEARCH ALL'),
      hasLength(1),
    );

    await tester.tap(find.byTooltip('Refresh inbox'));
    await tester.pumpAndSettle();
    expect(find.text('1–20 of 45'), findsOneWidget);
    expect(server.connections, 3);
    expect(
      server.commands.where((command) => command == 'UID SEARCH ALL'),
      hasLength(2),
    );
  });

  testWidgets('loads the inbox and accepts search while cleanup is pending', (
    tester,
  ) async {
    final server = _InboxServer();
    final delayedCleanup = pendingCacheDirectory = Completer<String?>();
    await tester.pumpWidget(MyApp(openImapSession: server.open));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Transactions'), findsOneWidget);
    expect(requestedCacheDirectory, isTrue);
    expect(delayedCleanup.isCompleted, isFalse);
    await _openInbox(tester);
    expect(find.text('Messages'), findsOneWidget);
    expect(find.text('1–20 of 45'), findsOneWidget);
    expect(delayedCleanup.isCompleted, isFalse);

    await tester.tap(find.text('Search emails'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Sender address'),
      'bank@example.test',
    );
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Search results'), findsOneWidget);
    expect(find.text('1–20 of 44'), findsOneWidget);

    final commandsAfterSearch = List.of(server.commands);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openInboxFromRules(tester);
    expect(find.text('Search results'), findsOneWidget);
    expect(find.text('1–20 of 44'), findsOneWidget);
    expect(server.commands, commandsAfterSearch);

    await tester.tap(find.text('Clear search'));
    await tester.pumpAndSettle();
    expect(find.text('Messages'), findsOneWidget);
    expect(find.text('1–20 of 45'), findsOneWidget);
    delayedCleanup.complete(null);
    await tester.pumpAndSettle();
  });

  testWidgets('pins Inbox controls and loading status on a narrow screen', (
    tester,
  ) async {
    pendingCacheDirectory = Completer<String?>()..complete(null);
    final server = _InboxServer();
    Completer<void>? refresh;
    await tester.pumpWidget(
      MyApp(
        openImapSession: (account, password, {onProgress}) async {
          if (refresh case final pending?) await pending.future;
          return server.open(account, password, onProgress: onProgress);
        },
      ),
    );
    await tester.pumpAndSettle();
    await _openInbox(tester);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpAndSettle();

    final mailbox = find.byType(DropdownMenu<String>);
    final disconnect = find.byTooltip('Disconnect mailbox');
    final search = find.text('Search emails');
    final add = find.text('Add mailbox');
    final picker = tester.widget<DropdownMenu<String>>(mailbox);
    final border = picker.inputDecorationTheme!.border! as OutlineInputBorder;
    final mailboxBounds = tester.getRect(mailbox);
    expect(
      border.borderRadius.topLeft.x,
      greaterThan(mailboxBounds.height / 2),
    );
    final disconnectBounds = tester.getRect(disconnect);
    expect(disconnectBounds.left, greaterThanOrEqualTo(mailboxBounds.right));
    expect(disconnectBounds.center.dy, closeTo(mailboxBounds.center.dy, 1));
    final searchBounds = tester.getRect(search);
    final addBounds = tester.getRect(add);
    expect(searchBounds.top, greaterThan(mailboxBounds.bottom));
    expect(searchBounds.right, lessThan(addBounds.left));
    expect(searchBounds.center.dy, closeTo(addBounds.center.dy, 1));

    await tester.tap(search);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Sender address'),
      'bank@example.test',
    );
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(find.text('1–20 of 44'), findsOneWidget);

    final refreshGate = refresh = Completer<void>();
    await tester.tap(find.byTooltip('Refresh inbox'));
    await tester.pump();
    final filter = find.text('bank@example.test').first;
    final clear = find.text('Clear search');
    final status = find.text('Searching emails…');
    final progress = find.byType(LinearProgressIndicator);
    final pinned = [
      mailbox,
      disconnect,
      search,
      add,
      filter,
      clear,
      status,
      progress,
    ];
    final pinnedBounds = pinned.map(tester.getRect).toList();
    final list = find.byType(ListView);
    expect(
      tester.getTopLeft(status).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(clear).dy),
    );
    expect(
      tester.getTopLeft(progress).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(status).dy),
    );
    expect(
      tester.getRect(progress).bottom,
      lessThanOrEqualTo(tester.getTopLeft(list).dy),
    );
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)),
        )
        .position;
    final initialOffset = scroll.pixels;
    await tester.drag(list, const Offset(0, -140));
    await tester.pump(const Duration(milliseconds: 200));
    expect(scroll.pixels, greaterThan(initialOffset));
    expect(pinned.map(tester.getRect), pinnedBounds);

    refreshGate.complete();
    await tester.pumpAndSettle();
    expect(progress, findsNothing);
  });

  testWidgets(
    'an inbox connection error appears briefly and refresh can retry',
    (tester) async {
      pendingCacheDirectory = Completer<String?>()..complete(null);
      final server = _InboxServer();
      var failConnection = true;
      const message = 'The IMAP connection timed out.';
      await tester.pumpWidget(
        MyApp(
          openImapSession: (account, password, {onProgress}) async {
            if (failConnection) throw const ImapException(message);
            return server.open(account, password, onProgress: onProgress);
          },
        ),
      );
      await tester.pumpAndSettle();

      final notification = find.widgetWithText(SnackBar, message);
      expect(notification, findsNothing);
      await _openInbox(tester);
      expect(notification, findsOneWidget);
      expect(
        tester.widget<SnackBar>(notification).behavior,
        SnackBarBehavior.floating,
      );
      expect(find.text('This inbox is empty'), findsNothing);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text(message), findsNothing);

      failConnection = false;
      await tester.tap(find.byTooltip('Refresh inbox'));
      await tester.pumpAndSettle();
      expect(find.text('1–20 of 45'), findsOneWidget);
    },
  );

  test(
    'a cache error falls back to IMAP and omits private diagnostics',
    () async {
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = originalDebugPrint);
      failHeaderReads = true;
      final server = _InboxServer();
      final inbox = InboxLoader(
        MailWorkspace(store, openSession: server.open),
        InboxCache(store),
      );

      final page = await _load(inbox);
      expect(page.headers, hasLength(20));
      expect(server.headerFetches, hasLength(1));
      expect(logs, contains(startsWith('Cointrail ERROR inbox.cache_failed')));
      expect(logs.join('\n'), contains('read_headers'));
      expect(
        logs.join('\n'),
        isNot(contains('Private cached sender and subject')),
      );
    },
  );

  test(
    'revisits cached pages without IMAP and prunes deleted messages',
    () async {
      final server = _InboxServer();
      final cache = _ObservedCache(store);
      final inbox = InboxLoader(
        MailWorkspace(store, openSession: server.open),
        cache,
      );

      final first = await _load(inbox);
      final second = await _load(inbox, page: 1, previous: first);
      expect(first.headers.first.id, '45');
      expect(
        second.headers.map((header) => header.id),
        List.generate(20, (i) => (25 - i).toString()),
      );
      expect(server.connections, 2);

      final revisited = await _load(inbox, page: 1, previous: second);
      expect(revisited.headers, hasLength(20));
      expect(server.connections, 2);
      expect(server.headerFetches, hasLength(2));

      await cache.saveMessage(_account.id, '1', _message(second.headers.first));
      server.uids.remove(25);
      final refreshed = await _load(inbox, previous: revisited);
      expect(refreshed.ids, isNot(contains('25')));
      expect(server.connections, 3);
      expect(server.headerFetches, hasLength(2));
      await cache.pruning;
      expect(await cache.message(_account.id, '1', '25'), isNull);
      expect(await cache.headers(_account.id, '1', ['25']), isEmpty);
    },
  );

  test(
    'servers can return sender substrings and reject Unicode search',
    () async {
      final server = _InboxServer();
      final inbox = InboxLoader(
        MailWorkspace(store, openSession: server.open),
        InboxCache(store),
      );
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = originalDebugPrint);

      const query = InboxSearch(sender: 'bank@example.test', subject: 'RÉSUMÉ');
      final first = await _load(inbox, query: query);
      expect(first.ids, hasLength(43));
      expect(first.ids, isNot(contains('44')));
      expect(first.ids, isNot(contains('43')));
      expect(first.headers, hasLength(20));
      final next = await _load(inbox, page: 1, previous: first, query: query);
      expect(next.headers, hasLength(20));
      expect(server.connections, 1);
      expect(server.commands, contains('UID SEARCH FROM "bank@example.test"'));
      expect(
        logs,
        contains(startsWith('Cointrail DEBUG inbox.search_completed')),
      );
      expect(logs.join('\n'), isNot(contains('bank@example.test')));
      expect(logs.join('\n'), isNot(contains('RÉSUMÉ')));
    },
  );

  test('reopening a message makes no IMAP request', () async {
    final server = _InboxServer();
    final inbox = InboxLoader(
      MailWorkspace(store, openSession: server.open),
      InboxCache(store),
    );
    final page = await _load(inbox);
    final id = page.headers.first.id!;
    final first = await inbox.openMessage(_account, page.generation, id);
    final count = server.commands.length;
    expect(first.message?.body, 'Receipt body');
    expect(server.connections, 2);

    final reopened = await inbox.openMessage(_account, page.generation, id);
    expect(reopened.message?.body, first.message?.body);
    expect(reopened.message?.hash, first.message?.hash);
    expect(reopened.message?.header.subject, first.message?.header.subject);
    expect(server.connections, 2);
    expect(server.commands, hasLength(count));
  });

  test(
    'persists opened messages, expires both caches and isolates UID validity',
    () async {
      var now = DateTime.utc(2026, 1, 1);
      InboxCache newCache() => InboxCache(store, now: () => now);
      final original = newCache();
      const header = MailHeader(
        id: '7',
        sender: 'bank@example.test',
        subject: 'Receipt',
      );
      await original.validate(_account.id, '10');
      await original.saveHeaders(_account.id, '10', [header]);
      await original.saveMessage(_account.id, '10', _message(header));

      final restarted = newCache();
      await restarted.validate(_account.id, '10');
      expect(
        (await restarted.headers(_account.id, '10', ['7']))['7']?.subject,
        'Receipt',
      );
      final reopened = await restarted.message(_account.id, '10', '7');
      expect(reopened?.body, 'Cached receipt');
      expect(reopened?.hash, 'original-message-hash');

      now = now.add(const Duration(days: 7));
      expect(await restarted.headers(_account.id, '10', ['7']), isEmpty);
      expect(await restarted.message(_account.id, '10', '7'), isNull);
      await restarted.maintain([_account.id]);

      await restarted.saveHeaders(_account.id, '10', [header]);
      await restarted.saveMessage(_account.id, '10', _message(header));
      await restarted.validate(_account.id, '11');
      expect(await restarted.headers(_account.id, '11', ['7']), isEmpty);
      expect(await restarted.message(_account.id, '11', '7'), isNull);
      await restarted.disconnect(_account.id);
      await restarted.saveMessage(_account.id, '11', _message(header));
      expect(await restarted.message(_account.id, '11', '7'), isNull);
    },
  );
}

MailMessage _message(MailHeader header) => MailMessage(
  header: header,
  body: 'Cached receipt',
  hash: 'original-message-hash',
);

Future<void> _openInbox(WidgetTester tester) async {
  await _openEmailRules(tester);
  await _openInboxFromRules(tester);
}

Future<void> _openEmailRules(WidgetTester tester) async {
  await tester.tap(find.byTooltip('App menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Email rules'));
  await tester.pumpAndSettle();
}

Future<void> _openInboxFromRules(WidgetTester tester) async {
  await tester.tap(find.text('Create & test rules'));
  await tester.pumpAndSettle();
}

class _ObservedCache extends InboxCache {
  _ObservedCache(super.store);

  Future<void>? pruning;

  @override
  Future<void> prune(
    String accountId,
    String generation,
    Set<String> liveIds,
  ) => pruning = super.prune(accountId, generation, liveIds);
}

Future<InboxPage> _load(
  InboxLoader inbox, {
  int page = 0,
  InboxPage? previous,
  InboxSearch query = const InboxSearch(),
}) async => (await inbox.load(
  _account,
  query,
  page: page,
  ids: previous?.ids ?? [],
  generation: previous?.generation,
  refresh: page == 0,
  isCurrent: () => true,
))!;

class _InboxServer {
  final uids = List.generate(45, (index) => index + 1);
  final commands = <String>[];
  final headerFetches = <List<int>>[];
  int connections = 0;

  Future<ImapSession> open(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) {
    connections++;
    final server = StreamController<Uint8List>();
    void reply(String value) =>
        server.add(Uint8List.fromList(utf8.encode(value)));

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
        if (!command.startsWith('LOGIN ')) commands.add(command);
        if (command == 'EXAMINE INBOX') {
          reply('* OK [UIDVALIDITY 1] Inbox generation\r\n');
        } else if (command.startsWith('UID SEARCH CHARSET UTF-8')) {
          reply('$tag NO [BADCHARSET (US-ASCII)] Unsupported charset\r\n');
          return;
        } else if (command.startsWith('UID SEARCH')) {
          reply('* SEARCH ${uids.join(' ')}\r\n');
        } else if (command.contains('HEADER.FIELDS')) {
          final requested = command
              .split(' ')[2]
              .split(',')
              .map(int.parse)
              .toList();
          headerFetches.add(requested);
          for (final uid in requested.where(uids.contains)) {
            final sender = uid == 44
                ? 'not-bank@example.test'
                : 'bank@example.test';
            final subject = uid == 43
                ? 'Other'
                : '=?UTF-8?Q?R=C3=A9sum=C3=A9?=';
            final header = 'From: $sender\r\nSubject: $subject\r\n\r\n';
            reply(
              '* $uid FETCH (UID $uid BODY[HEADER.FIELDS (FROM SUBJECT DATE)] '
              '{${header.length}}\r\n$header)\r\n',
            );
          }
        } else if (command.startsWith('UID FETCH')) {
          final uid = int.parse(command.split(' ')[2]);
          if (uids.contains(uid)) {
            const mail =
                'From: bank@example.test\r\nSubject: Receipt\r\n\r\nReceipt body';
            if (command.contains('RFC822.SIZE')) {
              reply('* $uid FETCH (UID $uid RFC822.SIZE ${mail.length})\r\n');
            } else if (command.contains('BODY.PEEK[]')) {
              reply(
                '* $uid FETCH (UID $uid BODY[] {${mail.length}}\r\n$mail)\r\n',
              );
            }
          }
        }
        reply('$tag OK done\r\n');
      },
    );
  }
}
