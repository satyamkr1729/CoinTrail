import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'mail_content.dart';

class MailboxAccount {
  const MailboxAccount({
    required this.id,
    required this.host,
    required this.port,
    required this.username,
  });

  factory MailboxAccount.fromJson(Map<String, dynamic> json) => MailboxAccount(
    id: json['id'] as String,
    host: json['host'] as String,
    port: json['port'] as int,
    username: json['username'] as String,
  );

  final String id;
  final String host;
  final int port;
  final String username;

  Map<String, Object> toJson() => {
    'id': id,
    'host': host,
    'port': port,
    'username': username,
  };
}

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

typedef _ImapResponse = ({String line, List<Uint8List?> literals});

class ImapSession {
  ImapSession._(this._reader, this._write, this._disconnect);

  static const _commandTimeout = Duration(seconds: 30);
  static const _maxMessageBytes = 10 * 1024 * 1024;
  static const _maxUid = 4294967295;
  static final _fetch = RegExp(r'^\* \d+ FETCH\b', caseSensitive: false);
  static final _uid = RegExp(r'\bUID (\d+)\b', caseSensitive: false);

  final _ImapReader _reader;
  final void Function(List<int>) _write;
  final void Function() _disconnect;
  late final int uidValidity;
  int _tag = 0;
  bool _closed = false;
  bool _commandRunning = false;

  static Future<ImapSession> connect(
    MailboxAccount account,
    String password,
  ) async {
    final SecureSocket socket;
    try {
      socket = await SecureSocket.connect(
        account.host,
        account.port,
        timeout: const Duration(seconds: 12),
      );
    } on TlsException {
      throw const ImapException(
        'Could not establish a trusted TLS connection to this IMAP server.',
      );
    } on SocketException {
      throw const ImapException(
        'Could not reach the IMAP server. Check the address and TLS port.',
      );
    } on TimeoutException {
      throw const ImapException('The IMAP connection timed out.');
    }
    return openTransport(
      socket,
      write: socket.add,
      disconnect: socket.destroy,
      username: account.username,
      password: password,
    );
  }

  /// Initializes an established transport. Use [connect] for TLS connections.
  static Future<ImapSession> openTransport(
    Stream<Uint8List> input, {
    required void Function(List<int>) write,
    required void Function() disconnect,
    required String username,
    required String password,
  }) async {
    final session = ImapSession._(_ImapReader(input), write, disconnect);
    try {
      final user = _quote(username);
      final secret = _quote(password);
      final greeting = await session._reader.line().timeout(_commandTimeout);
      if (RegExp(r'^\* OK\b', caseSensitive: false).hasMatch(greeting)) {
        await session._command(
          'LOGIN $user $secret',
          failure: 'The IMAP server rejected sign-in. Check the username and app password.',
        );
      } else if (!RegExp(
        r'^\* PREAUTH\b',
        caseSensitive: false,
      ).hasMatch(greeting)) {
        throw const ImapException(
          'The server did not accept an IMAP connection.',
        );
      }
      final selected = await session._command(
        'EXAMINE INBOX',
        failure: 'The server could not open the inbox.',
      );
      final validity = RegExp(
        r'\[UIDVALIDITY (\d+)\]',
        caseSensitive: false,
      ).firstMatch(selected.map((reply) => reply.line).join('\n'));
      final id = int.tryParse(validity?[1] ?? '');
      if (id == null || id < 1 || id > _maxUid) {
        throw const ImapException(
          'The server did not provide a valid inbox identifier.',
        );
      }
      session.uidValidity = id;
      return session;
    } on TimeoutException {
      session.close();
      throw const ImapException('The IMAP server stopped responding.');
    } on SocketException {
      session.close();
      throw const ImapException('The IMAP connection was interrupted.');
    } catch (_) {
      session.close();
      rethrow;
    }
  }

  Future<List<int>> search({int? afterUid}) async {
    if ((afterUid ?? 0) >= _maxUid) return [];
    final query = afterUid == null ? 'ALL' : 'UID ${afterUid + 1}:$_maxUid';
    final found = <int>{};
    for (final reply in await _command('UID SEARCH $query')) {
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
    return found.where((uid) => uid > (afterUid ?? 0)).toList()..sort();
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
      result[uid] = MailHeader.parse(uid, bytes);
    }
    return [for (final uid in uids) ?result[uid]];
  }

  Future<MailMessage?> message(int uid) async {
    final sizes = await _command('UID FETCH $uid (UID RFC822.SIZE)');
    final sizeField = RegExp(r'\bRFC822\.SIZE (\d+)\b', caseSensitive: false);
    for (final reply in sizes.where((reply) => _fetch.hasMatch(reply.line))) {
      if (int.tryParse(_uid.firstMatch(reply.line)?[1] ?? '') != uid) continue;
      final bytes = int.tryParse(sizeField.firstMatch(reply.line)?[1] ?? '');
      if (bytes != null && bytes > _maxMessageBytes) {
        throw const ImapMessageTooLarge();
      }
    }
    final replies = await _command(
      'UID FETCH $uid (UID BODY.PEEK[])',
      literalLimit: _maxMessageBytes,
    );
    for (final reply in replies.where((reply) => _fetch.hasMatch(reply.line))) {
      if (int.tryParse(_uid.firstMatch(reply.line)?[1] ?? '') != uid ||
          reply.literals.isEmpty) {
        continue;
      }
      final bytes = reply.literals.first;
      if (bytes == null) throw const ImapMessageTooLarge();
      return Isolate.run(() => MailMessage.parse(uid, bytes));
    }
    return null;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _disconnect();
    _reader.close();
  }

  static String _quote(String value) {
    if (value.contains(RegExp(r'[\x00-\x1F\x7F]'))) {
      throw const ImapException(
        'The IMAP sign-in details contain invalid characters.',
      );
    }
    return '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
  }

  Future<List<_ImapResponse>> _command(
    String command, {
    String failure = 'The server could not complete the IMAP request.',
    int literalLimit = 0,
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
      ).timeout(_commandTimeout);
    } on TimeoutException {
      close();
      throw const ImapException('The IMAP server stopped responding.');
    } on SocketException {
      close();
      throw const ImapException('The IMAP connection was interrupted.');
    } finally {
      _commandRunning = false;
    }
  }

  Future<List<_ImapResponse>> _readCommand(
    String command,
    String failure,
    int literalLimit,
  ) async {
    final tag = 'A${++_tag}';
    _write(utf8.encode('$tag $command\r\n'));
    final literalMarker = RegExp(r'\{(\d+)\+?\}$');
    final responses = <_ImapResponse>[];
    var incomingBytes = 0;
    while (true) {
      var line = await _reader.line();
      incomingBytes += line.length;
      final literals = <Uint8List?>[];
      var marker = literalMarker.firstMatch(line);
      while (marker != null) {
        final size = int.tryParse(marker[1]!);
        if (size == null || size > 32 * 1024 * 1024 - incomingBytes) {
          close();
          throw const ImapException('The IMAP reply exceeds the size limit.');
        }
        incomingBytes += size;
        literals.add(await _reader.bytes(size, retain: size <= literalLimit));
        final continuation = await _reader.line();
        line += continuation;
        incomingBytes += continuation.length;
        marker = literalMarker.firstMatch(continuation);
      }
      if (incomingBytes > 32 * 1024 * 1024 || responses.length > 10000) {
        close();
        throw const ImapException('The IMAP reply exceeds the size limit.');
      }
      responses.add((line: line, literals: literals));

      if (line.startsWith('$tag ')) {
        final status = line.substring(tag.length + 1).split(' ').first;
        if (status.toUpperCase() != 'OK') throw ImapException(failure);
        return responses;
      }
      if (line.toUpperCase().startsWith('* BYE')) {
        close();
        throw const ImapException('The server closed the IMAP connection.');
      }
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
        throw const ImapException('The server closed the IMAP connection.');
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
