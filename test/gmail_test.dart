import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cointrail/gmail.dart';
import 'package:cointrail/gmail_auth.dart';
import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mailbox.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'collects Gmail inbox pages without trusting the estimated count',
    () async {
      final api = _GmailApi((uri, _) {
        expect(uri.path, '/gmail/v1/users/me/messages');
        expect(uri.queryParameters['labelIds'], 'INBOX');
        if (uri.queryParameters['pageToken'] == 'second') {
          return _ok(_listing(['b', 'c']));
        }
        return _ok({
          ..._listing(['a', 'b']),
          'nextPageToken': 'second',
        });
      });
      final session = api.open();
      addTearDown(session.close);

      expect(await session.list(), ['a', 'b', 'c']);
      expect(api.requests, hasLength(2));
    },
  );

  test('search sends every filter to Gmail and reads no headers', () async {
    final first = DateTime(2026, 1, 2);
    final last = DateTime(2026, 1, 31);
    int seconds(DateTime date) => date.millisecondsSinceEpoch ~/ 1000;
    final after = 'after:${seconds(first) - 1}';
    final before = 'before:${seconds(DateTime(2026, 2))}';
    for (final (query, expected) in [
      (
        MailboxQuery(
          senders: const {'Bank@example.org'},
          subject: 'payment "received"',
          start: first,
          end: last,
        ),
        '{from:bank@example.org} subject:("payment" "received") $after $before',
      ),
      (MailboxQuery(start: first, end: last), '$after $before'),
      (const MailboxQuery(subject: 'Receipt'), 'subject:("Receipt")'),
      (
        const MailboxQuery(senders: {"o'neil@example.org", 'b@example.org'}),
        '{from:"o\'neil@example.org" from:b@example.org}',
      ),
    ]) {
      final api = _GmailApi((_, _) => _ok(_listing(['b', 'a'])));
      final session = api.open();
      addTearDown(session.close);

      expect(await session.search(query), ['b', 'a']);
      expect(api.requests.single.queryParameters['q'], expected);
    }
  });

  test('combines at most 20 senders in one query', () async {
    final api = _GmailApi(
      (uri, _) => _ok(
        _listing([
          if (uri.queryParameters['q']!.contains('from:0@')) 'a' else 'b',
        ]),
      ),
    );
    final session = api.open();
    addTearDown(session.close);

    expect(
      await session.search(
        MailboxQuery(
          senders: {for (var index = 0; index < 21; index++) '$index@bank.org'},
        ),
      ),
      ['a', 'b'],
    );
    expect(api.requests, hasLength(2));
  });

  test('scans without reading headers or saving other senders', () async {
    final api = _GmailApi((uri, _) {
      final id = uri.pathSegments.last;
      if (id == 'messages') return _ok(_listing(['other', 'bank']));
      expect(uri.queryParameters['format'], 'raw');
      return _ok(
        _raw(
          id,
          sender: id == 'bank' ? 'bank@example.org' : 'x@example.org',
          body: 'Paid 50',
        ),
      );
    });
    final store = _CheckpointStore();
    final progress = <CaptureProgress>[];

    await _scan(api, store, onProgress: progress.add);

    expect(store.saved.single.sender, 'bank@example.org');
    expect(progress.last.total, 2);
    expect(progress.last.processed, 2);
    expect(progress.last.skipped, 1);
  });

  test('stops a cancelled scan and keeps what it saved', () async {
    final api = _GmailApi((uri, _) {
      final id = uri.pathSegments.last;
      return _ok(
        id == 'messages' ? _listing(['b', 'a']) : _raw(id, body: 'Paid 50'),
      );
    });
    final store = _CheckpointStore();
    final cancellation = CaptureCancellation();

    await expectLater(
      _scan(
        api,
        store,
        cancellation: cancellation,
        onProgress: (progress) {
          if (progress.processed == 1) cancellation.cancel();
        },
      ),
      throwsA(isA<CaptureCancelled>()),
    );
    expect(store.saved, hasLength(1));
  });

  test('treats a reply without content as no matching emails', () async {
    final api = _GmailApi((_, _) => (status: 204, json: const {}));
    final session = api.open();
    addTearDown(session.close);

    expect(
      await session.search(const MailboxQuery(senders: {'nobody@example.org'})),
      isEmpty,
    );
    expect(await session.list(), isEmpty);
    expect(api.requests, hasLength(2));
    await expectLater(session.profile(), throwsA(isA<GmailException>()));
  });

  test('rejects a successful reply that is not valid JSON', () async {
    final session = GmailSession.open(
      getToken: ({rejectedToken}) async => 'original',
      transport:
          (
            _,
            _, {
            required accessToken,
            required maxBytes,
            body,
            contentType,
          }) async => (
            status: 200,
            contentType: 'application/json',
            body: Uint8List(0),
          ),
    );
    addTearDown(session.close);

    await expectLater(session.list(), throwsA(isA<GmailException>()));
  });

  test(
    'batches raw bodies, preserves order, and only repeats rejected parts',
    () async {
      final api = _GmailApi((uri, token) {
        final id = uri.pathSegments.last;
        if (uri.queryParameters['format'] == 'metadata') {
          return _ok(_metadata(id));
        }
        expect(uri.queryParameters['format'], 'raw');
        if (id == 'gone') return (status: 404, json: const {});
        if (id == 'renew' && token == 'original') {
          return (status: 401, json: const {});
        }
        return _ok(_raw(id));
      });
      final refreshes = <String?>[];
      final session = api.open(refreshes);
      addTearDown(session.close);

      final results = await session.messages(['a', 'gone', 'renew']).toList();

      expect(api.batches, [3, 1]);
      expect(refreshes, [null, 'original']);
      expect(results.map((result) => result.id), ['a', 'gone', 'renew']);
      expect(results.map((result) => result.message?.body), [
        'Paid with message a',
        null,
        'Paid with message renew',
      ]);
      expect(results.every((result) => !result.tooLarge), isTrue);
    },
  );

  test(
    'checks the decoded message size even when no estimate is available',
    () async {
      final api = _GmailApi((uri, _) {
        expect(uri.queryParameters['format'], 'raw');
        return _ok(_raw('big', bytes: Uint8List(10 * 1024 * 1024 + 1)));
      });
      final session = api.open();
      addTearDown(session.close);

      expect(await session.messages(['big']).single, (
        id: 'big',
        message: null,
        tooLarge: true,
      ));
    },
  );

  test(
    'leaves failed batch parts retryable after earlier successful results',
    () async {
      final api = _GmailApi((uri, _) {
        final id = uri.pathSegments.last;
        if (uri.queryParameters['format'] == 'metadata') {
          return _ok(_metadata(id));
        }
        if (id == 'retry') return (status: 503, json: const {});
        return _ok(_raw(id));
      });
      final session = api.open();
      addTearDown(session.close);
      final results = StreamIterator(session.messages(['a', 'retry', 'c']));
      addTearDown(results.cancel);

      expect(await results.moveNext(), isTrue);
      expect(results.current.message?.body, 'Paid with message a');
      await expectLater(
        results.moveNext(),
        throwsA(
          isA<GmailException>().having((error) => error.status, 'status', 503),
        ),
      );
    },
  );

  test('loads successive history pages including inbox removals', () async {
    final api = _GmailApi((uri, _) {
      final id = uri.pathSegments.last;
      if (id == 'history') {
        expect(uri.queryParameters['startHistoryId'], 'original');
        expect(uri.queryParameters.containsKey('labelId'), isFalse);
        if (uri.queryParameters['pageToken'] == 'later') {
          return _ok({
            'historyId': 'terminal',
            'history': [
              {
                'labelsAdded': [
                  _event('moved-in', labels: ['INBOX']),
                ],
                'messagesDeleted': [_event('deleted')],
              },
            ],
          });
        }
        return _ok({
          'historyId': 'first',
          'nextPageToken': 'later',
          'history': [
            {
              'messagesAdded': [_event('new'), _event('outgoing')],
              'labelsRemoved': [
                _event('archived', labels: ['INBOX']),
              ],
            },
          ],
        });
      }
      if (id == 'deleted') return (status: 404, json: const {});
      return _ok(
        _metadata(
          id,
          inInbox: id == 'new' || id == 'moved-in',
          received: id == 'new'
              ? DateTime.utc(2026, 1, 2)
              : DateTime.utc(2026, 1, 1),
        ),
      );
    });
    final session = api.open();
    addTearDown(session.close);

    final changes = await session.changes(const InboxCursor(token: 'original'));

    expect(changes.updatedIds, ['new', 'moved-in']);
    expect(changes.captureIds, ['moved-in', 'new']);
    expect(changes.removedIds, {'outgoing', 'archived', 'deleted'});
    expect(changes.checkpoint.token, 'terminal');
    expect(changes.reset, isFalse);
  });

  test(
    'rebuilds expired history from a fresh anchor and last sync boundary',
    () async {
      final previous = DateTime.utc(2026, 1, 2, 12);
      final api = _GmailApi((uri, _) {
        final last = uri.pathSegments.last;
        switch (last) {
          case 'history':
            return (status: 404, json: const {});
          case 'profile':
            return _ok({
              'emailAddress': 'example@gmail.com',
              'historyId': 'anchor',
            });
          case 'messages':
            if (uri.queryParameters['q'] case final query?) {
              expect(
                query,
                'after:${previous.millisecondsSinceEpoch ~/ 1000 - 1}',
              );
            }
            return _ok(_listing(['new', 'old']));
          default:
            return _ok(
              _metadata(
                last,
                received: last == 'new'
                    ? previous.add(const Duration(days: 1))
                    : previous.subtract(const Duration(milliseconds: 1)),
              ),
            );
        }
      });
      final session = api.open();
      addTearDown(session.close);

      final changes = await session.changes(
        InboxCursor(token: 'expired', boundary: previous),
      );

      expect(changes.inboxIds, ['new', 'old']);
      expect(changes.captureIds, ['new']);
      expect(changes.checkpoint.token, 'anchor');
      expect(changes.reset, isTrue);
      expect(api.requests.take(3).map((uri) => uri.pathSegments.last), [
        'history',
        'profile',
        'messages',
      ]);
    },
  );
  test('repeats only the batch parts that hit a rate limit', () async {
    final attempts = <String, int>{};
    final api = _GmailApi((uri, _) {
      final id = uri.pathSegments.last;
      final attempt = attempts[id] = (attempts[id] ?? 0) + 1;
      if (id == 'limited' && attempt == 1) {
        return (status: 429, json: const {});
      }
      if (id == 'quota' && attempt <= 2) {
        return _quotaExceeded;
      }
      return _ok(_metadata(id));
    });
    final session = api.open();
    addTearDown(session.close);

    final headers = await session.headers(['a', 'limited', 'quota']);

    expect(headers.map((header) => header.id), ['a', 'limited', 'quota']);
    expect(api.batches, [3, 2, 1]);
    expect(api.waits, const [Duration(seconds: 1), Duration(seconds: 2)]);
  });

  test('stops after bounded retries and never retries other denials', () async {
    for (final (status, requests) in [(503, 7), (403, 1)]) {
      final api = _GmailApi((_, _) => (status: status, json: const {}));
      final session = api.open();
      addTearDown(session.close);

      await expectLater(
        session.list(),
        throwsA(
          isA<GmailException>().having(
            (error) => error.status,
            'status',
            status,
          ),
        ),
      );
      expect(api.requests, hasLength(requests));
      expect(api.waits, hasLength(requests - 1));
    }
  });

  test('explains when Gmail keeps reporting a rate limit', () async {
    final api = _GmailApi((_, _) => _quotaExceeded);
    final session = api.open();
    addTearDown(session.close);
    final rateLimited = throwsA(
      isA<GmailException>()
          .having((error) => error.status, 'status', 403)
          .having(
            (error) => error.message,
            'message',
            "Gmail's request limit was reached. Try again in a few minutes.",
          ),
    );

    await expectLater(session.list(), rateLimited);
    expect(api.waits, [
      for (final seconds in [1, 2, 4, 8, 16, 32]) Duration(seconds: seconds),
    ]);
    await expectLater(session.headers(['a', 'b']), rateLimited);
  });

  test('pauses once when headers use up the quota for a minute', () async {
    final ids = List.generate(350, (index) => '$index');
    var sent = 0;
    late final _GmailApi api;
    api = _GmailApi((uri, _) {
      expect(api.waits, hasLength(sent++ < 300 ? 0 : 1));
      return _ok(_metadata(uri.pathSegments.last));
    });
    final session = api.open();
    addTearDown(session.close);

    final headers = await session.headers(ids);

    expect(headers.map((header) => header.id), ids);
    expect(api.waits, const [Duration(minutes: 1)]);
  });

  test('counts failed batch parts toward the quota', () async {
    final ids = List.generate(60, (index) => '$index');
    final attempted = <String>{};
    final api = _GmailApi((uri, _) {
      final id = uri.pathSegments.last;
      return attempted.add(id) ? (status: 503, json: const {}) : _ok(_raw(id));
    });
    final session = api.open();
    addTearDown(session.close);

    final results = await session.messages(ids).toList();

    expect(results.map((result) => result.id), ids);
    expect(api.batches, List.filled(12, 10));
    // Five groups sent twice use up the quota for the first minute.
    expect(api.waits, [
      for (final seconds in [1, 1, 1, 1, 1, 55, 1]) Duration(seconds: seconds),
    ]);
  });

  test('spaces requests evenly during a scan', () async {
    final api = _GmailApi((uri, _) => _ok(_raw(uri.pathSegments.last)));
    final session = api.open(null, true);
    addTearDown(session.close);

    await session.messages(List.generate(30, (index) => '$index')).toList();

    expect(api.batches, [10, 10, 10]);
    expect(api.waits, List.filled(2, const Duration(milliseconds: 7200)));
  });

  test('shares the quota between sessions of one mailbox', () async {
    final api = _GmailApi((uri, _) => _ok(_metadata(uri.pathSegments.last)));
    final ids = List.generate(300, (index) => '$index');
    for (final waits in [0, 1]) {
      final session = api.open();
      await session.headers(ids);
      session.close();
      expect(api.waits, hasLength(waits));
    }
  });

  test('repeats a request after a dropped connection, up to a limit', () async {
    for (final (drops, succeeds) in [(3, true), (4, false)]) {
      final api = _GmailApi((uri, _) => _ok(_metadata(uri.pathSegments.last)))
        ..drops = drops;
      final session = api.open();
      addTearDown(session.close);

      final headers = session.headers(['a', 'b']);
      if (succeeds) {
        expect(await headers, hasLength(2));
      } else {
        await expectLater(headers, throwsA(isA<GmailException>()));
      }
      expect(api.waits, const [
        Duration(seconds: 1),
        Duration(seconds: 2),
        Duration(seconds: 4),
      ]);
    }
  });

  test('requires reconnect when a renewed token is also rejected', () async {
    final api = _GmailApi((_, _) => (status: 401, json: const {}));
    final session = api.open();
    addTearDown(session.close);

    await expectLater(session.list(), throwsA(isA<MailboxReconnectRequired>()));
    expect(api.requests, hasLength(2));
  });

  test('moves the checkpoint only after a complete sync with rules', () async {
    var failDownload = true;
    final starts = <String?>[];
    final api = _GmailApi((uri, _) {
      switch (uri.pathSegments.last) {
        case 'history':
          starts.add(uri.queryParameters['startHistoryId']);
          return _ok({
            'historyId': 'latest',
            'history': [
              {
                'messagesAdded': [_event('new')],
              },
            ],
          });
        case 'messages':
          return _ok(_listing(['new']));
      }
      if (uri.queryParameters['format'] == 'metadata') {
        return _ok(_metadata('new'));
      }
      return failDownload ? (status: 400, json: const {}) : _ok(_raw('new'));
    });
    final store = _CheckpointStore();
    final cache = InboxCache(store);
    final sync = _mailboxSync(api, store, cache);

    await sync([]);
    expect((await cache.index('mailbox'))?.ids, ['new']);
    expect(store.current.token, 'connected');

    final rule = _rule();
    await expectLater(sync([rule]), throwsA(isA<GmailException>()));
    expect(store.current.token, 'connected');

    failDownload = false;
    await sync([rule]);
    expect(store.current.token, 'latest');
    expect(starts, ['connected', 'connected', 'connected']);
  });

  group('inbox order after a sync', () {
    test('reads every page when there is no saved order', () async {
      final result = await _syncInbox(
        pages: [
          ['a', 'b'],
          ['c', 'd'],
          ['e'],
        ],
      );

      expect(result.ids, ['a', 'b', 'c', 'd', 'e']);
      expect(result.listRequests, 3);
    });

    test('puts one new email on top after reading one page', () async {
      final result = await _syncInbox(
        saved: ['a', 'b', 'c', 'd'],
        pages: [
          ['new', 'a'],
          ['b', 'c'],
          ['d'],
        ],
        history: {
          'messagesAdded': [_event('new')],
        },
      );

      expect(result.ids, ['new', 'a', 'b', 'c', 'd']);
      expect(result.listRequests, 1);
    });

    test('stops at the page that completes several new emails', () async {
      final result = await _syncInbox(
        saved: ['a', 'b', 'c', 'd'],
        pages: [
          ['new-3', 'new-2'],
          ['new-1', 'a'],
          ['b', 'c'],
          ['d'],
        ],
        history: {
          'messagesAdded': [_event('new-1'), _event('new-2'), _event('new-3')],
        },
      );

      expect(result.ids, ['new-3', 'new-2', 'new-1', 'a', 'b', 'c', 'd']);
      expect(result.listRequests, 2);
    });

    test('places an older email moved back where Gmail lists it', () async {
      final result = await _syncInbox(
        saved: ['a', 'b', 'c', 'd', 'e'],
        pages: [
          ['a', 'b'],
          ['c', 'moved'],
          ['d', 'e'],
        ],
        history: {
          'labelsAdded': [
            _event('moved', labels: ['INBOX']),
          ],
        },
      );

      expect(result.ids, ['a', 'b', 'c', 'moved', 'd', 'e']);
      expect(result.listRequests, 2);
    });

    test('uses the complete listing when a new email is not in it', () async {
      final result = await _syncInbox(
        saved: ['a', 'stale', 'b', 'c', 'd', 'e'],
        pages: [
          ['a', 'b'],
          ['c', 'd'],
          ['e'],
        ],
        history: {
          'messagesAdded': [_event('unlisted')],
        },
      );

      expect(result.ids, ['a', 'b', 'c', 'd', 'e']);
      expect(result.listRequests, 3);
    });

    test(
      'keeps the saved order without listing when nothing changed',
      () async {
        final result = await _syncInbox(
          saved: ['a', 'b', 'c'],
          pages: [
            ['c', 'b'],
            ['a'],
          ],
        );

        expect(result.ids, ['a', 'b', 'c']);
        expect(result.listRequests, 0);
      },
    );
  });

  test('a rejected new sign-in clears its token before failing', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(GmailAuth.channel, (call) async {
      calls.add(call);
      return call.method == 'authorize' ? {'accessToken': 'stale'} : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(GmailAuth.channel, null),
    );
    final api = _GmailApi((_, _) => (status: 401, json: const {}));
    final workspace = MailWorkspace(
      _CheckpointStore(),
      gmailTransport: api.request,
    );

    await expectLater(
      workspace.authorizeGmail(),
      throwsA(isA<GmailAuthException>()),
    );
    expect(calls.map((call) => call.method), [
      'authorize',
      'discardAuthorization',
    ]);
    expect(calls.last.arguments, {'rejectedToken': 'stale'});
  });

  test('explains when Gmail permission is declined', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      GmailAuth.channel,
      (_) async => throw PlatformException(code: 'permission_declined'),
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(GmailAuth.channel, null),
    );

    await expectLater(
      const GmailAuth().authorize(),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('not allowed'),
        ),
      ),
    );
  });
}

class _CheckpointStore extends CointrailStore {
  InboxCursor current = const InboxCursor(token: 'connected');
  final saved = <SavedTransaction>[];
  String? _headers;

  @override
  Future<bool> saveTransaction(SavedTransaction transaction) async {
    saved.add(transaction);
    return true;
  }

  @override
  Future<InboxCursor?> cursor(String id) async => current;

  @override
  Future<void> saveCursor(String id, InboxCursor cursor) async =>
      current = cursor;

  @override
  Future<String?> inboxHeaders(String accountId) async => _headers;

  @override
  Future<void> saveInboxHeaders(String accountId, String value) async =>
      _headers = value;

  @override
  Future<void> deleteInboxHeaders(String accountId) async => _headers = null;

  @override
  Future<String?> inboxCacheDirectory() async => null;
}

const _mailbox = MailboxAccount.gmail(
  id: 'mailbox',
  username: 'me@example.org',
);

MailWorkspace _workspace(_GmailApi api, CointrailStore store) {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    GmailAuth.channel,
    (_) async => 'original',
  );
  addTearDown(
    () => messenger.setMockMethodCallHandler(GmailAuth.channel, null),
  );
  return MailWorkspace(store, gmailTransport: api.request);
}

Future<void> _scan(
  _GmailApi api,
  CointrailStore store, {
  required void Function(CaptureProgress) onProgress,
  CaptureCancellation? cancellation,
}) => _workspace(api, store).captureAccount(
  _mailbox,
  [_rule()],
  categorySettings: CategoryRuleSettings(),
  start: DateTime(2026, 1, 2),
  end: DateTime(2026, 1, 31),
  onProgress: onProgress,
  cancellation: cancellation,
);

Future<void> Function(List<MailRule> rules) _mailboxSync(
  _GmailApi api,
  CointrailStore store,
  InboxCache cache,
) {
  final workspace = _workspace(api, store);
  return (rules) => workspace.syncAccount(
    _mailbox,
    rules,
    categorySettings: CategoryRuleSettings(),
    cache: cache,
  );
}

/// Syncs once against an inbox listed as [pages], starting from the [saved]
/// order when there is one.
Future<({List<String>? ids, int listRequests})> _syncInbox({
  required List<List<String>> pages,
  List<String>? saved,
  Map<String, Object?> history = const {},
}) async {
  final api = _GmailApi((uri, _) {
    final last = uri.pathSegments.last;
    switch (last) {
      case 'history':
        return _ok({
          'historyId': 'latest',
          'history': [history],
        });
      case 'messages':
        final page = int.parse(uri.queryParameters['pageToken'] ?? '0');
        return _ok({
          ..._listing(pages[page]),
          if (page + 1 < pages.length) 'nextPageToken': '${page + 1}',
        });
      default:
        return _ok(_metadata(last));
    }
  });
  final store = _CheckpointStore();
  final cache = InboxCache(store);
  if (saved != null) await cache.saveIndex('mailbox', 'gmail', saved);

  await _mailboxSync(api, store, cache)([]);

  return (
    ids: (await cache.index('mailbox'))?.ids,
    listRequests: api.requests
        .where((uri) => uri.pathSegments.last == 'messages')
        .length,
  );
}

MailRule _rule() {
  final sample = MailMessage.parse(
    null,
    utf8.encode(
      'From: bank@example.org\r\nSubject: Payment confirmation\r\n\r\nPaid 50',
    ),
  );
  final start = sample.body.indexOf('50');
  return MailRule.fromSample(
    name: 'Payment',
    direction: TransactionDirection.debit,
    sample: sample,
    marks: [TextMark(start, start + 2, RuleField.amount)],
  );
}

typedef _Reply = ({int status, Map<String, Object?> json});

_Reply _ok(Map<String, Object?> json) => (status: 200, json: json);

const _Reply _quotaExceeded = (
  status: 403,
  json: {
    'error': {
      'errors': [
        {'reason': 'userRateLimitExceeded'},
      ],
    },
  },
);

Map<String, Object?> _listing(List<String> ids) => {
  'messages': [
    for (final id in ids) {'id': id},
  ],
  'resultSizeEstimate': 99,
};

Map<String, Object?> _event(String id, {List<String>? labels}) => {
  'message': {'id': id},
  'labelIds': ?labels,
};

Map<String, Object?> _metadata(
  String id, {
  bool inInbox = true,
  DateTime? received,
  String sender = 'bank@example.org',
  String date = '2 Jan 2026 09:00:00 +0530',
}) => {
  'id': id,
  'labelIds': [if (inInbox) 'INBOX'],
  'internalDate':
      '${(received ?? DateTime.utc(2026, 6, 2)).millisecondsSinceEpoch}',
  'sizeEstimate': 128,
  'payload': {
    'headers': [
      {'name': 'From', 'value': sender},
      {'name': 'Subject', 'value': 'Payment confirmation'},
      {'name': 'Date', 'value': date},
    ],
  },
};

Map<String, Object?> _raw(
  String id, {
  Uint8List? bytes,
  String sender = 'bank@example.org',
  String? body,
}) => {
  'id': id,
  'labelIds': ['INBOX'],
  'raw': base64Url.encode(
    bytes ??
        utf8.encode(
          'From: $sender\r\nSubject: Payment confirmation\r\n\r\n'
          '${body ?? 'Paid with message $id'}',
        ),
  ),
};

class _GmailApi {
  _GmailApi(this.respond);

  final _Reply Function(Uri uri, String token) respond;
  final requests = <Uri>[];
  final batches = <int>[];
  final waits = <Duration>[];
  var drops = 0;
  var _elapsed = Duration.zero;
  late final _quota = GmailQuota(elapsed: () => _elapsed);

  GmailSession open([List<String?>? tokens, bool spreadRequests = false]) =>
      GmailSession.open(
        getToken: ({rejectedToken}) async {
          tokens?.add(rejectedToken);
          return rejectedToken == null ? 'original' : 'renewed';
        },
        transport: request,
        wait: (delay) async {
          waits.add(delay);
          _elapsed += delay;
        },
        quota: _quota,
        spreadRequests: spreadRequests,
      );

  Future<GmailHttpResponse> request(
    String method,
    Uri uri, {
    required String accessToken,
    required int maxBytes,
    String? body,
    String? contentType,
  }) async {
    requests.add(uri);
    if (drops > 0) {
      drops--;
      throw const SocketException('Connection dropped');
    }
    if (method == 'GET') {
      final response = respond(uri, accessToken);
      return (
        status: response.status,
        contentType: 'application/json',
        body: response.status == 204
            ? Uint8List(0)
            : Uint8List.fromList(utf8.encode(jsonEncode(response.json))),
      );
    }
    expect(method, 'POST');
    expect(uri.path, '/batch/gmail/v1');
    expect(contentType, startsWith('multipart/mixed; boundary='));
    final paths = RegExp(r'GET (/[^\r\n]+) HTTP/1\.1\r\n')
        .allMatches(body!)
        .map((match) => Uri.parse(match[1]!))
        .toList();
    batches.add(paths.length);
    final result = StringBuffer();
    // Reverse provider responses to exercise Content-ID matching explicitly.
    for (var index = paths.length - 1; index >= 0; index--) {
      final response = respond(paths[index], accessToken);
      result
        ..write('--reply\r\nContent-Type: application/http\r\n')
        ..write('Content-ID: <response-$index>\r\n\r\n')
        ..write('HTTP/1.1 ${response.status} Example\r\n')
        ..write('Content-Type: application/json\r\n\r\n')
        ..write(jsonEncode(response.json))
        ..write('\r\n');
    }
    result.write('--reply--\r\n');
    return (
      status: 200,
      contentType: 'multipart/mixed; boundary="reply"',
      body: Uint8List.fromList(utf8.encode(result.toString())),
    );
  }
}
