import 'dart:convert';
import 'dart:io';

import 'package:cointrail/mailbox.dart';
import 'package:cointrail/outlook.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

const _messages = '/v1.0/me/mailFolders/inbox/messages';
const _delta = '$_messages/delta';
const _graph = 'https://graph.microsoft.com';
const _checkpoint =
    '$_graph$_delta'
    r'?$deltatoken=checkpoint';
const _next =
    '$_graph$_delta'
    r'?$deltatoken=next';

final _boundary = DateTime.utc(2024, 10, 10);
const _transit = Duration(seconds: 5);

void main() {
  group('list', () {
    const second =
        '$_graph$_messages'
        r'?$skiptoken=opaque%2Bpage';

    test('follows pages newest first without duplicates', () async {
      final api = _Graph((method, uri, headers, body) {
        expect(headers['Prefer'], 'IdType="ImmutableId"');
        if (uri.toString() == second) return _json(_listing(['b', 'c']));
        expect(uri.path, _messages);
        expect(uri.queryParameters, {
          r'$select': 'id',
          r'$orderby': 'receivedDateTime desc',
          r'$top': '1000',
        });
        return _json(_listing(['a', 'b'], next: second));
      });

      expect(await _open(api).list(), ['a', 'b', 'c']);
      expect(api.requests, hasLength(2));
    });

    test('stops once every requested ID is found', () async {
      final api = _Graph(
        (_, uri, _, _) => _json(
          uri.toString() == second
              ? _listing(['c'], next: '$second-3')
              : _listing(['a', 'b'], next: second),
        ),
      );
      final session = _open(api);

      expect(await session.list(until: {'b'}), ['a', 'b']);
      expect(api.requests, hasLength(1));
      expect(await session.list(until: {'a', 'c'}), ['a', 'b', 'c']);
      expect(api.requests, hasLength(3));
    });

    test('rejects a link to another host or path and a repeated one', () async {
      for (final (link, requests) in [
        ('https://unexpected.example$_messages?page=2', 1),
        ('http://graph.microsoft.com$_messages?page=2', 1),
        ('https://user@graph.microsoft.com$_messages?page=2', 1),
        ('$_graph/v1.0/me/contacts?page=2', 1),
        ('$_graph$_delta?page=2', 1),
        (second, 2),
      ]) {
        final api = _Graph((_, _, _, _) => _json(_listing(['a'], next: link)));

        await expectLater(
          _open(api).list(),
          throwsA(isA<OutlookException>()),
          reason: link,
        );
        expect(api.requests, hasLength(requests), reason: link);
      }
    });
  });

  group('search', () {
    test('without conditions lists the Inbox', () async {
      final api = _Graph((_, uri, _, _) {
        expect(uri.queryParameters.containsKey(r'$filter'), isFalse);
        return _json(_listing(['b', 'a']));
      });

      expect(await _open(api).search(const MailboxQuery()), ['b', 'a']);
    });

    test('sends every condition to Outlook and escapes quotes', () async {
      final api = _Graph((_, uri, _, _) => _json(_listing([])));
      final session = _open(api);
      final start = DateTime(2024, 10, 3);
      final end = DateTime(2024, 10, 4);
      final from = start.toUtc().toIso8601String();
      final until = DateTime(2024, 10, 5).toUtc().toIso8601String();

      for (final (query, filter) in [
        (
          MailboxQuery(
            senders: const {"O'Neil+pay@example.test", 'bank@example.test'},
            subject: "Bank's 5% & more",
            start: start,
            end: end,
          ),
          "(from/emailAddress/address eq 'o''neil+pay@example.test' or "
              "from/emailAddress/address eq 'bank@example.test') and "
              "contains(subject,'Bank''s 5% & more') and "
              'sentDateTime ge $from and sentDateTime lt $until',
        ),
        (MailboxQuery(start: start), 'sentDateTime ge $from'),
        (MailboxQuery(end: end), 'sentDateTime lt $until'),
      ]) {
        api.requests.clear();
        expect(await session.search(query), isEmpty);

        final uri = api.requests.single;
        expect(uri.queryParameters, {
          r'$select': 'id,from,subject,receivedDateTime,sentDateTime',
          r'$filter': filter,
          r'$top': '1000',
        });
        expect(uri.query, isNot(contains('+')));
      }
      expect(from, endsWith('Z'));
    });

    test('splits senders into groups and merges the results', () async {
      final sizes = <int>[];
      final api = _Graph((_, uri, _, _) {
        final senders = RegExp("eq '([^']+)'")
            .allMatches(uri.queryParameters[r'$filter']!)
            .map((match) => match[1]!)
            .toList();
        sizes.add(senders.length);
        return _json({
          'value': [
            for (final sender in senders)
              _summary(
                sender,
                sender: sender,
                day: int.parse(sender.split('@').first),
              ),
          ],
        });
      });
      final senders = {for (var day = 1; day <= 23; day++) '$day@example.test'};

      expect(
        await _open(api).search(MailboxQuery(senders: senders)),
        senders.toList().reversed,
      );
      expect(sizes, [10, 10, 3]);
    });

    test('verifies results and keeps their headers for the scan', () async {
      final midnight = DateTime(2024, 10, 3);
      final nextMidnight = DateTime(2024, 10, 4);
      const second = Duration(seconds: 1);
      const next =
          '$_graph$_messages'
          r'?$skiptoken=next';
      final api = _Graph(
        (_, uri, _, _) => _json(
          uri.toString() == next
              ? {
                  'value': [
                    _summary('last', sent: nextMidnight.subtract(second)),
                    _summary('after', sent: nextMidnight),
                    _summary('undated')..remove('sentDateTime'),
                  ],
                }
              : {
                  'value': [
                    _summary('before', sent: midnight.subtract(second)),
                    _summary('first', sent: midnight),
                    _summary('sender', sender: 'x@a.test', sent: midnight),
                    _summary('subject', subject: 'Other', sent: midnight),
                  ],
                  '@odata.nextLink': next,
                },
        ),
      );
      final session = _open(api);

      final ids = await session.search(
        MailboxQuery(
          senders: const {'BANK@example.test'},
          subject: 'RECEIPT',
          start: midnight,
          end: midnight,
          scan: true,
        ),
      );
      expect(ids, ['last', 'first']);
      expect(api.requests, hasLength(2));

      final headers = await session.headers(ids.reversed.toList());
      expect(headers.map((header) => header.id), ['first', 'last']);
      expect(headers.first.sender, 'bank@example.test');
      expect(headers.first.date, midnight.toUtc());
      expect(headers.first.date!.isUtc, isTrue);
      expect(headers.first.sentOffsetMinutes, isNull);
      expect(headers.first.receivedAt, midnight.add(_transit).toUtc());
      expect(api.requests, hasLength(2));
    });

    test('stops between requests when it is no longer current', () async {
      var current = true;
      final api = _Graph((_, _, _, _) {
        current = false;
        return _json(
          _listing(
            ['a'],
            next:
                '$_graph$_messages'
                r'?$skiptoken=next',
          ),
        );
      });
      final session = _open(api);
      final senders = {for (var i = 0; i < 11; i++) '$i@example.test'};

      for (final query in [
        const MailboxQuery(),
        MailboxQuery(senders: senders),
      ]) {
        current = true;
        api.requests.clear();
        expect(await session.search(query, isCurrent: () => current), isEmpty);
        expect(api.requests, hasLength(1));
        expect(await session.search(query, isCurrent: () => current), isEmpty);
        expect(api.requests, hasLength(1));
      }
    });
  });

  test('headers are read in batches and omit missing messages', () async {
    final sizes = <int>[];
    final api = _Graph((method, uri, headers, body) {
      if (method == 'GET') return _json(_summary(uri.pathSegments.last));
      sizes.add(_batchRequests(body).length);
      return _batch(body, (id, url) {
        expect(url.path, '/me/mailFolders/inbox/messages/$id');
        return id == 'id3'
            ? {'status': 404}
            : {'status': 200, 'body': _summary(id)};
      });
    });
    final session = _open(api);
    final ids = [for (var index = 0; index < 41; index++) 'id$index'];
    final found = [...ids]..remove('id3');

    expect((await session.headers(ids)).map((header) => header.id), found);
    expect(sizes, [20, 20]);
    expect(api.requests, hasLength(3));
    expect((await session.headers(found)).map((header) => header.id), found);
    expect(api.requests, hasLength(3));
  });

  group('changes', () {
    test('an idle sync is one request', () async {
      final started = DateTime.now().toUtc();
      final api = _Graph((method, uri, headers, body) {
        expect(uri.toString(), _checkpoint);
        expect(headers['Prefer'], contains('IdType="ImmutableId"'));
        return _json(_page([], _next));
      });

      final changes = await _open(api).changes(_cursor());

      expect(changes.inboxIds, isNull);
      expect(changes.updatedIds, isEmpty);
      expect(changes.removedIds, isEmpty);
      expect(changes.captureIds, isEmpty);
      expect(changes.reset, isFalse);
      expect(changes.checkpoint.token, _next);
      expect(changes.checkpoint.generation, 'outlook');
      expect(changes.checkpoint.boundary!.isBefore(started), isFalse);
      expect(changes.checkpoint.pending, isEmpty);
      expect(api.requests, hasLength(1));
    });

    test('merges pages and falls back to dates without known IDs', () async {
      const pageTwo =
          '$_graph$_delta'
          r'?$skiptoken=opaque%2Bencoded%2Ftoken';
      final api = _Graph((method, uri, headers, body) {
        if (uri.toString() == _checkpoint) {
          return _json({
            'value': [
              _summary('newest', day: 12),
              _summary('read-old', day: 2),
              _summary('restored-old', day: 3),
            ],
            '@odata.nextLink': pageTwo,
          });
        }
        expect(uri.toString(), pageTwo);
        return _json(
          _page([
            {'id': 'newest', 'subject': 'Corrected receipt'},
            {'id': 'partial', 'isRead': true},
            _summary('new', day: 11),
            {
              'id': 'removed',
              '@removed': {'reason': 'deleted'},
            },
          ], _next),
        );
      });
      final session = _open(api);

      final changes = await session.changes(_cursor());

      expect(changes.updatedIds, [
        'newest',
        'new',
        'restored-old',
        'read-old',
        'partial',
      ]);
      expect(changes.removedIds, {'removed'});
      expect(changes.captureIds, ['new', 'newest']);
      expect(changes.checkpoint.pending, ['new', 'newest']);
      final headers = await session.headers(['newest', 'read-old']);
      expect(headers.first.subject, 'Corrected receipt');
      expect(headers.first.receivedAt, _received(12));
      expect(api.requests, hasLength(2));
    });

    test('an incomplete update reads its header when needed', () async {
      final api = _Graph(
        (_, uri, _, _) => _json(
          uri.path == _delta
              ? _page([
                  {'id': 'partial', 'subject': 'receipt'},
                ], _next)
              : _summary('partial'),
        ),
      );
      final session = _open(api);
      await session.changes(_cursor());

      final header = (await session.headers(['partial'])).single;

      expect(header.sender, 'bank@example.test');
      expect(api.requests.last.path, '$_messages/partial');
    });

    test('allows an hour of clock difference at the boundary', () async {
      Map<String, dynamic> received(String id, Duration early) => {
        ..._summary(id),
        'receivedDateTime': _boundary.subtract(early).toIso8601String(),
      };
      final api = _Graph(
        (_, _, _, _) => _json(
          _page([
            received('within', const Duration(hours: 1)),
            received('beyond', const Duration(hours: 1, seconds: 1)),
          ], _next),
        ),
      );

      final changes = await _open(api).changes(_cursor());

      expect(changes.captureIds, ['within']);
    });

    test('captures unknown mail of any date but not known old mail', () async {
      final skewed = {
        ..._summary('skewed'),
        'receivedDateTime': _boundary
            .subtract(const Duration(minutes: 5))
            .toIso8601String(),
      };
      final api = _Graph(
        (_, _, _, _) => _json(
          _page([
            _summary('restored', day: 2),
            {..._summary('marked-read', day: 3), 'isRead': true},
            {...skewed, 'id': 'known-skewed'},
            skewed,
            _summary('new', day: 11),
            _summary('known-new', day: 12),
            {'id': 'partial-known', 'isRead': true},
            {'id': 'partial-unknown', 'isRead': true},
          ], _next),
        ),
      );

      final changes = await _open(api).changes(
        _cursor(),
        knownIds: {'marked-read', 'known-skewed', 'known-new', 'partial-known'},
      );

      expect(changes.captureIds, [
        'partial-unknown',
        'restored',
        'skewed',
        'new',
        'known-new',
      ]);
      expect(changes.updatedIds, hasLength(8));
    });

    test('captures mail again after it leaves and returns', () async {
      var present = false;
      final api = _Graph(
        (_, _, _, _) => _json(
          _page([
            present ? _summary('moved') : {'id': 'moved', '@removed': {}},
          ], _next),
        ),
      );
      final session = _open(api);
      final known = {'moved', 'other'};

      final left = await session.changes(_cursor(), knownIds: known);
      expect(left.captureIds, isEmpty);
      present = true;
      final returned = await session.changes(
        left.checkpoint,
        knownIds: known.difference(left.removedIds),
      );

      expect(returned.captureIds, ['moved']);
    });

    test('a rebuild uses known IDs when there are any', () async {
      for (final (known, captured) in [
        (null, ['new']),
        ({'old', 'gone'}, ['restored', 'new']),
      ]) {
        final api = _Graph(
          (_, uri, _, _) => uri.toString() == _checkpoint
              ? _error(410, 'resyncRequired')
              : _json(
                  _page([
                    _summary('old', day: 2),
                    _summary('restored', day: 3),
                    _summary('new', day: 11),
                  ], _next),
                ),
        );

        final changes = await _open(api).changes(_cursor(), knownIds: known);

        expect(changes.inboxIds, ['new', 'restored', 'old']);
        expect(changes.captureIds, captured);
      }
    });

    test('keeps pending mail first and drops removed mail', () async {
      final api = _Graph(
        (_, _, _, _) => _json(
          _page([
            _summary('new', day: 12),
            _summary('waiting', day: 11),
            {'id': 'gone', '@removed': {}},
          ], _next),
        ),
      );

      final changes = await _open(api)
          .changes(_cursor(pending: ['old', 'gone', 'waiting']));

      expect(changes.captureIds, ['old', 'waiting', 'new']);
    });

    test('resolves contradicting entries with one lookup', () async {
      final api = _Graph((method, uri, headers, body) {
        if (method == 'GET') {
          return _json(
            _page([
              {'id': 'a', '@removed': {}},
              _summary('a', day: 11),
              _summary('b', day: 12),
              {'id': 'b', '@removed': {}},
            ], _next),
          );
        }
        return _batch(
          body,
          (id, url) => id == 'a'
              ? {
                  'status': 200,
                  'body': _summary('a', day: 11, subject: 'Confirmed'),
                }
              : {'status': 404},
        );
      });
      final session = _open(api);

      final changes = await session.changes(_cursor(pending: ['a', 'b']));

      expect(changes.updatedIds, ['a']);
      expect(changes.removedIds, {'b'});
      expect(changes.captureIds, ['a']);
      expect((await session.headers(['a'])).single.subject, 'Confirmed');
      expect(api.requests, hasLength(2));
    });

    test('an expired link rebuilds from the complete Inbox', () async {
      for (final (status, code) in [
        (410, 'anything'),
        (400, 'syncStateNotFound'),
        (400, 'ResyncRequired'),
        (404, 'resyncrequired'),
      ]) {
        final api = _Graph((method, uri, headers, body) {
          if (uri.toString() == _checkpoint) return _error(status, code);
          expect(uri.path, _delta);
          expect(uri.queryParameters, {
            r'$select': 'id,from,subject,receivedDateTime,sentDateTime',
          });
          return _json(
            _page([
              _summary('old', day: 2),
              _summary('new', day: 11),
              _summary('waiting', day: 3),
            ], _next),
          );
        });

        final changes = await _open(api)
            .changes(_cursor(pending: ['gone', 'waiting']));

        expect(changes.reset, isTrue, reason: code);
        expect(changes.inboxIds, ['new', 'waiting', 'old']);
        expect(changes.updatedIds, isEmpty);
        expect(changes.removedIds, isEmpty);
        expect(changes.captureIds, ['waiting', 'new']);
        expect(changes.checkpointAfter!('0').pending, ['waiting', 'new']);
        expect(api.requests, hasLength(2));
      }
    });

    test('an expiry on a later page discards the pages before it', () async {
      const pageTwo =
          '$_graph$_delta'
          r'?$skiptoken=two';
      final api = _Graph((_, uri, _, _) {
        if (uri.toString() == _checkpoint) {
          return _json({
            'value': [_summary('stale', day: 11)],
            '@odata.nextLink': pageTwo,
          });
        }
        return uri.toString() == pageTwo
            ? _error(410, 'resyncRequired')
            : _json(_page([_summary('current')], _next));
      });

      final changes = await _open(api).changes(_cursor());

      expect(changes.inboxIds, ['current']);
      expect(changes.captureIds, isEmpty);
    });

    test('a second expiry in the same round fails', () async {
      final api = _Graph((_, _, _, _) => _error(410, 'resyncRequired'));

      await expectLater(
        _open(api).changes(_cursor()),
        throwsA(_outlookError(410)),
      );
      expect(api.requests, hasLength(2));
    });

    test('an unrelated bad request does not rebuild the Inbox', () async {
      final api = _Graph((_, _, _, _) => _error(400, 'BadRequest'));

      await expectLater(
        _open(api).changes(_cursor()),
        throwsA(_outlookError(400)),
      );
      expect(api.requests, hasLength(1));
    });

    test('rejects links to another host or path', () async {
      for (final link in [
        'https://unexpected.example$_delta?page=2',
        '$_graph$_messages?page=2',
      ]) {
        for (final field in ['@odata.nextLink', '@odata.deltaLink']) {
          final api = _Graph(
            (_, _, _, _) => _json({'value': <Object>[], field: link}),
          );
          await expectLater(
            _open(api).changes(_cursor()),
            throwsA(isA<OutlookException>()),
          );
          expect(api.requests, hasLength(1));
        }
        final api = _Graph((_, _, _, _) => fail('Must not send the token'));
        await expectLater(
          _open(api).changes(InboxCursor(token: link, boundary: _boundary)),
          throwsA(isA<OutlookException>()),
        );
      }
    });

    test('checkpoints keep failed and unprocessed mail pending', () async {
      final mailbox = _mailbox(
        [],
        part: (id) => id == 'b' || id == 'd'
            ? _failure(400)
            : _part(base64.encode(_mime('Paid $id'))),
      );
      final session = _open(
        _Graph(
          (method, uri, headers, body) => uri.path == _delta
              ? _json(
                  _page([
                    for (final (index, id) in ['a', 'b', 'c', 'd', 'e'].indexed)
                      _summary(id, day: 11 + index),
                  ], _next),
                )
              : mailbox.reply(method, uri, headers, body),
        ),
      );
      final changes = await session.changes(_cursor());
      final after = changes.checkpointAfter!;
      expect(after('c').pending, ['d', 'e']);

      await session.messages(changes.captureIds).drain<void>();

      expect(after('0').pending, ['a', 'b', 'c', 'd', 'e']);
      expect(after('a').pending, ['b', 'c', 'd', 'e']);
      expect(after('c').pending, ['b', 'd', 'e']);
      expect(after('e').pending, ['b', 'd']);
      expect(after('e').token, _next);
      expect(after('e').boundary, changes.checkpoint.boundary);
      expect(after('e').generation, 'outlook');
    });
  });

  group('initialCheckpoint', () {
    test('tracks the Inbox and keeps mail received meanwhile', () async {
      const pageTwo =
          '$_graph$_delta'
          r'?$skiptoken=two';
      final api = _Graph((_, uri, _, _) {
        if (uri.toString() == pageTwo) {
          return _json(_page([_summary('first', day: 11)], _next));
        }
        expect(uri.path, _delta);
        return _json({
          'value': [_summary('second', day: 12), _summary('old', day: 9)],
          '@odata.nextLink': pageTwo,
        });
      });

      final cursor = await _open(api).initialCheckpoint(_boundary);

      expect(cursor.token, _next);
      expect(cursor.generation, 'outlook');
      expect(cursor.boundary, _boundary);
      expect(cursor.pending, ['first', 'second']);
    });

    test('explains a missing Inbox', () async {
      final api = _Graph((_, _, _, _) => _error(404, 'MailboxNotEnabled'));

      await expectLater(
        _open(api).initialCheckpoint(_boundary),
        throwsA(
          isA<OutlookException>().having(
            (error) => error.message,
            'message',
            'This Microsoft account does not have an accessible Outlook Inbox.',
          ),
        ),
      );
    });
  });

  test('a single message uses one request', () async {
    final api = _Graph((method, uri, headers, body) {
      expect(method, 'GET');
      expect(
        uri.path,
        '$_messages/receipt/'
        r'$value',
      );
      expect(headers['Prefer'], contains('IdType="ImmutableId"'));
      return _raw(_mime('Paid 100'));
    });

    final result = await _open(api).messages(['receipt']).single;

    expect(result.message!.body, 'Paid 100');
    expect(result.message!.hash, outlookMessageHash('mailbox', 'receipt'));
    expect(api.requests, hasLength(1));
  });

  group('batched downloads', () {
    test('group by count and keep the requested order', () async {
      final log = <String>[];
      final session = _open(_mailbox(log));
      final ids = [for (var index = 0; index < 43; index++) 'id$index'];

      final results = await session.messages(ids).toList();

      expect(results.map((result) => result.id), ids);
      expect(results.map((result) => result.message!.body), [
        for (final id in ids) 'Paid $id',
      ]);
      expect(
        results.last.message!.hash,
        outlookMessageHash('mailbox', ids.last),
      );
      expect(log, [
        for (final window in [
          ids.sublist(0, 20),
          ids.sublist(20, 40),
          ids.sublist(40),
        ]) ...['sizes ${window.join(' ')}', 'mime ${window.join(' ')}'],
      ]);
    });

    test('group by size and send unknown sizes alone', () async {
      final log = <String>[];
      const mib = 1024 * 1024;
      final session = _open(
        _mailbox(
          log,
          size: (id) => switch (id) {
            'a' || 'b' => '${2 * mib}',
            'missing' => null,
            'invalid' => 'large',
            _ => '1000',
          },
        ),
      );

      final results = await session.messages([
        'a',
        'b',
        'c',
        'd',
        'missing',
        'invalid',
        'e',
        'f',
      ]).toList();

      expect(results.every((result) => result.message != null), isTrue);
      expect(log, [
        'sizes a b c d missing invalid e f',
        'mime a b',
        'mime c d',
        'direct missing',
        'direct invalid',
        'mime e f',
      ]);
    });

    test('ask for the size property and immutable IDs', () async {
      final bodies = <Map<String, dynamic>>[];
      final mailbox = _mailbox([]);
      final session = _open(
        _Graph((method, uri, headers, body) {
          bodies.add(jsonDecode(body!) as Map<String, dynamic>);
          return mailbox.reply(method, uri, headers, body);
        }),
      );

      await session.messages(['a', 'b']).drain<void>();

      final [sizes, mime] = [
        for (final body in bodies) (body['requests'] as List).first as Map,
      ];
      expect(
        Uri.decodeFull(sizes['url'] as String),
        '/me/mailFolders/inbox/messages/a'
        r'?$select=id&$expand=singleValueExtendedProperties'
        r"($filter=id eq 'Integer 0x0E08')",
      );
      expect(sizes['url'], isNot(contains('+')));
      expect(mime['url'], r'/me/mailFolders/inbox/messages/a/$value');
      for (final request in [sizes, mime]) {
        expect(request['headers'], {'Prefer': 'IdType="ImmutableId"'});
      }
    });

    test('accept URL-safe and unpadded base64', () async {
      final log = <String>[];
      final session = _open(
        _mailbox(
          log,
          part: (id) => _part(
            base64Url.encode(_mime('Paid ÿþ>>>???~~~')).replaceAll('=', ''),
          ),
        ),
      );

      final results = await session.messages(['a', 'b']).toList();

      expect(results.first.message!.body, 'Paid ÿþ>>>???~~~');
      expect(log, ['sizes a b', 'mime a b']);
    });

    test('repeat only throttled parts after the longest delay', () async {
      final log = <String>[];
      final waits = <Duration>[];
      final attempts = <String, int>{};
      final session = _open(
        _mailbox(
          log,
          part: (id) {
            final attempt = attempts[id] = (attempts[id] ?? 0) + 1;
            return switch (id) {
              'b' when attempt == 1 => _failure(429, retryAfter: '3'),
              'd' when attempt == 1 => _failure(503, retryAfter: '7'),
              'd' when attempt == 2 => _failure(429),
              _ => _part(base64.encode(_mime('Paid $id'))),
            };
          },
        ),
        wait: (delay) async => waits.add(delay),
      );

      final results = await session.messages(['a', 'b', 'c', 'd']).toList();

      expect(results.map((result) => result.message!.body), [
        'Paid a',
        'Paid b',
        'Paid c',
        'Paid d',
      ]);
      expect(log, ['sizes a b c d', 'mime a b c d', 'mime b d', 'mime d']);
      expect(waits, const [Duration(seconds: 7), Duration(seconds: 2)]);
      expect(session.failedIds, isEmpty);
    });

    test(
      'stop after the messages before a part that stays throttled',
      () async {
        final log = <String>[];
        final waits = <Duration>[];
        final session = _open(
          _mailbox(
            log,
            part: (id) => id == 'b'
                ? _failure(429)
                : _part(base64.encode(_mime('Paid $id'))),
          ),
          wait: (delay) async => waits.add(delay),
        );
        final seen = <String>[];

        await expectLater(
          session
              .messages(['a', 'b', 'c'])
              .forEach((item) => seen.add(item.id)),
          throwsA(_outlookError(429)),
        );

        expect(seen, ['a']);
        expect(waits.map((delay) => delay.inSeconds), [1, 2, 4, 8]);
        expect(log, [
          'sizes a b c',
          'mime a b c',
          for (var i = 0; i < 4; i++) 'mime b',
        ]);
        expect(session.failedIds, isEmpty);
      },
    );

    test('do not wait when a part asks for more than 30 seconds', () async {
      // An unretried 500 must not be recorded as a broken message.
      for (final status in [429, 500, 503]) {
        final log = <String>[];
        final seen = <String>[];
        final session = _open(
          _mailbox(
            log,
            part: (id) => id == 'b'
                ? _failure(status, retryAfter: '31')
                : _part(base64.encode(_mime('Paid $id'))),
          ),
          wait: (_) async => fail('Must not wait'),
        );

        await expectLater(
          session.messages(['a', 'b']).forEach((item) => seen.add(item.id)),
          throwsA(
            isA<OutlookException>().having(
              (error) => error.message,
              'message',
              'Outlook is busy. Try again later.',
            ),
          ),
        );
        expect(seen, ['a']);
        expect(log, ['sizes a b', 'mime a b']);
        expect(session.failedIds, isEmpty);
      }
    });

    test('renew the token once for rejected parts', () async {
      for (final renewable in [true, false]) {
        final log = <String>[];
        final tokens = <String?>[];
        var renewed = false;
        final session = _open(
          _mailbox(
            log,
            part: (id) => id == 'b' && !(renewed && renewable)
                ? _failure(401)
                : _part(base64.encode(_mime('Paid $id'))),
          ),
          getToken: ({rejectedToken}) async {
            tokens.add(rejectedToken);
            renewed = rejectedToken != null;
            return renewed ? 'renewed' : 'first';
          },
        );
        final seen = <String>[];
        final done = session
            .messages(['a', 'b', 'c'])
            .forEach((item) => seen.add(item.id));

        if (renewable) {
          await done;
          expect(seen, ['a', 'b', 'c']);
        } else {
          await expectLater(done, throwsA(isA<MailboxReconnectRequired>()));
          expect(seen, ['a']);
        }
        expect(tokens, [null, 'first']);
        expect(log, ['sizes a b c', 'mime a b c', 'mime b']);
        expect(session.failedIds, isEmpty);
      }
    });

    test('switch to direct requests after an unusable body', () async {
      for (final body in [
        {'content': 'object'},
        'not base64!',
        base64.encode(utf8.encode('{"error": "none"}')),
        base64.encode(utf8.encode(base64.encode(_mime('Twice encoded')))),
      ]) {
        final log = <String>[];
        final session = _open(
          _mailbox(
            log,
            part: (id) => id == 'b'
                ? _part(body)
                : _part(base64.encode(_mime('Paid $id'))),
          ),
        );
        final ids = [
          'a',
          'b',
          for (var index = 0; index < 20; index++) 'x$index',
        ];

        final logs = await _captureLogs(() async {
          final results = await session.messages(ids).toList();
          expect(results.map((result) => result.id), ids);
          expect(results.every((result) => result.message != null), isTrue);
        });
        await session.messages(['later', 'last']).drain<void>();

        expect(log, [
          'sizes ${ids.take(20).join(' ')}',
          'mime ${ids.take(20).join(' ')}',
          'direct b',
          'direct x18',
          'direct x19',
          'direct later',
          'direct last',
        ]);
        expect(
          logs.where((line) => line.contains('batch_downloads_disabled')),
          [startsWith('Cointrail INFO')],
        );
        expect(session.failedIds, isEmpty);
      }
    });

    test('switch to direct requests when a whole batch is rejected', () async {
      for (final rejectSizes in [true, false]) {
        final log = <String>[];
        final mailbox = _mailbox(log);
        final session = _open(
          _Graph((method, uri, headers, body) {
            final response = mailbox.reply(method, uri, headers, body);
            final reject = log.last.startsWith(rejectSizes ? 'sizes' : 'mime');
            return reject ? _error(400, 'BadRequest') : response;
          }),
        );

        final results = await session.messages(['a', 'b']).toList();

        expect(results.every((result) => result.message != null), isTrue);
        expect(log, [
          'sizes a b',
          if (!rejectSizes) 'mime a b',
          'direct a',
          'direct b',
        ]);
        expect(session.failedIds, isEmpty);
      }
    });

    test('do not blame messages when a whole batch keeps failing', () async {
      final log = <String>[];
      final mailbox = _mailbox(log);
      final session = _open(
        _Graph((method, uri, headers, body) {
          final response = mailbox.reply(method, uri, headers, body);
          return log.last.startsWith('mime') ? _error(500, 'any') : response;
        }),
      );

      await expectLater(
        session.messages(['a', 'b']).drain<void>(),
        throwsA(_outlookError(500)),
      );
      expect(log, hasLength(6));
      expect(session.failedIds, isEmpty);
    });

    test('one unavailable message does not stop the others', () async {
      for (final status in [502, 503, 504]) {
        final log = <String>[];
        final session = _open(
          _mailbox(
            log,
            part: (id) => id == 'b'
                ? _failure(status)
                : _part(base64.encode(_mime('Paid $id'))),
          ),
        );

        final results = await session.messages(['a', 'b', 'c']).toList();

        expect(results.map((result) => result.message != null), [
          true,
          false,
          true,
        ]);
        expect(session.failedIds, {'b'});
        expect(log, hasLength(6));
      }
    });

    test('an unavailable size does not stop the download', () async {
      final log = <String>[];
      final mailbox = _mailbox(log);
      final session = _open(
        _Graph((method, uri, headers, body) {
          final response = mailbox.reply(method, uri, headers, body);
          return log.last.startsWith('sizes')
              ? _batch(
                  body,
                  (id, _) => id == 'b'
                      ? _failure(503)
                      : _part({
                          'singleValueExtendedProperties': [
                            {'id': 'Integer 0xe08', 'value': '1000'},
                          ],
                        }),
                )
              : response;
        }),
      );

      final results = await session.messages(['a', 'b', 'c', 'd']).toList();

      expect(results.every((result) => result.message != null), isTrue);
      expect(log.skip(5), ['direct a', 'direct b', 'mime c d']);
    });

    test('stop when every message in a batch is unavailable', () async {
      final session = _open(_mailbox([], part: (_) => _failure(503)));

      await expectLater(
        session.messages(['a', 'b']).drain<void>(),
        throwsA(_outlookError(503)),
      );
      expect(session.failedIds, isEmpty);
    });

    test('split a response that is too large', () async {
      final log = <String>[];
      final mailbox = _mailbox(log);
      final session = _open(
        _Graph((method, uri, headers, body) {
          final response = mailbox.reply(method, uri, headers, body);
          return log.last == 'mime a b c d' || log.last == 'mime c d'
              ? (
                  status: 200,
                  body: Uint8List(24 * 1024 * 1024 + 1),
                  headers: const {},
                )
              : response;
        }),
      );

      final results = await session.messages(['a', 'b', 'c', 'd']).toList();

      expect(results.map((result) => result.message!.body), [
        'Paid a',
        'Paid b',
        'Paid c',
        'Paid d',
      ]);
      expect(log, [
        'sizes a b c d',
        'mime a b c d',
        'mime a b',
        'mime c d',
        'direct c',
        'direct d',
      ]);
    });

    test('check the decoded size instead of the estimate', () async {
      final log = <String>[];
      final oversized = Uint8List(10 * 1024 * 1024 + 1)..setAll(0, _mime(''));
      final session = _open(
        _mailbox(
          log,
          part: (id) =>
              _part(base64.encode(id == 'a' ? oversized : _mime('Paid $id'))),
        ),
      );

      final results = await session.messages(['a', 'b']).toList();

      expect(results.map((result) => result.tooLarge), [true, false]);
      expect(results.last.message!.body, 'Paid b');
      expect(log, ['sizes a b', 'mime a b']);
      expect(session.failedIds, isEmpty);
    });

    test('continue past messages that fail on their own', () async {
      final log = <String>[];
      final session = _open(
        _mailbox(
          log,
          part: (id) => switch (id) {
            'rejected' => _failure(400),
            'broken' => _failure(500),
            'gone' => _failure(404),
            'large' => _failure(413),
            _ => _part(base64.encode(_mime('Paid $id'))),
          },
        ),
      );
      const ids = ['a', 'rejected', 'broken', 'gone', 'large', 'b'];

      final logs = await _captureLogs(() async {
        final results = await session.messages(ids).toList();
        expect(results.map((r) => (r.id, r.message != null, r.tooLarge)), [
          ('a', true, false),
          ('rejected', false, false),
          ('broken', false, false),
          ('gone', false, false),
          ('large', false, true),
          ('b', true, false),
        ]);
      });

      expect(session.failedIds, {'rejected', 'broken'});
      expect(log.skip(2), [for (var i = 0; i < 4; i++) 'mime broken']);
      expect(logs.where((line) => line.contains(' ERROR ')), hasLength(2));
    });
  });

  test(
    'direct downloads keep order and record an unreadable message',
    () async {
      final api = _Graph((method, uri, headers, body) {
        if (method == 'POST') return _error(400, 'BadRequest');
        return switch (uri.pathSegments.reversed.skip(1).first) {
          'missing' => _json({}, status: 404),
          'oversized' => _raw(Uint8List(10 * 1024 * 1024 + 1)),
          'unreadable' => _raw(utf8.encode('<html></html>')),
          'broken' => _json({}, status: 500),
          _ => _raw(_mime('Receipt')),
        };
      });
      final session = _open(api);
      const ids = [
        'first',
        'missing',
        'oversized',
        'unreadable',
        'broken',
        'last',
      ];

      final results = await session.messages(ids).toList();

      expect(results.map((result) => result.id), ids);
      expect(results.map((result) => result.message != null), [
        true,
        false,
        false,
        false,
        false,
        true,
      ]);
      expect(results.where((result) => result.tooLarge).single.id, 'oversized');
      expect(session.failedIds, {'unreadable', 'broken'});
      expect(api.mostActive, 4);
    },
  );

  test('a mailbox-wide failure stops after the preceding messages', () async {
    for (final status in [401, 403, 429, 502, 503, 504]) {
      final log = <String>[];
      final seen = <String>[];
      final session = _open(
        _mailbox(
          log,
          size: (_) => null,
          direct: (id) =>
              id == 'b' ? _json({}, status: status) : _raw(_mime(id)),
        ),
      );

      await expectLater(
        session
            .messages(['a', 'b', 'c', 'd', 'e'])
            .forEach((item) => seen.add(item.id)),
        throwsA(
          status == 401
              ? isA<MailboxReconnectRequired>()
              : _outlookError(status),
        ),
      );
      expect(seen, ['a'], reason: '$status');
      expect(log, isNot(contains('direct e')));
      expect(session.failedIds, isEmpty);
    }
  });

  test('concurrent MIME requests refresh a rejected token once', () async {
    final tokenRequests = <String?>[];
    final api = _Graph((method, uri, headers, body) {
      if (method == 'POST') return _error(400, 'BadRequest');
      if (headers['authorization'] == 'Bearer first') {
        return _json({}, status: 401);
      }
      expect(headers['authorization'], 'Bearer refreshed');
      return _raw(_mime('Paid 100'));
    });
    final session = _open(
      api,
      getToken: ({rejectedToken}) async {
        tokenRequests.add(rejectedToken);
        return rejectedToken == null ? 'first' : 'refreshed';
      },
    );
    addTearDown(session.close);

    expect(await session.messages(['one', 'two']).toList(), hasLength(2));
    expect(tokenRequests, [null, 'first']);
    expect(api.requests, hasLength(5));
  });

  group('retries', () {
    Future<List<Duration>> waitsFor(String retryAfter) async {
      final waits = <Duration>[];
      var requests = 0;
      final session = _open(
        _Graph(
          (_, _, _, _) => requests++ == 0
              ? _json({}, status: 429, retryAfter: retryAfter)
              : _json(_page([], _next)),
        ),
        wait: (delay) async => waits.add(delay),
      );
      await session.changes(_cursor());
      return waits;
    }

    test('honour seconds and HTTP dates', () async {
      expect(await waitsFor('30'), const [Duration(seconds: 30)]);
      final date = HttpDate.format(
        DateTime.now().add(const Duration(seconds: 20)),
      );
      expect((await waitsFor(date)).single.inSeconds, inInclusiveRange(15, 20));
    });

    test('use the usual delay for unusable values', () async {
      for (final value in [
        'soon',
        '',
        '-5',
        '0',
        HttpDate.format(DateTime.utc(2020)),
      ]) {
        expect(await waitsFor(value), const [
          Duration(seconds: 1),
        ], reason: value);
      }
    });

    test('fail at once when the delay is over 30 seconds', () async {
      for (final value in [
        '31',
        '9223372036854775807',
        HttpDate.format(DateTime.now().add(const Duration(minutes: 5))),
      ]) {
        final api = _Graph(
          (_, _, _, _) => _json({}, status: 503, retryAfter: value),
        );
        final session = _open(api, wait: (_) async => fail('Must not wait'));

        await expectLater(
          session.changes(_cursor()),
          throwsA(
            isA<OutlookException>().having(
              (error) => error.message,
              'message',
              'Outlook is busy. Try again later.',
            ),
          ),
        );
        expect(api.requests, hasLength(1));
      }
    });

    test('repeat network errors a limited number of times', () async {
      for (final failures in [2, 5]) {
        final waits = <Duration>[];
        var requests = 0;
        final session = _open(
          _Graph(
            (_, _, _, _) => requests++ < failures
                ? throw const SocketException('offline')
                : _json(_page([], _next)),
          ),
          wait: (delay) async => waits.add(delay),
        );
        final logs = await _captureLogs(() async {
          final result = session.changes(_cursor());
          if (failures == 2) {
            await result;
          } else {
            await expectLater(result, throwsA(isA<OutlookException>()));
          }
        });

        expect(waits, hasLength(failures == 2 ? 2 : 4));
        expect(
          logs.where((line) => line.contains(' ERROR ')),
          hasLength(failures == 2 ? 0 : 1),
        );
        expect(
          logs.where((line) => line.contains('requests_recovered')),
          hasLength(failures == 2 ? 1 : 0),
        );
      }
    });
  });

  test('logs contain no tokens, URLs, IDs, or message content', () async {
    final attempts = <String, int>{};
    final mailbox = _mailbox(
      [],
      part: (id) {
        final attempt = attempts[id] = (attempts[id] ?? 0) + 1;
        return switch (id) {
          'private-throttled' when attempt == 1 => _failure(429),
          'private-broken' => _failure(400),
          'private-unusable' => _part('private-content'),
          _ => _part(base64.encode(_mime('private-content'))),
        };
      },
      direct: (_) => _raw(utf8.encode('private-content')),
    );
    final session = _open(
      _Graph((method, uri, headers, body) {
        if (uri.toString() == _checkpoint) return _error(410, 'private-code');
        final item = _summary('private-id', day: 11);
        return switch (uri.path) {
          _delta => _json(_page([item], _next)),
          _messages => _json({
            'value': [item],
          }),
          _ => mailbox.reply(method, uri, headers, body),
        };
      }),
      getToken: ({rejectedToken}) async => 'private-token',
    );

    final logs = await _captureLogs(() async {
      await session.changes(_cursor(pending: ['private-id']));
      await session.list();
      await session.messages([
        'private-id',
        'private-throttled',
        'private-broken',
        'private-unusable',
      ]).drain<void>();
      await session.search(
        MailboxQuery(
          senders: const {'bank@example.test'},
          subject: 'receipt',
          start: _boundary,
        ),
      );
    });

    expect(logs, isNotEmpty);
    for (final level in ['DEBUG', 'INFO', 'ERROR']) {
      expect(logs.where((line) => line.contains(' $level ')), isNotEmpty);
    }
    for (final secret in [
      'private-',
      'graph.microsoft.com',
      'bank@',
      'receipt',
      'Receipt',
      'sentDateTime',
    ]) {
      expect(logs.where((line) => line.contains(secret)), isEmpty);
    }
  });
}

OutlookSession _open(
  _Graph api, {
  Future<void> Function(Duration)? wait,
  OutlookAccessToken? getToken,
}) => OutlookSession.open(
  mailboxId: 'mailbox',
  getToken: getToken ?? ({rejectedToken}) async => 'token',
  transport: api.call,
  wait: wait ?? (_) async {},
);

InboxCursor _cursor({List<String>? pending}) =>
    InboxCursor(token: _checkpoint, boundary: _boundary, pending: pending);

DateTime _received(int day) => DateTime.utc(2024, 10, day, 20);

Map<String, dynamic> _summary(
  String id, {
  int day = 2,
  String sender = 'bank@example.test',
  String subject = 'receipt',
  DateTime? sent,
}) {
  final received = sent?.add(_transit) ?? _received(day);
  return {
    'id': id,
    'from': {
      'emailAddress': {'address': sender},
    },
    'subject': subject,
    'receivedDateTime': received.toUtc().toIso8601String(),
    'sentDateTime': received.subtract(_transit).toUtc().toIso8601String(),
  };
}

Map<String, dynamic> _listing(List<String> ids, {String? next}) => {
  'value': [
    for (final id in ids) {'id': id},
  ],
  '@odata.nextLink': ?next,
};

Map<String, dynamic> _page(List<Map<String, dynamic>> value, String link) => {
  'value': value,
  '@odata.deltaLink': link,
};

OutlookHttpResponse _json(
  Object body, {
  int status = 200,
  String? retryAfter,
}) => (
  status: status,
  body: utf8.encode(jsonEncode(body)),
  headers: {'content-type': 'application/json', 'retry-after': ?retryAfter},
);

OutlookHttpResponse _error(int status, String code) => _json({
  'error': {'code': code},
}, status: status);

Matcher _outlookError(int status) =>
    isA<OutlookException>().having((error) => error.status, 'status', status);

OutlookHttpResponse _raw(Uint8List body) =>
    (status: 200, body: body, headers: const {'content-type': 'text/plain'});

Uint8List _mime(String body) => utf8.encode(
  'From: Receipts <bank@example.test>\r\n'
  'Date: Thu, 03 Oct 2024 00:10:00 +0530\r\n'
  'Subject: Receipt\r\n'
  'Content-Type: text/plain; charset=utf-8\r\n\r\n$body',
);

Map<String, Object?> _part(Object body) => {'status': 200, 'body': body};

Map<String, Object?> _failure(int status, {String? retryAfter}) => {
  'status': status,
  'headers': {'Retry-After': ?retryAfter},
  'body': {
    'error': {'code': 'any'},
  },
};

/// Answers every batched request, in reverse because Graph does not promise to
/// keep their order.
OutlookHttpResponse _batch(
  String? body,
  Map<String, Object?> Function(String id, Uri url) part,
) => _json({
  'responses': [
    for (final request in _batchRequests(body).reversed)
      {'id': request.key, ...part(request.id, request.url)},
  ],
});

List<({String key, String id, Uri url})> _batchRequests(String? body) => [
  for (final request in (jsonDecode(body!) as Map)['requests'] as List)
    (
      key: request['id'] as String,
      id: Uri.parse(request['url'] as String).pathSegments[4],
      url: Uri.parse(request['url'] as String),
    ),
];

/// Serves message sizes and bodies, and adds each HTTP request to [log].
_Graph _mailbox(
  List<String> log, {
  String? Function(String id)? size,
  Map<String, Object?> Function(String id)? part,
  OutlookHttpResponse Function(String id)? direct,
}) => _Graph((method, uri, headers, body) {
  if (method == 'GET') {
    final id = uri.pathSegments.reversed.skip(1).first;
    log.add('direct $id');
    return direct?.call(id) ?? _raw(_mime('Paid $id'));
  }
  expect(uri.path, r'/v1.0/$batch');
  final requests = _batchRequests(body);
  expect(requests.length, lessThanOrEqualTo(20));
  final sizes = requests.first.url.hasQuery;
  log.add(
    '${sizes ? 'sizes' : 'mime'} '
    '${requests.map((request) => request.id).join(' ')}',
  );
  return _batch(body, (id, url) {
    if (!sizes) {
      return part?.call(id) ?? _part(base64.encode(_mime('Paid $id')));
    }
    final value = size == null ? '1000' : size(id);
    return _part({
      'id': id,
      if (value != null)
        'singleValueExtendedProperties': [
          {'id': 'Integer 0xe08', 'value': value},
        ],
    });
  });
});

Future<List<String>> _captureLogs(Future<void> Function() action) async {
  final logs = <String>[];
  final previousDebugPrint = debugPrint;
  debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
  try {
    await action();
  } finally {
    debugPrint = previousDebugPrint;
  }
  return logs;
}

class _Graph {
  _Graph(this.reply);

  final OutlookHttpResponse Function(String, Uri, Map<String, String>, String?)
  reply;
  final requests = <Uri>[];
  int _active = 0;
  int mostActive = 0;

  Future<OutlookHttpResponse> call(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required int maxBytes,
    String? body,
  }) async {
    requests.add(uri);
    // A batch must have the mailbox to itself.
    expect(_active, method == 'POST' ? 0 : lessThan(4));
    _active++;
    if (_active > mostActive) mostActive = _active;
    try {
      await Future<void>.delayed(Duration.zero);
      return reply(method, uri, headers, body);
    } finally {
      _active--;
    }
  }
}
