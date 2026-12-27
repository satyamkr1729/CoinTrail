import 'dart:async';
import 'dart:math' as math;

import 'app_log.dart';
import 'imap.dart';
import 'inbox_cache.dart';
import 'inbox_search.dart';
import 'mail_content.dart';
import 'workspace.dart';

typedef InboxPage = ({
  int number,
  int validity,
  List<int> uids,
  List<MailHeader> headers,
});

class InboxLoader {
  const InboxLoader(this.workspace, this.cache);

  static const pageSize = InboxCache.pageSize;
  static const _searchBatchSize = 100;
  static final _nonAscii = RegExp(r'[^\x00-\x7F]');

  final MailWorkspace workspace;
  final InboxCache cache;

  Future<InboxPage?> loadCached(MailboxAccount account, {int page = 0}) async {
    final result = await cache.indexedPage(
      account.id,
      page * pageSize,
      pageSize,
    );
    if (result == null) return null;
    AppLog.debug('inbox.cached_page_loaded', {
      'page': page + 1,
      'headers': result.headers.length,
      'messages': result.uids.length,
    });
    return (
      number: page,
      validity: result.validity,
      uids: result.uids,
      headers: result.headers,
    );
  }

  Future<({MailMessage? message, bool mailboxChanged})> openMessage(
    MailboxAccount account,
    int validity,
    int uid,
  ) async {
    final id = account.id;
    final cached = await cache.message(id, validity, uid);
    AppLog.debug('inbox.message_cache', {'hit': cached != null});
    if (cached != null) return (message: cached, mailboxChanged: false);

    final session = await workspace.connect(account);
    final generation = session.uidValidity;
    final changed = generation != validity;
    final MailMessage? fetched;
    try {
      fetched = changed ? null : await session.message(uid);
    } finally {
      session.close();
    }
    if (changed) {
      await cache.validate(id, generation);
    } else if (fetched == null) {
      await cache.remove(id, validity, [uid]);
    } else {
      await cache.saveMessage(id, validity, fetched);
    }
    return (message: fetched, mailboxChanged: changed);
  }

  Future<InboxPage?> load(
    MailboxAccount account,
    InboxSearch query, {
    required int page,
    required List<int> uids,
    required int? validity,
    required bool refresh,
    required bool Function() isCurrent,
  }) async {
    final id = account.id;
    if (page > 0 && !refresh && validity != null) {
      final requested = _pageUids(uids, page);
      final cached = await cache.headers(id, validity, requested);
      if (!isCurrent()) return null;
      final hit = cached.length == requested.length;
      AppLog.debug('inbox.page_cache', {
        'page': page + 1,
        'hit': hit,
        'cachedHeaders': cached.length,
      });
      if (hit) {
        return (
          number: page,
          validity: validity,
          uids: uids,
          headers: [for (final uid in requested) cached[uid]!],
        );
      }
    }

    final session = await workspace.connect(account);
    try {
      if (!isCurrent()) return null;
      final generation = session.uidValidity;
      await cache.validate(id, generation);
      if (!isCurrent()) return null;
      final searched = page == 0 || refresh || generation != validity;
      if (searched) {
        page = 0;
        final found = await _search(session, account, query, isCurrent);
        if (!isCurrent()) return null;
        uids = found.reversed.toList();
        if (query.isEmpty) {
          final pruning = cache.prune(id, generation, found.toSet());
          if (cache.shared) {
            await pruning;
          } else {
            unawaited(pruning);
          }
        }
      }

      final headers = <int, MailHeader>{};
      while (isCurrent()) {
        final requested = _pageUids(uids, page);
        final remaining = requested.where((uid) => !headers.containsKey(uid));
        headers.addAll(
          await _getHeaders(session, id, remaining.toList(), isCurrent),
        );
        if (!isCurrent()) return null;
        final missing = requested
            .where((uid) => !headers.containsKey(uid))
            .toSet();
        if (missing.isEmpty) {
          if (cache.shared && searched && query.isEmpty) {
            await cache.saveIndex(id, generation, uids);
          }
          return (
            number: page,
            validity: generation,
            uids: uids,
            headers: [for (final uid in requested) headers[uid]!],
          );
        }
        await cache.remove(id, generation, missing);
        uids = uids.where((uid) => !missing.contains(uid)).toList();
        page = math.min(page, math.max(0, (uids.length - 1) ~/ pageSize));
      }
      return null;
    } finally {
      session.close();
    }
  }

  List<int> _pageUids(List<int> uids, int page) =>
      uids.skip(page * pageSize).take(pageSize).toList();

  Future<Map<int, MailHeader>> _getHeaders(
    ImapSession session,
    String id,
    List<int> requested,
    bool Function() isCurrent,
  ) async {
    if (requested.isEmpty) return {};
    final validity = session.uidValidity;
    final cached = await cache.headers(id, validity, requested);
    final missing = requested.where((uid) => !cached.containsKey(uid)).toList();
    if (missing.isEmpty || !isCurrent()) return cached;
    final fetched = await session.headers(missing);
    if (!isCurrent()) return cached;
    AppLog.debug('inbox.headers_fetched', {
      'requested': missing.length,
      'received': fetched.length,
    });
    await cache.saveHeaders(id, validity, fetched);
    return {...cached, for (final header in fetched) header.uid: header};
  }

  Future<List<int>> _search(
    ImapSession session,
    MailboxAccount account,
    InboxSearch query,
    bool Function() isCurrent,
  ) async {
    if (query.isEmpty) return session.search();
    final elapsed = Stopwatch()..start();
    final sender = query.sender.toLowerCase();
    final subject = query.subject.toLowerCase();
    final start = query.dates?.start;
    final end = query.dates?.end;
    var verifySubject = false;
    try {
      List<int> candidates;
      try {
        candidates = await session.searchInbox(
          sender: sender,
          subject: query.subject,
          start: start,
          end: end,
        );
      } on ImapSearchCharsetUnsupported {
        if (!isCurrent()) return [];
        verifySubject = _nonAscii.hasMatch(subject);
        candidates = await session.searchInbox(
          sender: _nonAscii.hasMatch(sender) ? '' : sender,
          subject: verifySubject ? '' : query.subject,
          start: start,
          end: end,
        );
      }

      List<int> matches = candidates;
      if (sender.isNotEmpty || verifySubject) {
        matches = [];
        for (
          var offset = 0;
          offset < candidates.length && isCurrent();
          offset += _searchBatchSize
        ) {
          final batch = candidates.skip(offset).take(_searchBatchSize).toList();
          final headers = await _getHeaders(
            session,
            account.id,
            batch,
            isCurrent,
          );
          if (!isCurrent()) return [];
          final gone = batch.where((uid) => !headers.containsKey(uid)).toList();
          if (gone.isNotEmpty) {
            await cache.remove(account.id, session.uidValidity, gone);
          }
          for (final uid in batch) {
            final header = headers[uid];
            if (header != null &&
                (sender.isEmpty || header.sender.toLowerCase() == sender) &&
                (!verifySubject ||
                    header.subject.toLowerCase().contains(subject))) {
              matches.add(uid);
            }
          }
        }
      }
      if (isCurrent()) {
        AppLog.debug('inbox.search_completed', {
          'candidates': candidates.length,
          'matches': matches.length,
          'milliseconds': elapsed.elapsedMilliseconds,
          'localSubjectMatch': verifySubject,
        });
      }
      return matches;
    } catch (error, stack) {
      AppLog.error('inbox.search_failed', error, stack);
      rethrow;
    }
  }
}
