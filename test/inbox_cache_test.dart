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

      await worker.saveHeaders('mailbox', 1, [_header(3), _header(2)]);
      expect(await reader.indexedPage('mailbox', 0, 20), isNull);

      await worker.saveIndex('mailbox', 1, [3, 2]);
      final initial = await reader.indexedPage('mailbox', 0, 20);
      expect(initial?.uids, [3, 2]);
      expect(initial?.headers.map((header) => header.uid), [3, 2]);

      await worker.saveHeaders('mailbox', 1, [_header(4)]);
      expect((await reader.indexedPage('mailbox', 0, 20))?.uids, [3, 2]);
      await worker.saveIndex('mailbox', 1, [4, 3, 2]);
      await reader.remove('mailbox', 1, [3]);
      expect((await worker.indexedPage('mailbox', 0, 20))?.uids, [4, 2]);

      await worker.validate('mailbox', 2);
      expect(await reader.indexedPage('mailbox', 0, 20), isNull);
      await worker.saveIndex('mailbox', 2, []);
      final empty = await reader.indexedPage('mailbox', 0, 20);
      expect(empty?.validity, 2);
      expect(empty?.headers, isEmpty);
    },
  );

  test('an expired index remains available as a sync baseline', () async {
    final store = _CacheStore();
    var now = DateTime.utc(2026, 12, 27);
    final cache = InboxCache(store, shared: true, now: () => now);
    await cache.saveHeaders('mailbox', 1, [_header(3)]);
    await cache.saveIndex('mailbox', 1, [3]);
    now = now.add(const Duration(days: 7));

    expect(await cache.indexedPage('mailbox', 0, 20), isNull);
    expect(await cache.index('mailbox'), isNull);
    expect((await cache.index('mailbox', allowExpired: true))?.uids, [3]);
  });

  test(
    'foreground indexing preserves the worker watermark by generation',
    () async {
      final store = _CacheStore();
      final reader = InboxCache(store, shared: true);
      final worker = InboxCache(store, shared: true);

      await reader.saveIndex('mailbox', 1, [4, 3, 2]);
      expect((await worker.index('mailbox'))?.syncedThrough, isNull);
      await worker.saveIndex('mailbox', 1, [4, 3, 2], syncedThrough: 4);
      await reader.saveIndex('mailbox', 1, [6, 5, 4, 3, 2]);
      await reader.remove('mailbox', 1, [4]);
      await worker.saveIndex('mailbox', 1, [6, 5, 3, 2], syncedThrough: 3);

      final previous = await reader.index('mailbox');
      expect(previous?.uids, [6, 5, 3, 2]);
      expect(previous?.syncedThrough, 4);

      await reader.saveIndex('mailbox', 2, [6, 5]);
      expect((await worker.index('mailbox'))?.syncedThrough, isNull);
    },
  );

  test('keeps the newest headers within the count and byte limits', () async {
    final store = _CacheStore();
    final cache = InboxCache(store);
    final uids = List.generate(1001, (index) => index + 1);

    await cache.saveHeaders('mailbox', 1, [
      for (final uid in uids) _header(uid),
    ]);

    final capped = await cache.headers('mailbox', 1, uids);
    expect(capped, hasLength(1000));
    expect(capped.containsKey(1), isFalse);

    final largeSubject = 'large subject ' * 700;
    final largeUids = List.generate(100, (index) => index + 1002);
    await cache.saveHeaders('mailbox', 1, [
      for (final uid in largeUids) _header(uid, subject: largeSubject),
    ]);

    final persisted = store.rows['mailbox']!;
    expect(utf8.encode(persisted).length, lessThanOrEqualTo(512 * 1024));
    final restarted = InboxCache(store);
    final largeCached = await restarted.headers('mailbox', 1, largeUids);
    expect(largeCached, isNotEmpty);
    expect(largeCached.length, lessThan(largeUids.length));
    expect(largeCached[largeUids.last]?.subject, largeSubject);
    expect(largeCached.containsKey(largeUids.first), isFalse);
  });

  test('enforces the body budget across mailboxes', () async {
    final directory = await Directory.systemTemp.createTemp('cointrail-cache');
    addTearDown(() => directory.delete(recursive: true));
    final store = _CacheStore(directory: directory.path);
    final now = DateTime.utc(2026, 12, 27);
    final cache = InboxCache(store, now: () => now);

    Future<File> body(String mailbox, int uid, int daysAgo) async {
      final file = File('${directory.path}/$mailbox/1_$uid.json');
      await file.parent.create();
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

    await cache.saveHeaders('expired', 1, [_header(1)]);
    now = now.add(const Duration(days: 1));
    await cache.saveHeaders('fresh', 1, [_header(2)]);
    now = now.add(const Duration(days: 6));

    final cleanup = cache.maintain(['expired', 'fresh']);
    try {
      await started.future;
      expect(await cache.headers('fresh', 1, [2]), contains(2));
      expect(await cache.headers('expired', 1, [1]), isEmpty);
    } finally {
      resume.complete();
      await cleanup;
    }
  });
}

MailHeader _header(int uid, {String subject = 'Receipt'}) =>
    MailHeader(uid: uid, sender: 'bank@example.test', subject: subject);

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
