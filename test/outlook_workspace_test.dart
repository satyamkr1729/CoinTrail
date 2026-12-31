import 'dart:convert';
import 'dart:io';

import 'package:cointrail/inbox.dart';
import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/inbox_search.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mail_sync.dart';
import 'package:cointrail/mailbox.dart';
import 'package:cointrail/outlook.dart';
import 'package:cointrail/outlook_auth.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures/outlook_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late OutlookServer server;
  late _Fixture fixture;

  setUp(() async {
    server = OutlookServer();
    fixture = await _Fixture.create(server);
  });

  group('syncing', () {
    test('the first rule captures mail received since connecting', () async {
      server.receive('older');
      await fixture.connect();
      server
        ..receive('receipt')
        ..receive('newsletter', sender: 'news@example.org');
      await fixture.sync([]);
      expect(await fixture.pending, ['receipt', 'newsletter']);
      expect(await fixture.listed, ['newsletter', 'receipt', 'older']);
      expect(fixture.saved, isEmpty);

      expect(await fixture.requestsFor(() => fixture.sync([])), ['delta 3']);
      expect(await fixture.requestsFor(() => fixture.sync([_rule()])), [
        'delta 3',
        'mime receipt',
      ]);
      expect(await fixture.pending, isEmpty);
      expect(fixture.saved, {fixture.hash('receipt')});

      expect(await fixture.requestsFor(() => fixture.sync([_rule()])), [
        'delta 3',
      ]);
      expect(await fixture.pending, isEmpty);
    });

    test('a failed capture resumes without repeating its round', () async {
      await fixture.connect();
      final ids = [for (var index = 100; index <= 200; index++) 'mail-$index'];
      ids.forEach(server.receive);
      server.statuses['mime mail-200'] = 403;
      await expectLater(
        fixture.sync([_rule()]),
        throwsA(isA<OutlookException>()),
      );
      expect(await fixture.pending, ['mail-200']);
      expect(fixture.saved, hasLength(100));
      expect(await fixture.listed, ids.reversed);

      server.statuses.clear();
      expect(await fixture.requestsFor(() => fixture.sync([_rule()])), [
        'delta 101',
        'mime mail-200',
      ]);
      expect(await fixture.pending, isEmpty);
      expect(fixture.insertAttempts, 101);
    });

    test('one failed message stays pending while others are saved', () async {
      await fixture.connect();
      ['first', 'broken', 'last'].forEach(server.receive);
      server.statuses['mime broken'] = 400;

      final logs = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = previousDebugPrint);
      await fixture.sync([_rule()]);
      debugPrint = previousDebugPrint;

      expect(fixture.saved, {fixture.hash('first'), fixture.hash('last')});
      expect(await fixture.pending, ['broken']);
      final deferred = logs.singleWhere(
        (line) => line.startsWith('Cointrail ERROR outlook.messages_deferred'),
      );
      expect(deferred, contains('"messages":1'));
      expect(deferred, isNot(contains('broken')));

      await expectLater(
        fixture.open('broken'),
        throwsA(
          isA<OutlookException>().having(
            (error) => error.message,
            'message',
            'This email could not be downloaded. Try again.',
          ),
        ),
      );
      expect(await fixture.listed, ['last', 'broken', 'first']);
      await expectLater(fixture.scan(), throwsA(isA<OutlookException>()));

      server.statuses.clear();
      expect(await fixture.requestsFor(() => fixture.sync([_rule()])), [
        'delta 3',
        'mime broken',
      ]);
      expect(fixture.saved, hasLength(3));
      expect(await fixture.pending, isEmpty);
    });

    test('an expired delta keeps pending mail and finds missed mail', () async {
      server.receive('older', at: DateTime(2026, 5, 6));
      await fixture.connect();
      server.receive('captured');
      await fixture.sync([_rule()]);
      server
        ..receive('queued', at: DateTime(2026, 5, 7))
        ..receive('deleted');
      final cursor = (await fixture.cursor)!;
      await fixture.store.saveCursor(
        fixture.account.id,
        InboxCursor(
          token: server.checkpoint.token,
          boundary: cursor.boundary,
          pending: const ['queued', 'deleted'],
        ),
      );
      server
        ..remove('deleted')
        ..receive('missed')
        ..statuses['mime missed'] = 400
        ..expireDeltas();

      final requests = await fixture.requestsFor(() => fixture.sync([_rule()]));
      expect(requests.take(2), ['delta 4', 'delta start']);
      expect(requests, isNot(contains(contains('older'))));
      expect(await fixture.listed, ['missed', 'captured', 'queued', 'older']);
      expect(fixture.saved, {fixture.hash('captured'), fixture.hash('queued')});
      expect(await fixture.pending, ['missed']);

      server.statuses.clear();
      expect(await fixture.requestsFor(() => fixture.sync([_rule()])), [
        'delta 7',
        'mime missed',
      ]);
      expect(await fixture.pending, isEmpty);
      expect(fixture.insertAttempts, 3);
    });

    test('a rebuilt round without new mail saves its checkpoint', () async {
      await fixture.connect();
      server.expireDeltas();
      await fixture.sync([_rule()]);
      expect((await fixture.cursor)?.token, server.checkpoint.token);
      expect(await fixture.pending, isEmpty);
    });

    test('captures old mail moved back, but not old mail read', () async {
      final date = DateTime(2026, 5, 6);
      server
        ..receive('restored', at: date)
        ..receive('read', at: date)
        ..remove('restored');
      await fixture.connect();
      server.receive('captured');
      await fixture.sync([_rule()]);
      expect(fixture.saved, {fixture.hash('captured')});

      server.markRead('read');
      expect(await fixture.requestsFor(() => fixture.sync([_rule()])), [
        'delta 4',
      ]);

      server
        ..remove('captured')
        ..receive('restored', at: date);
      await fixture.sync([_rule()]);
      expect(fixture.saved, {
        fixture.hash('captured'),
        fixture.hash('restored'),
      });

      server.receive('captured', at: date);
      final requests = await fixture.requestsFor(() => fixture.sync([_rule()]));
      expect(requests, isNot(contains(startsWith('mime'))));
      expect(fixture.insertAttempts, 2);
      expect(await fixture.pending, isEmpty);
      expect(
        await fixture.listed,
        unorderedEquals(['captured', 'restored', 'read']),
      );
    });

    test('captures mail that the Inbox showed before the sync', () async {
      await fixture.connect();
      expect((await fixture.load())?.ids, isEmpty);
      expect(await fixture.listed, isNull);
      await fixture.sync([_rule()]);
      expect(await fixture.listed, isEmpty);

      // The clock was ahead during that sync, so new mail looks older.
      final cursor = (await fixture.cursor)!;
      await fixture.store.saveCursor(
        fixture.account.id,
        InboxCursor(
          token: cursor.token,
          boundary: DateTime.now().add(const Duration(days: 1)),
          pending: const [],
        ),
      );
      server
        ..receive('restored', at: DateTime(2026, 5, 6))
        ..receive('new');
      for (var refresh = 0; refresh < 2; refresh++) {
        expect((await fixture.load())?.ids, ['new', 'restored']);
      }
      expect(await fixture.listed, isEmpty);

      await fixture.sync([_rule()]);
      expect(fixture.saved, {fixture.hash('new'), fixture.hash('restored')});
      expect(await fixture.listed, ['new', 'restored']);
    });

    test('an interrupted sync loses nothing and duplicates nothing', () async {
      server.receive('old', at: DateTime(2026, 5, 6));
      await fixture.connect();
      await fixture.sync([_rule()]);
      final saved = <String>{};
      var interruption = 0;

      Future<void> interrupt(void Function() start, void Function() end) async {
        final id = 'restored-${++interruption}';
        server
          ..receive(id, at: DateTime(2026, 5, 6, interruption))
          ..markRead('old');
        start();
        await expectLater(fixture.sync([_rule()]), throwsA(isA<Exception>()));
        end();
        expect(await fixture.pending, [id]);

        await fixture.sync([_rule()]);
        saved.add(fixture.hash(id));
        expect(fixture.saved, saved);
        expect(fixture.insertAttempts, saved.length);
        expect(await fixture.pending, isEmpty);
        expect(await fixture.listed, [
          for (var index = interruption; index > 0; index--) 'restored-$index',
          'old',
        ]);
      }

      // Before the new index is saved.
      await interrupt(
        () => server.statuses['list'] = 403,
        server.statuses.clear,
      );
      // After the new index is saved, but before the new checkpoint.
      await interrupt(() {
        final token = server.checkpoint.token;
        fixture.failsWrite = (key, value) =>
            key.startsWith('cursor/') && value.contains(token);
      }, () => fixture.failsWrite = null);
      // After the new checkpoint is saved.
      await interrupt(
        () => server.statuses['mime restored-3'] = 403,
        server.statuses.clear,
      );
    });

    test('mail removed from the Inbox is not captured or listed', () async {
      await fixture.connect();
      ['kept', 'removed'].forEach(server.receive);
      await fixture.sync([]);
      expect((await fixture.open('removed'))?.body, 'Paid 50');

      server.remove('removed');
      await fixture.sync([]);
      expect(await fixture.pending, ['kept']);
      expect(await fixture.listed, ['kept']);
      expect(await fixture.open('removed'), isNull);
    });
  });

  test('a scan downloads only matches found by server search', () async {
    server
      ..receive('before', at: DateTime(2026, 5, 5, 23))
      ..receive('first', at: DateTime(2026, 5, 6))
      ..receive('other', sender: 'news@example.org', at: DateTime(2026, 5, 6))
      ..receive('last', at: DateTime(2026, 5, 7, 23))
      ..receive('after', at: DateTime(2026, 5, 8));
    await fixture.connect();
    late CaptureProgress progress;
    final requests = await fixture.requestsFor(() async {
      progress = await fixture.scan(
        start: DateTime(2026, 5, 6),
        end: DateTime(2026, 5, 7),
      );
    });
    expect(requests, ['search', 'sizes first last', 'mime first last']);
    expect(server.filters.single, contains(outlookBank));
    expect((progress.total, progress.saved), (2, 2));
    expect(await fixture.pending, isEmpty);

    expect(
      await fixture.requestsFor(() async => progress = await fixture.scan()),
      ['search', 'sizes before after', 'mime before after'],
    );
    expect((progress.saved, progress.duplicates), (2, 2));

    expect(
      await fixture.requestsFor(() async => progress = await fixture.scan()),
      ['search'],
    );
    expect(progress.duplicates, 4);
  });

  test('the Inbox pages, searches, and reopens mail from the cache', () async {
    for (var index = 1; index <= 25; index++) {
      server.receive('mail-$index', subject: 'Receipt $index');
    }
    await fixture.connect();
    await fixture.sync([]);
    final first = (await fixture.loader.loadCached(fixture.account))!;
    expect(first.ids, hasLength(25));
    expect(first.headers.first.subject, 'Receipt 25');

    Future<void> openSecondPage() async {
      final second = (await fixture.load(page: 1, from: first))!;
      expect(second.number, 1);
      expect(second.headers.map((header) => header.subject), [
        for (var index = 5; index >= 1; index--) 'Receipt $index',
      ]);
    }

    expect(await fixture.requestsFor(openSecondPage), [
      'headers mail-5 mail-4 mail-3 mail-2 mail-1',
    ]);
    expect(await fixture.requestsFor(openSecondPage), isEmpty);

    late InboxPage found;
    expect(
      await fixture.requestsFor(() async {
        found = (await fixture.load(
          query: const InboxSearch(subject: 'receipt 2'),
        ))!;
      }),
      ['search'],
    );
    expect(found.ids, [
      for (var index = 25; index >= 20; index--) 'mail-$index',
      'mail-2',
    ]);

    expect(await fixture.requestsFor(() => fixture.open('mail-3')), [
      'mime mail-3',
    ]);
    expect(await fixture.requestsFor(() => fixture.open('mail-3')), isEmpty);
  });

  group('connecting', () {
    test('saves the account and a checkpoint without listing mail', () async {
      server
        ..receive('older', at: DateTime(2026, 5, 6))
        ..receive('during', at: DateTime.now().add(const Duration(minutes: 1)));
      final stages = <String>[];
      fixture.account = (await fixture.workspace.authorizeOutlook(
        onProgress: stages.add,
      ))!;
      expect(server.requests, ['profile', 'delta start']);
      expect(stages, [
        'Connecting to Outlook…',
        'Reading your inbox…',
        'Saving mailbox…',
      ]);
      expect(
        fixture.rows.keys,
        unorderedEquals([
          'account/${fixture.account.id}',
          'cursor/${fixture.account.id}',
        ]),
      );
      expect((await fixture.cursor)?.token, server.checkpoint.token);
      expect(await fixture.pending, ['during']);
    });

    test('rejects a duplicate and a different account', () async {
      await fixture.connect();
      final rows = Map.of(fixture.rows);

      server.authorizationId = 'second-sign-in';
      await expectLater(
        fixture.workspace.authorizeOutlook(),
        throwsA(isA<FormatException>()),
      );
      expect(server.removedAuthorizations, ['second-sign-in']);

      // The rejected sign-in is the one the connected mailbox still uses.
      server.authorizationId = 'outlook-auth';
      await expectLater(
        fixture.workspace.authorizeOutlook(),
        throwsA(isA<FormatException>()),
      );
      expect(server.removedAuthorizations, ['second-sign-in']);

      server
        ..authorizationId = 'other-sign-in'
        ..graphId = 'other-graph-account';
      await expectLater(
        fixture.workspace.authorizeOutlook(reconnect: fixture.account),
        throwsA(isA<FormatException>()),
      );
      expect(server.removedAuthorizations, ['second-sign-in', 'other-sign-in']);
      expect(fixture.rows, rows);
    });

    test('a failure midway leaves no sign-in and no rows', () async {
      Future<void> connect(TypeMatcher<Exception> failure) async {
        server.removedAuthorizations.clear();
        await expectLater(fixture.connect(), throwsA(failure));
        expect(server.removedAuthorizations, ['outlook-auth']);
        expect(fixture.rows, isEmpty);
      }

      server.statuses['delta start'] = 403;
      await connect(isA<OutlookException>());
      server.statuses['delta start'] = 401;
      await connect(isA<OutlookAuthException>());
      server.statuses.clear();
      for (final key in ['cursor/', 'account/']) {
        fixture.failsWrite = (written, _) => written.startsWith(key);
        await connect(isA<PlatformException>());
      }
    });

    test('a reconnect keeps the cursor and its pending mail', () async {
      await fixture.connect();
      server.receive('receipt');
      await fixture.sync([]);
      final id = fixture.account.id;
      final cursor = fixture.rows['cursor/$id'];
      expect(await fixture.pending, ['receipt']);
      await fixture.store.setReconnectRequired(id);

      server.authorizationId = 'new-sign-in';
      final connected = await fixture.workspace.authorizeOutlook(
        reconnect: fixture.account,
      );
      expect(server.signInHints.last, server.email);
      expect(connected?.authorizationId, 'new-sign-in');
      expect(fixture.rows['cursor/$id'], cursor);
      expect(await fixture.store.reconnectRequired(id), isFalse);

      // A sync that was already queued still holds the previous account.
      await fixture.sync([_rule()]);
      expect(server.tokenRequests.last, 'new-sign-in');
      expect(fixture.saved, {fixture.hash('receipt')});
    });

    test('a reconnect cannot restore a disconnected mailbox', () async {
      await fixture.connect();
      await fixture.workspace.removeAccount(fixture.account);
      server.removedAuthorizations.clear();
      await expectLater(
        fixture.workspace.authorizeOutlook(reconnect: fixture.account),
        throwsA(isA<FormatException>()),
      );
      expect(fixture.rows, isEmpty);
      expect(server.removedAuthorizations, ['outlook-auth']);
    });

    test('a disconnect removes only the mailbox and its cache', () async {
      const other = MailboxAccount.outlook(
        id: 'other',
        username: 'other@outlook.com',
        authorizationId: 'other-sign-in',
      );
      await fixture.store.addAccount(other, null, server.checkpoint);
      await fixture.cache.saveIndex(other.id, 'outlook', ['receipt']);
      final others = Map.of(fixture.rows);

      await fixture.connect();
      server.receive('receipt');
      await fixture.sync([_rule()]);
      expect((await fixture.open('receipt'))?.body, 'Paid 50');
      await fixture.store.markMailboxSynced(fixture.account.id, DateTime.now());
      await fixture.store.setReconnectRequired(fixture.account.id);

      await fixture.workspace.removeAccount(fixture.account);
      await fixture.cache.disconnect(fixture.account.id);
      expect(fixture.rows, others);
      expect(fixture.saved, {fixture.hash('receipt')});
      expect(server.removedAuthorizations, ['outlook-auth']);
      expect(await fixture.listed, isNull);
      await expectLater(
        fixture.open('receipt'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('Android worker', () {
    test('syncs Outlook with the sign-in saved while it waited', () async {
      await fixture.connect();
      server.receive('receipt');
      await fixture.store.saveRule(_rule());
      fixture.onLock = () async {
        server.authorizationId = 'new-sign-in';
        await fixture.workspace.authorizeOutlook(reconnect: fixture.account);
        server.requests.clear();
      };

      expect(await fixture.runWorker(), {'retry': false, 'failures': isEmpty});
      expect(server.requests, ['delta 0', 'list', 'mime receipt']);
      expect(server.tokenRequests, everyElement('new-sign-in'));
      expect(fixture.saved, {fixture.hash('receipt')});
      expect(await fixture.listed, ['receipt']);
      expect(
        await fixture.store.lastMailboxSync(fixture.account.id),
        isNotNull,
      );
    });

    test('retries a mailbox that failed', () async {
      await fixture.connect();
      server.statuses['delta 0'] = 403;
      expect(await fixture.runWorker(), {
        'retry': true,
        'failures': ['Mail sync delayed for ${server.email}.'],
      });
      expect(await fixture.store.lastMailboxSync(fixture.account.id), isNull);
    });
  });
}

class _Fixture {
  _Fixture(this.server, this.directory) {
    workspace = MailWorkspace(store, outlookTransport: server.request);
    cache = InboxCache(store, shared: true);
    loader = InboxLoader(workspace, cache);
  }

  static Future<_Fixture> create(OutlookServer server) async {
    final directory = await Directory.systemTemp.createTemp(
      'cointrail-outlook-test',
    );
    final fixture = _Fixture(server, directory);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      fixture._storage,
    );
    messenger.setMockMethodCallHandler(AndroidMailSync.channel, fixture._sync);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(CointrailStore.channel, null);
      messenger.setMockMethodCallHandler(AndroidMailSync.channel, null);
      await directory.delete(recursive: true);
    });
    return fixture;
  }

  final OutlookServer server;
  final Directory directory;
  final store = const CointrailStore();
  final rows = <String, String>{};
  final saved = <String>{};
  late final MailWorkspace workspace;
  late final InboxCache cache;
  late final InboxLoader loader;
  late MailboxAccount account;
  Future<void> Function()? onLock;
  Map<Object?, Object?>? workerResult;
  int insertAttempts = 0;

  bool Function(String key, String value)? failsWrite;

  Future<InboxCursor?> get cursor => store.cursor(account.id);

  Future<List<String>?> get pending async => (await cursor)?.pending;

  Future<List<String>?> get listed async =>
      (await loader.loadCached(account))?.ids;

  String hash(String id) => outlookMessageHash(account.id, id);

  Future<void> connect() async =>
      account = (await workspace.authorizeOutlook())!;

  Future<List<String>> requestsFor(Future<void> Function() action) async {
    server.requests.clear();
    await action();
    return List.of(server.requests);
  }

  Future<void> sync(List<MailRule> rules) => workspace.syncAccount(
    account,
    rules,
    categorySettings: CategoryRuleSettings(),
    cache: cache,
  );

  Future<CaptureProgress> scan({DateTime? start, DateTime? end}) async {
    late CaptureProgress progress;
    await workspace.captureAccount(
      account,
      [_rule()],
      categorySettings: CategoryRuleSettings(),
      start: start ?? DateTime(2026),
      end: end ?? DateTime.now().add(const Duration(days: 1)),
      onProgress: (update) => progress = update,
    );
    return progress;
  }

  Future<InboxPage?> load({
    InboxSearch query = const InboxSearch(),
    int page = 0,
    InboxPage? from,
  }) => loader.load(
    account,
    query,
    page: page,
    ids: from?.ids ?? const [],
    generation: from?.generation,
    refresh: page == 0,
    isCurrent: () => true,
  );

  Future<MailMessage?> open(String id) async => (await loader.openMessage(
    account,
    OutlookSession.generationId,
    id,
  )).message;

  Future<Map<Object?, Object?>?> runWorker() async {
    await const AndroidMailSync().runWorker(outlookTransport: server.request);
    return workerResult;
  }

  Future<Object?> _sync(MethodCall call) async {
    switch (call.method) {
      case 'ready':
        return {'force': true, 'notifyTransactions': false};
      case 'acquireMailbox':
        await onLock?.call();
        return null;
      case 'releaseMailbox':
        return null;
      case 'finished':
        workerResult = call.arguments as Map<Object?, Object?>;
        return null;
    }
    throw MissingPluginException(call.method);
  }

  Future<Object?> _storage(MethodCall call) async {
    final args = (call.arguments as Map?) ?? const {};
    switch (call.method) {
      case 'listValues':
        return [
          for (final entry in rows.entries)
            if (entry.key.startsWith(args['prefix'] as String)) entry.value,
        ];
      case 'writeValue':
        final key = args['key'] as String;
        final value = args['value'] as String;
        if (failsWrite?.call(key, value) == true) {
          throw PlatformException(code: 'storage_error');
        }
        rows[key] = value;
        return null;
      case 'deleteValue':
        rows.remove(args['key']);
        return null;
      case 'existingTransactionHashes':
        return (args['hashes'] as List).where(saved.contains).toList();
      case 'insertTransaction':
        insertAttempts++;
        return saved.add(args['hash'] as String);
      case 'inboxCacheDirectory':
        return directory.path;
    }
    throw MissingPluginException(call.method);
  }
}

MailRule _rule() {
  final sample = MailMessage.parse(
    null,
    utf8.encode(
      'From: $outlookBank\r\nSubject: Payment confirmation\r\n\r\nPaid 50',
    ),
  );
  final amount = sample.body.indexOf('50');
  return MailRule.fromSample(
    name: 'Payment',
    direction: TransactionDirection.debit,
    sample: sample,
    marks: [TextMark(amount, amount + 2, RuleField.amount)],
  );
}
