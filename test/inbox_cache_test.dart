import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'shared readers see committed pages and invalidate old UID generations',
    () async {
      final store = _CacheStore();
      final reader = InboxCache(store, shared: true);
      final worker = InboxCache(store, shared: true);

      await worker.saveHeaders('mailbox', '1', [_header('3'), _header('2')]);
      expect(await reader.indexedPage('mailbox', 0, 20), isNull);

      await worker.saveIndex('mailbox', '1', ['3', '2']);
      final initial = await reader.indexedPage('mailbox', 0, 20);
      expect(initial?.ids, ['3', '2']);
      expect(initial?.headers.map((header) => header.id), ['3', '2']);

      await worker.saveHeaders('mailbox', '1', [_header('4')]);
      expect((await reader.indexedPage('mailbox', 0, 20))?.ids, ['3', '2']);
      await worker.saveIndex('mailbox', '1', ['4', '3', '2']);
      await reader.remove('mailbox', '1', ['3']);
      expect((await worker.indexedPage('mailbox', 0, 20))?.ids, ['4', '2']);

      await worker.validate('mailbox', '2');
      expect(await reader.indexedPage('mailbox', 0, 20), isNull);
      await worker.saveIndex('mailbox', '2', []);
      final empty = await reader.indexedPage('mailbox', 0, 20);
      expect(empty?.generation, '2');
      expect(empty?.headers, isEmpty);
    },
  );

  test('an expired index remains available as a sync baseline', () async {
    final store = _CacheStore();
    var now = DateTime.utc(2026, 12, 27);
    final cache = InboxCache(store, shared: true, now: () => now);
    await cache.saveHeaders('mailbox', '1', [_header('3')]);
    await cache.saveIndex('mailbox', '1', ['3']);
    now = now.add(const Duration(days: 7));

    expect(await cache.indexedPage('mailbox', 0, 20), isNull);
    expect(await cache.index('mailbox'), isNull);
    expect((await cache.index('mailbox', allowExpired: true))?.ids, ['3']);
  });

  test('keeps the newest headers within the count and byte limits', () async {
    final store = _CacheStore();
    final cache = InboxCache(store);
    final ids = List.generate(1001, (index) => (index + 1).toString());

    await cache.saveHeaders('mailbox', '1', [
      for (final id in ids) _header(id),
    ]);

    final capped = await cache.headers('mailbox', '1', ids);
    expect(capped, hasLength(1000));
    expect(capped.containsKey('1'), isFalse);

    final largeSubject = 'large subject ' * 700;
    final largeIds = List.generate(100, (index) => (index + 1002).toString());
    await cache.saveHeaders('mailbox', '1', [
      for (final id in largeIds) _header(id, subject: largeSubject),
    ]);

    final persisted = store.rows['mailbox']!;
    expect(utf8.encode(persisted).length, lessThanOrEqualTo(512 * 1024));
    final restarted = InboxCache(store);
    final largeCached = await restarted.headers('mailbox', '1', largeIds);
    expect(largeCached, isNotEmpty);
    expect(largeCached.length, lessThan(largeIds.length));
    expect(largeCached[largeIds.last]?.subject, largeSubject);
    expect(largeCached.containsKey(largeIds.first), isFalse);
  });

  test('enforces the body budget across mailboxes', () async {
    final directory = await Directory.systemTemp.createTemp('cointrail-cache');
    addTearDown(() => directory.delete(recursive: true));
    final store = _CacheStore(directory: directory.path);
    final now = DateTime.utc(2026, 12, 27);
    final cache = InboxCache(store, now: () => now);

    Future<File> body(String mailbox, int uid, int daysAgo) async {
      final name = base64Url.encode(utf8.encode(jsonEncode(['1', '$uid'])));
      final file = File('${directory.path}/providers/$mailbox/$name.json');
      await file.parent.create(recursive: true);
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(40 * 1024 * 1024);
      await handle.close();
      await file.setLastModified(now.subtract(Duration(days: daysAgo)));
      return file;
    }

    final oldest = await body('first', 1, 3);
    final middle = await body('second', 2, 2);
    final newest = await body('second', 3, 1);
    await cache.maintain([]);

    expect(await oldest.exists(), isFalse);
    expect(await middle.exists(), isTrue);
    expect(await newest.exists(), isTrue);
  });

  test('ignores messages cached with text from an older converter', () async {
    final directory = await Directory.systemTemp.createTemp('cointrail-cache');
    addTearDown(() => directory.delete(recursive: true));
    final cache = InboxCache(_CacheStore(directory: directory.path));
    final message = MailMessage(
      header: _header('3'),
      body: 'Amount: 500',
      hash: 'hash',
    );
    await cache.saveHeaders('mailbox', '1', [message.header]);
    await cache.saveMessage('mailbox', '1', message);
    expect((await cache.message('mailbox', '1', '3'))?.body, message.body);

    final file = await directory
        .list(recursive: true)
        .where((entry) => entry.path.endsWith('.json'))
        .cast<File>()
        .single;
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    for (final format in [null, 2]) {
      await file.writeAsString(
        jsonEncode({...json, 'format': format, 'body': 'Amount:\n \n500'}),
      );
      expect(await cache.message('mailbox', '1', '3'), isNull);
    }
    expect(await cache.headers('mailbox', '1', ['3']), contains('3'));

    await cache.saveMessage('mailbox', '1', message);
    expect((await cache.message('mailbox', '1', '3'))?.body, message.body);
  });

  test('cache reads continue while a cleanup write is delayed', () async {
    final started = Completer<void>();
    final resume = Completer<void>();
    final store = _CacheStore(
      beforeDelete: (id) async {
        if (id != 'expired') return;
        started.complete();
        await resume.future;
      },
    );
    var now = DateTime.utc(2026, 12, 20);
    final cache = InboxCache(store, now: () => now);

    await cache.saveHeaders('expired', '1', [_header('1')]);
    now = now.add(const Duration(days: 1));
    await cache.saveHeaders('fresh', '1', [_header('2')]);
    now = now.add(const Duration(days: 6));

    final cleanup = cache.maintain(['expired', 'fresh']);
    try {
      await started.future;
      expect(await cache.headers('fresh', '1', ['2']), contains('2'));
      expect(await cache.headers('expired', '1', ['1']), isEmpty);
    } finally {
      resume.complete();
      await cleanup;
    }
  });
}

MailHeader _header(String id, {String subject = 'Receipt'}) =>
    MailHeader(id: id, sender: 'bank@example.test', subject: subject);

class _CacheStore extends CointrailStore {
  _CacheStore({this.directory, this.beforeDelete});

  final String? directory;
  final Future<void> Function(String)? beforeDelete;
  final rows = <String, String>{};

  @override
  Future<String?> inboxHeaders(String accountId) async => rows[accountId];

  @override
  Future<void> saveInboxHeaders(String accountId, String value) async {
    rows[accountId] = value;
  }

  @override
  Future<void> deleteInboxHeaders(String accountId) async {
    await beforeDelete?.call(accountId);
    rows.remove(accountId);
  }

  @override
  Future<String?> inboxCacheDirectory() async => directory;
}
