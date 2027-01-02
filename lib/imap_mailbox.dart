import 'dart:async';

import 'app_log.dart';
import 'imap.dart';
import 'mail_content.dart';
import 'mailbox.dart';

class ImapMailboxSession implements MailboxSession {
  /// [reconnect] replaces the connection once if it is lost.
  ImapMailboxSession(this._session, {this._reconnect});

  ImapSession _session;
  Future<ImapSession> Function()? _reconnect;
  final _closed = Completer<void>();
  // Lets a scan reuse the headers its search already read.
  final _matchedHeaders = <String, MailHeader>{};
  static final _nonAscii = RegExp(r'[^\x00-\x7F]');
  static const _searchBatchSize = 100;

  @override
  String get generation => _session.uidValidity.toString();

  InboxCursor _cursor(String token) =>
      InboxCursor(token: token, generation: generation);

  Future<T> _run<T>(Future<T> Function(ImapSession session) action) async {
    try {
      return await action(_session);
    } on ImapConnectionLost {
      if (!await _restoreConnection()) rethrow;
      return await action(_session);
    }
  }

  /// Returns false if this session is closed or has already reconnected.
  Future<bool> _restoreConnection() async {
    final reconnect = _reconnect;
    if (reconnect == null || _closed.isCompleted) return false;
    _reconnect = null;
    AppLog.debug('imap.reconnecting');
    _session.close();
    try {
      await Future.any([_replaceSession(reconnect), _closed.future]);
    } catch (error, stack) {
      AppLog.error('imap.reconnect_failed', error, stack);
      rethrow;
    }
    if (_closed.isCompleted) return false;
    AppLog.info('imap.reconnected');
    return true;
  }

  Future<void> _replaceSession(Future<ImapSession> Function() reconnect) async {
    final session = await reconnect();
    if (_closed.isCompleted) {
      session.close();
      return;
    }
    if (session.uidValidity != _session.uidValidity) {
      session.close();
      throw const ImapException(
        'The mailbox changed while reconnecting. Try again.',
      );
    }
    session.downloadedMessages = _session.downloadedMessages;
    session.downloadedBytes = _session.downloadedBytes;
    _session = session;
  }

  Future<InboxCursor> initialCheckpoint({ImapProgress? onProgress}) async {
    final next = _session.uidNext;
    if (next != null) return _cursor((next - 1).toString());
    onProgress?.call('Checking the inbox…');
    return _cursor(((await _session.search()).lastOrNull ?? 0).toString());
  }

  @override
  Future<List<String>> list({Set<String> until = const {}}) async =>
      (await _run((session) => session.search())).reversed
          .map((uid) => uid.toString())
          .toList();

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
      candidates = await _run(
        (session) => session.searchSentDateRange(
          start,
          end,
          senders: query.senders.toList(),
        ),
      );
    } else {
      final sender = query.senders.singleOrNull ?? '';
      try {
        candidates = await _run(
          (session) => session.searchInbox(
            sender: sender,
            subject: query.subject,
            start: start,
            end: end,
          ),
        );
      } on ImapSearchCharsetUnsupported {
        if (isCurrent?.call() == false) return [];
        verifySubject = _nonAscii.hasMatch(query.subject);
        candidates = await _run(
          (session) => session.searchInbox(
            sender: _nonAscii.hasMatch(sender) ? '' : sender,
            subject: verifySubject ? '' : query.subject,
            start: start,
            end: end,
          ),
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
    final missing = [
      for (final id in ids)
        if (!_matchedHeaders.containsKey(id)) int.parse(id),
    ];
    final fetched = {
      for (final header in await _run((session) => session.headers(missing)))
        header.id!: header,
    };
    return [for (final id in ids) ?_matchedHeaders[id] ?? fetched[id]];
  }

  @override
  Stream<MailboxDownload> messages(List<String> ids) async* {
    final uids = ids.map(int.parse).toList();
    var delivered = 0;
    while (true) {
      try {
        await for (final download in _session.messages(
          uids.sublist(delivered),
        )) {
          delivered++;
          yield (
            id: download.uid.toString(),
            message: download.message,
            tooLarge: download.tooLarge,
          );
        }
        return;
      } on ImapConnectionLost {
        if (!await _restoreConnection()) rethrow;
      }
    }
  }

  @override
  Future<MailboxChanges> changes(
    InboxCursor checkpoint, {
    bool includeInbox = true,
    Set<String>? knownIds,
  }) async {
    final reset = checkpoint.generation != generation;
    final last = reset ? 0 : int.parse(checkpoint.token);
    final live = await _run(
      (session) => session.search(afterUid: includeInbox ? null : last),
    );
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
    if (_closed.isCompleted) return;
    _closed.complete();
    if (_session.downloadedMessages > 0) {
      AppLog.info('mailbox.messages_downloaded', {
        'messages': _session.downloadedMessages,
        'bytes': _session.downloadedBytes,
      });
    }
    _session.close();
  }
}
