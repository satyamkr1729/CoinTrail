import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'app_log.dart';
import 'mail_content.dart';

import 'mailbox.dart';

export 'mailbox.dart' show MailboxAccount;

class ImapException implements Exception {
  const ImapException(this.message);
  final String message;

  @override
  String toString() => message;
}

class ImapMessageTooLarge extends ImapException {
  const ImapMessageTooLarge()
    : super('This email exceeds the 10 MB limit for the rule tester.');
}

class ImapAuthenticationFailed extends ImapException {
  const ImapAuthenticationFailed()
    : super(
        'The IMAP server rejected sign-in. Check the username and password or app password.',
      );
}

/// The connection dropped or timed out while it was in use.
class ImapConnectionLost extends ImapException {
  const ImapConnectionLost(super.message);
}

class ImapSearchCharsetUnsupported extends ImapException {
  const ImapSearchCharsetUnsupported()
    : super('The IMAP server rejected UTF-8 search.');
}

typedef ImapProgress = void Function(String status);
typedef ImapConnector = Future<ImapSession> Function(
  MailboxAccount account,
  String password, {
  ImapProgress? onProgress,
});

/// A null message that is not too large no longer exists on the server.
typedef MailDownload = ({int uid, MailMessage? message, bool tooLarge});

typedef _ImapResponse = ({String line, List<Uint8List?> literals});

class ImapSession {
  ImapSession._(this._reader, this._write, this._disconnect);

  static const _commandTimeout = Duration(seconds: 30);
  static const _connectionTimeout = Duration(seconds: 12);
  static const _signInTimeout = Duration(seconds: 25);
  static const _maxMessageBytes = 10 * 1024 * 1024;
  static const _maxGroupBytes = 4 * 1024 * 1024;
  static const _maxReplyBytes = 32 * 1024 * 1024;
  static const _maxSearchSenders = 20;
  static const _maxUid = 4294967295;
  static const _searchMonths = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  static final _fetch = RegExp(r'^\* \d+ FETCH\b', caseSensitive: false);
  static final _uid = RegExp(r'\bUID (\d+)\b', caseSensitive: false);
  static final _untaggedStatus = RegExp(
    r'^\* (?:OK|NO|BAD|PREAUTH)\b',
    caseSensitive: false,
  );
  static final _literalMarker = RegExp(r'\{(\d+)\+?\}$');
  static final _control = RegExp(r'[\x00-\x1F\x7F]');
  static final _nonAscii = RegExp(r'[^\x00-\x7F]');
  static final _commandName = RegExp(
    r'^(?:UID (?:SEARCH|FETCH)|LOGIN|EXAMINE)\b',
  );

  final _ImapReader _reader;
  final void Function(List<int>) _write;
  final void Function() _disconnect;
  late final int uidValidity;
  late final int? uidNext;
  int downloadedMessages = 0;
  int downloadedBytes = 0;
  int _tag = 0;
  bool _closed = false;
  bool _commandRunning = false;

  static Future<ImapSession> connect(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) async {
    final SecureSocket socket;
    try {
      final pending = SecureSocket.connect(
        account.host!,
        account.port!,
        timeout: _connectionTimeout,
      );
      socket = await pending.timeout(
        _connectionTimeout,
        onTimeout: () {
          // The socket's timeout covers TCP. Also bound the wait for TLS and
          // close the connection if its handshake finishes after this deadline.
          unawaited(
            pending.then<void>(
              (lateSocket) => lateSocket.destroy(),
              onError: (Object _) {},
            ),
          );
          throw TimeoutException('Connecting to the IMAP server timed out.');
        },
      );
    } on TlsException catch (error, stack) {
      AppLog.error('imap.connect_failed', error, stack);
      throw const ImapException(
        'Could not establish a trusted TLS connection to this IMAP server.',
      );
    } on SocketException catch (error, stack) {
      AppLog.error('imap.connect_failed', error, stack);
      throw const ImapException(
        'Could not reach the IMAP server. Check your connection, server address, and TLS port.',
      );
    } on TimeoutException catch (error, stack) {
      AppLog.error('imap.connect_failed', error, stack);
      throw const ImapException('The IMAP connection timed out.');
    }
    // A failed write also ends the input stream, which reports the lost connection.
    socket.done.ignore();
    return openTransport(
      socket,
      write: socket.add,
      disconnect: socket.destroy,
      username: account.username,
      password: password,
      onProgress: onProgress,
    );
  }

  /// Initializes an established transport. Use [connect] for TLS connections.
  static Future<ImapSession> openTransport(
    Stream<Uint8List> input, {
    required void Function(List<int>) write,
    required void Function() disconnect,
    required String username,
    required String password,
    ImapProgress? onProgress,
  }) async {
    final session = ImapSession._(_ImapReader(input), write, disconnect);
    try {
      await session
          ._openInbox(username, password, onProgress)
          .timeout(_signInTimeout);
      AppLog.debug('imap.inbox_opened');
      return session;
    } on TimeoutException catch (error, stack) {
      AppLog.error('imap.open_inbox_failed', error, stack);
      session.close();
      throw const ImapException(
        'The IMAP server did not finish signing in and opening the inbox in time.',
      );
    } on SocketException catch (error, stack) {
      AppLog.error('imap.open_inbox_failed', error, stack);
      session.close();
      throw const ImapException('The IMAP connection was interrupted.');
    } catch (_) {
      session.close();
      rethrow;
    }
  }

  Future<void> _openInbox(
    String username,
    String password,
    ImapProgress? onProgress,
  ) async {
    final user = _quote(username);
    final secret = _quote(password);
    final greeting = await _reader.line();
    if (RegExp(r'^\* OK\b', caseSensitive: false).hasMatch(greeting)) {
      onProgress?.call('Signing in…');
      await _command(
        'LOGIN $user $secret',
        failure: const ImapAuthenticationFailed(),
      );
    } else if (!RegExp(
      r'^\* PREAUTH\b',
      caseSensitive: false,
    ).hasMatch(greeting)) {
      throw const ImapException(
        'The server did not accept an IMAP connection.',
      );
    }
    onProgress?.call('Opening INBOX…');
    final selected = await _command(
      'EXAMINE INBOX',
      failure: const ImapException('The server could not open INBOX.'),
    );
    final lines = selected.map((reply) => reply.line).join('\n');
    final validity = _responseUid(lines, 'UIDVALIDITY');
    if (validity == null) {
      throw const ImapException(
        'The server did not provide a valid inbox identifier.',
      );
    }
    uidValidity = validity;
    uidNext = _responseUid(lines, 'UIDNEXT');
  }

  static int? _responseUid(String lines, String code) {
    final match = RegExp(
      '^(?:\\*|A\\d+) OK \\[$code (\\d+)\\]',
      caseSensitive: false,
      multiLine: true,
    ).firstMatch(lines);
    final value = int.tryParse(match?[1] ?? '');
    return value != null && value >= 1 && value <= _maxUid ? value : null;
  }

  Future<List<int>> search({int? afterUid}) async {
    if ((afterUid ?? 0) >= _maxUid) return [];
    final query = afterUid == null ? 'ALL' : 'UID ${afterUid + 1}:$_maxUid';
    final uids = await _search(query);
    return afterUid == null
        ? uids
        : uids.where((uid) => uid > afterUid).toList();
  }

  /// Returns candidate UIDs, limited to [senders] when the server can match
  /// them. IMAP FROM matches substrings and the dates cover an extra day on each
  /// side, so callers also check parsed headers.
  Future<List<int>> searchSentDateRange(
    DateTime start,
    DateTime end, {
    List<String> senders = const [],
  }) async {
    final range = _sentDateRange(start, end);
    // Some servers reject searches containing non-ASCII text.
    final filtered = senders.isNotEmpty && !senders.any(_nonAscii.hasMatch);
    AppLog.debug('imap.sent_date_search', {
      'senders': senders.length,
      'senderFilter': filtered,
    });
    if (!filtered) return _search(range);
    final found = <int>{};
    for (var offset = 0; offset < senders.length; offset += _maxSearchSenders) {
      final from = senders
          .skip(offset)
          .take(_maxSearchSenders)
          .map((sender) => 'FROM ${_quote(sender)}')
          .reduce((left, right) => 'OR $left $right');
      found.addAll(await _search('$range $from'));
    }
    return found.toList()..sort();
  }

  /// Returns candidate UIDs. IMAP FROM matches substrings of the envelope and
  /// the dates cover an extra day on each side, so callers needing exact
  /// addresses or dates also check the parsed headers.
  Future<List<int>> searchInbox({
    String sender = '',
    String subject = '',
    DateTime? start,
    DateTime? end,
  }) async {
    final fields = [
      ('FROM', sender.trim()),
      ('SUBJECT', subject.trim()),
    ].where((field) => field.$2.isNotEmpty);
    if (fields.any((field) => _control.hasMatch(field.$2))) {
      throw const FormatException('Email search contains invalid characters.');
    }
    if (start == null && end != null) {
      throw const FormatException('Select a valid email date range.');
    }

    final usesUtf8 = fields.any((field) => _nonAscii.hasMatch(field.$2));
    final segment = StringBuffer(usesUtf8 ? 'CHARSET UTF-8' : '');
    final continuations = <List<int>>[];
    var query = '';
    List<int>? pendingLiteral;

    void append(String word) {
      if (segment.isNotEmpty || pendingLiteral != null) segment.write(' ');
      segment.write(word);
    }

    void flush() {
      if (pendingLiteral case final bytes?) {
        continuations.add([...bytes, ...ascii.encode('$segment\r\n')]);
      } else {
        query = segment.toString();
      }
      segment.clear();
    }

    if (start != null) append(_sentDateRange(start, end));
    for (final (name, value) in fields) {
      if (_nonAscii.hasMatch(value)) {
        final bytes = utf8.encode(value);
        append('$name {${bytes.length}}');
        flush();
        pendingLiteral = bytes;
      } else {
        append('$name ${_quote(value)}');
      }
    }
    flush();
    return _search(
      query.isEmpty ? 'ALL' : query,
      continuations: continuations,
      utf8Search: usesUtf8,
    );
  }

  /// IMAP compares the date as the sender wrote it, ignoring the time zone.
  /// An extra day on each side covers mail sent on these days in local time.
  static String _sentDateRange(DateTime start, DateTime? end) {
    final first = DateTime.utc(start.year, start.month, start.day);
    if (first.year < 1 || first.year > 9999) {
      throw const FormatException('Select a valid email date.');
    }
    final dayBefore = DateTime.utc(start.year, start.month, start.day - 1);
    final since =
        'SENTSINCE ${_searchDate(dayBefore.year < 1 ? first : dayBefore)}';
    if (end == null) return since;

    final last = DateTime.utc(end.year, end.month, end.day);
    final exclusiveEnd = DateTime.utc(end.year, end.month, end.day + 1);
    if (last.isBefore(first) || exclusiveEnd.year > 9999) {
      throw const FormatException('Select a valid email date range.');
    }
    final dayAfter = DateTime.utc(end.year, end.month, end.day + 2);
    return '$since SENTBEFORE '
        '${_searchDate(dayAfter.year > 9999 ? exclusiveEnd : dayAfter)}';
  }

  static String _searchDate(DateTime date) {
    final year = date.year.toString().padLeft(4, '0');
    return '${date.day}-${_searchMonths[date.month - 1]}-$year';
  }

  Future<List<int>> _search(
    String query, {
    List<List<int>> continuations = const [],
    bool utf8Search = false,
  }) async {
    final found = <int>{};
    final replies = await _command(
      'UID SEARCH $query',
      continuations: continuations,
      utf8Search: utf8Search,
    );
    for (final reply in replies) {
      final matches = RegExp(
        r'^\* SEARCH(?: (.*))?$',
        caseSensitive: false,
      ).firstMatch(reply.line);
      if (matches != null) {
        for (final token in (matches[1] ?? '').split(' ')) {
          final uid = int.tryParse(token);
          if (uid != null && uid > 0 && uid <= _maxUid) found.add(uid);
        }
        continue;
      }
      if (!reply.line.toUpperCase().startsWith('* ESEARCH ')) continue;
      final all = RegExp(
        r'\bALL ([\d,:]+)(?: |$)',
        caseSensitive: false,
      ).firstMatch(reply.line)?[1];
      if (all == null) continue;
      for (final sequence in all.split(',')) {
        final bounds = sequence.split(':');
        final first = int.tryParse(bounds.first);
        final last = int.tryParse(bounds.last);
        if (first == null ||
            last == null ||
            first < 1 ||
            last < 1 ||
            first > _maxUid ||
            last > _maxUid) {
          continue;
        }
        final low = math.min(first, last);
        final high = math.max(first, last);
        if (high - low + 1 > 1000000) {
          throw const ImapException(
            'The inbox is too large for this test app.',
          );
        }
        for (var uid = low; uid <= high; uid++) {
          found.add(uid);
        }
      }
    }
    return found.toList()..sort();
  }

  Future<List<MailHeader>> headers(List<int> uids) async {
    if (uids.isEmpty) return [];
    final requested = uids.toSet();
    final replies = await _command(
      'UID FETCH ${uids.join(',')} (UID BODY.PEEK[HEADER.FIELDS (FROM SUBJECT DATE)])',
      literalLimit: 256 * 1024,
    );
    final result = <int, MailHeader>{};
    for (final reply in replies.where((reply) => _fetch.hasMatch(reply.line))) {
      final uid = int.tryParse(_uid.firstMatch(reply.line)?[1] ?? '');
      if (uid == null || !requested.contains(uid) || reply.literals.isEmpty) {
        continue;
      }
      final bytes = reply.literals.first;
      if (bytes == null) {
        throw const ImapException('An email header exceeds the size limit.');
      }
      result[uid] = MailHeader.parse(uid.toString(), bytes);
    }
    return [for (final uid in uids) ?result[uid]];
  }

  Future<MailMessage?> message(int uid) async {
    final download = await messages([uid]).first;
    if (download.tooLarge) throw const ImapMessageTooLarge();
    return download.message;
  }

  /// Yields one result per UID, in the order requested. Each size-limited group
  /// is downloaded only once the listener reaches it.
  Stream<MailDownload> messages(List<int> uids) async* {
    if (uids.isEmpty) return;
    final sizes = await _messageSizes(uids);
    var start = 0;
    while (start < uids.length) {
      final group = <int>[];
      final tooLarge = <int>{};
      var groupBytes = 0;
      var end = start;
      for (; end < uids.length; end++) {
        final uid = uids[end];
        // Without a reported size, assume the largest so it is fetched alone.
        final size = sizes[uid] ?? _maxMessageBytes;
        if (size > _maxMessageBytes) {
          tooLarge.add(uid);
          continue;
        }
        if (group.isNotEmpty && groupBytes + size > _maxGroupBytes) break;
        group.add(uid);
        groupBytes += size;
      }
      final downloaded = await _downloadGroup(group, tooLarge);
      for (final uid in uids.getRange(start, end)) {
        yield (
          uid: uid,
          message: downloaded[uid],
          tooLarge: tooLarge.contains(uid),
        );
      }
      start = end;
    }
  }

  Future<Map<int, int>> _messageSizes(List<int> uids) async {
    final replies = await _command(
      'UID FETCH ${uids.join(',')} (UID RFC822.SIZE)',
    );
    final sizeField = RegExp(r'\bRFC822\.SIZE (\d+)\b', caseSensitive: false);
    final sizes = <int, int>{};
    for (final reply in replies.where((reply) => _fetch.hasMatch(reply.line))) {
      final uid = int.tryParse(_uid.firstMatch(reply.line)?[1] ?? '');
      final size = int.tryParse(sizeField.firstMatch(reply.line)?[1] ?? '');
      if (uid != null && size != null) sizes[uid] = size;
    }
    return sizes;
  }

  /// Adds messages that turn out to exceed the size limit to [tooLarge].
  Future<Map<int, MailMessage>> _downloadGroup(
    List<int> uids,
    Set<int> tooLarge,
  ) async {
    final elapsed = Stopwatch()..start();
    final requested = uids.toSet();
    final raw = <int, Uint8List>{};
    var bytes = 0;
    var parsed = const <int, MailMessage>{};
    if (uids.isNotEmpty) {
      try {
        final replies = await _command(
          'UID FETCH ${uids.join(',')} (UID BODY.PEEK[])',
          literalLimit: _maxMessageBytes,
        );
        for (final reply in replies.where(
          (reply) => _fetch.hasMatch(reply.line),
        )) {
          final uid = int.tryParse(_uid.firstMatch(reply.line)?[1] ?? '');
          if (!requested.contains(uid) || reply.literals.isEmpty) continue;
          final content = reply.literals.first;
          if (content == null) {
            tooLarge.add(uid!);
          } else {
            raw[uid!] = content;
          }
        }
        bytes = raw.values.fold(0, (total, content) => total + content.length);
        if (raw.isNotEmpty) parsed = await _parseMessages(raw);
      } catch (error, stack) {
        AppLog.error('imap.messages_download_failed', error, stack, {
          'requested': uids.length,
          'received': raw.length,
        });
        rethrow;
      }
    }
    downloadedMessages += parsed.length;
    downloadedBytes += bytes;
    AppLog.debug('imap.messages_downloaded', {
      'requested': uids.length,
      'received': parsed.length,
      'tooLarge': tooLarge.length,
      'bytes': bytes,
      'elapsedMs': elapsed.elapsedMilliseconds,
    });
    AppLog.mailParsed('imap', parsed.values);
    return parsed;
  }

  // Static so the isolate closure cannot capture the session's socket.
  static Future<Map<int, MailMessage>> _parseMessages(
    Map<int, Uint8List> raw,
  ) => Isolate.run(
    () => {
      for (final MapEntry(key: uid, value: bytes) in raw.entries)
        uid: MailMessage.parse(uid.toString(), bytes),
    },
  );

  void close() {
    if (_closed) return;
    _closed = true;
    _disconnect();
    _reader.close();
  }

  static String _quote(String value) {
    if (_control.hasMatch(value)) {
      throw const ImapException(
        'The IMAP sign-in details contain invalid characters.',
      );
    }
    return '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
  }

  Future<List<_ImapResponse>> _command(
    String command, {
    ImapException failure = const ImapException(
      'The server could not complete the IMAP request.',
    ),
    int literalLimit = 0,
    List<List<int>> continuations = const [],
    bool utf8Search = false,
  }) async {
    if (_closed) {
      throw const ImapException('The IMAP connection is closed.');
    }
    if (_commandRunning) {
      throw const ImapException('An IMAP request is already in progress.');
    }
    _commandRunning = true;
    try {
      return await _readCommand(
        command,
        failure,
        literalLimit,
        continuations,
        utf8Search,
      ).timeout(_commandTimeout);
    } catch (error, stack) {
      AppLog.error('imap.command_failed', error, stack, {
        'operation': _commandName.stringMatch(command) ?? 'unknown',
      });
      if (error is TimeoutException) {
        close();
        throw const ImapConnectionLost('The IMAP server stopped responding.');
      }
      if (error is SocketException) {
        close();
        throw const ImapConnectionLost('The IMAP connection was interrupted.');
      }
      rethrow;
    } finally {
      _commandRunning = false;
    }
  }

  Future<List<_ImapResponse>> _readCommand(
    String command,
    ImapException failure,
    int literalLimit,
    List<List<int>> continuations,
    bool utf8Search,
  ) async {
    final tag = 'A${++_tag}';
    _write(utf8.encode('$tag $command\r\n'));
    final responses = <_ImapResponse>[];
    var incomingBytes = 0;
    var nextContinuation = 0;
    while (true) {
      var line = await _reader.line();
      incomingBytes += line.length;
      if (incomingBytes > _maxReplyBytes || responses.length > 10000) {
        close();
        throw const ImapException('The IMAP reply exceeds the size limit.');
      }
      if (line.startsWith('$tag ')) {
        final response = line.substring(tag.length + 1).toUpperCase();
        final status = response.split(' ').first;
        if (status != 'OK') {
          if (utf8Search &&
              status == 'NO' &&
              (!response.startsWith('NO [') ||
                  response.startsWith('NO [BADCHARSET]') ||
                  response.startsWith('NO [BADCHARSET '))) {
            throw const ImapSearchCharsetUnsupported();
          }
          throw failure;
        }
        if (nextContinuation < continuations.length) {
          close();
          throw const ImapException(
            'The IMAP reply ended before the search was sent.',
          );
        }
        responses.add((line: line, literals: const []));
        return responses;
      }
      if (line.toUpperCase().startsWith('* BYE')) {
        close();
        throw const ImapConnectionLost(
          'The server closed the IMAP connection.',
        );
      }
      if (line == '+' || line.startsWith('+ ')) {
        if (nextContinuation >= continuations.length) {
          close();
          throw const ImapException(
            'The IMAP server sent an unexpected continuation.',
          );
        }
        _write(continuations[nextContinuation++]);
        continue;
      }

      final literals = <Uint8List?>[];
      // Status replies can end with braces as ordinary text.
      var marker = _untaggedStatus.hasMatch(line)
          ? null
          : _literalMarker.firstMatch(line);
      while (marker != null) {
        final size = int.tryParse(marker[1]!);
        if (size == null || size > _maxReplyBytes - incomingBytes) {
          close();
          throw const ImapException('The IMAP reply exceeds the size limit.');
        }
        incomingBytes += size;
        literals.add(await _reader.bytes(size, retain: size <= literalLimit));
        final continuation = await _reader.line();
        line += continuation;
        incomingBytes += continuation.length;
        marker = _literalMarker.firstMatch(continuation);
      }
      if (incomingBytes > _maxReplyBytes) {
        close();
        throw const ImapException('The IMAP reply exceeds the size limit.');
      }
      responses.add((line: line, literals: literals));
    }
  }
}

class _ImapReader {
  _ImapReader(Stream<Uint8List> stream) : _stream = StreamIterator(stream);

  final StreamIterator<Uint8List> _stream;
  Uint8List _chunk = Uint8List(0);
  int _offset = 0;

  Future<void> _fill() async {
    while (_offset == _chunk.length) {
      if (!await _stream.moveNext()) {
        throw const ImapConnectionLost(
          'The server closed the IMAP connection.',
        );
      }
      _chunk = _stream.current;
      _offset = 0;
    }
  }

  Future<String> line() async {
    final output = BytesBuilder(copy: false);
    while (true) {
      await _fill();
      final end = _chunk.indexOf(10, _offset);
      final stop = end == -1 ? _chunk.length : end;
      output.add(Uint8List.sublistView(_chunk, _offset, stop));
      _offset = end == -1 ? stop : stop + 1;
      if (output.length > 12 * 1024 * 1024) {
        throw const ImapException('The IMAP reply exceeds the size limit.');
      }
      if (end != -1) {
        final value = output.takeBytes();
        final length = value.isNotEmpty && value.last == 13
            ? value.length - 1
            : value.length;
        return latin1.decode(Uint8List.sublistView(value, 0, length));
      }
    }
  }

  Future<Uint8List?> bytes(int size, {required bool retain}) async {
    final output = retain ? Uint8List(size) : null;
    var written = 0;
    while (written < size) {
      await _fill();
      final length = math.min(size - written, _chunk.length - _offset);
      output?.setRange(written, written + length, _chunk, _offset);
      written += length;
      _offset += length;
    }
    return output;
  }

  void close() => unawaited(_stream.cancel());
}
