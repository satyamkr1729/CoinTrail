import 'app_log.dart';
import 'imap.dart';
import 'mail_content.dart';
import 'mailbox.dart';

class ImapMailboxSession implements MailboxSession {
  ImapMailboxSession(this._session);

  final ImapSession _session;
  // Lets a scan reuse the headers its search already read.
  final _matchedHeaders = <String, MailHeader>{};
  static final _nonAscii = RegExp(r'[^\x00-\x7F]');
  static const _searchBatchSize = 100;

  @override
  String get generation => _session.uidValidity.toString();

  InboxCursor _cursor(String token) =>
      InboxCursor(token: token, generation: generation);

  Future<InboxCursor> initialCheckpoint({ImapProgress? onProgress}) async {
    final next = _session.uidNext;
    if (next != null) return _cursor((next - 1).toString());
    onProgress?.call('Checking the inbox…');
    return _cursor(((await _session.search()).lastOrNull ?? 0).toString());
  }

  @override
  Future<List<String>> list({Set<String> until = const {}}) async =>
      (await _session.search()).reversed.map((uid) => uid.toString()).toList();

  @override
  Future<List<String>> search(
    MailboxQuery query, {
    bool Function()? isCurrent,
    MailboxHeaderReader? readHeaders,
  }) async {
    if (query.isEmpty) return list();
    final elapsed = Stopwatch()..start();
    final start = query.start;
    final end = query.end;
    var verifySubject = false;
    List<int> candidates;
    if (query.scan && query.subject.isEmpty && start != null && end != null) {
      candidates = await _session.searchSentDateRange(
        start,
        end,
        senders: query.senders.toList(),
      );
    } else {
      final sender = query.senders.singleOrNull ?? '';
      try {
        candidates = await _session.searchInbox(
          sender: sender,
          subject: query.subject,
          start: start,
          end: end,
        );
      } on ImapSearchCharsetUnsupported {
        if (isCurrent?.call() == false) return [];
        verifySubject = _nonAscii.hasMatch(query.subject);
        candidates = await _session.searchInbox(
          sender: _nonAscii.hasMatch(sender) ? '' : sender,
          subject: verifySubject ? '' : query.subject,
          start: start,
          end: end,
        );
      }
    }
    // Leaves out a subject the server already matched.
    final unverified = MailboxQuery(
      senders: query.senders,
      subject: verifySubject ? query.subject : '',
      start: start,
      end: end,
    );
    if (unverified.isEmpty) {
      return candidates.reversed.map((uid) => uid.toString()).toList();
    }
    final matches = <String>[];
    for (
      var offset = 0;
      offset < candidates.length;
      offset += _searchBatchSize
    ) {
      if (isCurrent?.call() == false) return [];
      final batch = [
        for (final uid in candidates.skip(offset).take(_searchBatchSize))
          uid.toString(),
      ];
      for (final header in await (readHeaders ?? headers)(batch)) {
        if (!unverified.matches(header)) continue;
        matches.add(header.id!);
        _matchedHeaders[header.id!] = header;
      }
    }
    AppLog.debug('inbox.search_completed', {
      'candidates': candidates.length,
      'matches': matches.length,
      'milliseconds': elapsed.elapsedMilliseconds,
      'localSubjectMatch': verifySubject,
      'localDateMatch': start != null,
    });
    return matches.reversed.toList();
  }

  @override
  Future<List<MailHeader>> headers(List<String> ids) async {
    final missing = ids.where((id) => !_matchedHeaders.containsKey(id));
    final fetched = {
      for (final header in await _session.headers(
        missing.map(int.parse).toList(),
      ))
        header.id!: header,
    };
    return [for (final id in ids) ?_matchedHeaders[id] ?? fetched[id]];
  }

  @override
  Stream<MailboxDownload> messages(List<String> ids) => _session
      .messages(ids.map(int.parse).toList())
      .map(
        (download) => (
          id: download.uid.toString(),
          message: download.message,
          tooLarge: download.tooLarge,
        ),
      );

  @override
  Future<MailboxChanges> changes(
    InboxCursor checkpoint, {
    bool includeInbox = true,
    Set<String>? knownIds,
  }) async {
    final reset = checkpoint.generation != generation;
    final last = reset ? 0 : int.parse(checkpoint.token);
    final live = await _session.search(afterUid: includeInbox ? null : last);
    final added = live.where((uid) => uid > last).map((uid) => uid.toString());
    return MailboxChanges(
      inboxIds: includeInbox
          ? live.reversed.map((uid) => uid.toString()).toList()
          : null,
      updatedIds: reset ? const [] : added.toList(),
      captureIds: added.toList(),
      checkpoint: _cursor(
        (live.isNotEmpty && live.last > last ? live.last : last).toString(),
      ),
      reset: reset,
      checkpointAfter: _cursor,
    );
  }

  @override
  void close() {
    if (_session.downloadedMessages > 0) {
      AppLog.info('mailbox.messages_downloaded', {
        'messages': _session.downloadedMessages,
        'bytes': _session.downloadedBytes,
      });
    }
    _session.close();
  }
}
