import 'dart:async';
import 'dart:math' as math;

import 'app_log.dart';
import 'inbox_cache.dart';
import 'inbox_search.dart';
import 'mail_content.dart';
import 'mailbox.dart';
import 'outlook.dart';
import 'workspace.dart';

typedef InboxPage = ({
  int number,
  String generation,
  List<String> ids,
  List<MailHeader> headers,
});

class InboxLoader {
  const InboxLoader(this.workspace, this.cache);

  static const pageSize = InboxCache.pageSize;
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
      'messages': result.ids.length,
    });
    return (
      number: page,
      generation: result.generation,
      ids: result.ids,
      headers: result.headers,
    );
  }

  Future<({MailMessage? message, bool mailboxChanged})> openMessage(
    MailboxAccount account,
    String generation,
    String messageId,
  ) async {
    final id = account.id;
    final cached = await cache.message(id, generation, messageId);
    AppLog.debug('inbox.message_cache', {'hit': cached != null});
    if (cached != null) return (message: cached, mailboxChanged: false);

    return workspace.withSession(account, (session) async {
      if (session.generation != generation) {
        await cache.validate(id, session.generation);
        return (message: null, mailboxChanged: true);
      }
      final result = await session.messages([messageId]).first;
      if (result.tooLarge) throw const MailboxMessageTooLarge();
      final message = result.message;
      if (message == null) {
        if (session is OutlookSession &&
            session.failedIds.contains(messageId)) {
          throw const OutlookException(
            'This email could not be downloaded. Try again.',
          );
        }
        await cache.remove(id, generation, [messageId]);
      } else {
        await cache.saveMessage(id, generation, message);
      }
      return (message: message, mailboxChanged: false);
    });
  }

  Future<InboxPage?> load(
    MailboxAccount account,
    InboxSearch query, {
    required int page,
    required List<String> ids,
    required String? generation,
    required bool refresh,
    required bool Function() isCurrent,
  }) async {
    final id = account.id;
    if (page > 0 && !refresh && generation != null) {
      final requested = _pageIds(ids, page);
      final cached = await cache.headers(id, generation, requested);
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
          generation: generation,
          ids: ids,
          headers: [for (final messageId in requested) cached[messageId]!],
        );
      }
    }

    // Outlook's sync finds mail moved into the Inbox by its absence from the saved
    // index. Only the sync updates it, or it would miss mail listed here first.
    final savesIndex =
        query.isEmpty && account.provider != MailboxProvider.outlook;
    return workspace.withSession(account, (session) async {
      if (!isCurrent()) return null;
      final currentGeneration = session.generation;
      await cache.validate(id, currentGeneration);
      if (!isCurrent()) return null;
      final searched = page == 0 || refresh || currentGeneration != generation;
      if (searched) {
        page = 0;
        ids = await session.search(
          MailboxQuery(
            senders: {if (query.sender.isNotEmpty) query.sender.toLowerCase()},
            subject: query.subject,
            start: query.dates?.start,
            end: query.dates?.end,
          ),
          isCurrent: isCurrent,
          readHeaders: (ids) async {
            final headers = await workspace.cachedHeaders(
              cache,
              id,
              session,
              ids,
            );
            return [for (final messageId in ids) ?headers[messageId]];
          },
        );
        if (!isCurrent()) return null;
        if (savesIndex) {
          final pruning = cache.prune(id, currentGeneration, ids.toSet());
          if (cache.shared) {
            await pruning;
          } else {
            unawaited(pruning);
          }
        }
      }

      final resolved = <String, MailHeader>{};
      while (isCurrent()) {
        final requested = _pageIds(ids, page);
        final unresolved = requested.where((id) => !resolved.containsKey(id));
        final headers = await workspace.cachedHeaders(
          cache,
          id,
          session,
          unresolved.toList(),
        );
        if (!isCurrent()) return null;
        resolved.addAll(headers);
        final missing = requested
            .where((id) => !resolved.containsKey(id))
            .toSet();
        if (missing.isEmpty) {
          if (searched && savesIndex) {
            await cache.saveIndex(id, currentGeneration, ids);
          }
          return (
            number: page,
            generation: currentGeneration,
            ids: ids,
            headers: [for (final id in requested) resolved[id]!],
          );
        }
        await cache.remove(id, currentGeneration, missing);
        ids = ids.where((id) => !missing.contains(id)).toList();
        page = math.min(page, math.max(0, (ids.length - 1) ~/ pageSize));
      }
      return null;
    });
  }

  List<String> _pageIds(List<String> ids, int page) =>
      ids.skip(page * pageSize).take(pageSize).toList();
}
