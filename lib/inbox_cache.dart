import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'app_log.dart';
import 'mail_content.dart';
import 'workspace.dart';

/// A disposable cache for the inbox UI. Only the server establishes which
/// UIDVALIDITY is current and which UIDs are still in the mailbox.
class InboxCache {
  InboxCache(this._store, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  static const _ttl = Duration(days: 7);
  static const _maxHeaders = 1000;
  static const _maxHeaderBytes = 512 * 1024;
  static const _maxBodyBytes = 100 * 1024 * 1024;
  static const _backgroundHeaderChars = 64 * 1024;
  static const _deleteBatchSize = 20;
  static final _bodyName = RegExp(r'^(\d+)_(\d+)\.json$');

  final CointrailStore _store;
  final DateTime Function() _now;
  final _headerPacks = <String, Future<_HeaderPack?>>{};
  final _validities = <String, int>{};
  final _disconnected = <String>{};

  Future<Directory?>? _directory;
  Future<void> _headerWrites = Future.value();
  Future<void> _bodyWrites = Future.value();
  Future<void>? _maintenance;
  Future<void>? _bodySweep;
  bool _bodySweepRequested = false;

  bool _accepts(String accountId, int validity) =>
      !_disconnected.contains(accountId) &&
      (_validities[accountId] ?? validity) == validity;

  bool _expired(DateTime fetchedAt) => !_now().isBefore(fetchedAt.add(_ttl));

  Future<void> validate(String accountId, int validity) {
    if (_disconnected.contains(accountId)) return Future.value();
    final previous = _validities[accountId];
    if (previous == validity) return Future.value();
    _validities[accountId] = validity;
    var changed = previous != null;
    var hasHeaders = false;
    var headersRemoved = 0;
    final validated = _writeHeaders('validate', () async {
      if (!_accepts(accountId, validity)) return;
      final existing = await _loadHeaders(accountId);
      hasHeaders = existing != null;
      if (existing != null && existing.validity != validity) {
        changed = true;
        headersRemoved = await _discardHeaders(
          accountId,
          existing.entries.length,
        );
      }
    });
    unawaited(
      validated.then((_) async {
        if ((!changed && hasHeaders) || !_accepts(accountId, validity)) return;
        var bodiesRemoved = 0;
        await _writeBodies('invalidate_bodies', () async {
          if (!_accepts(accountId, validity)) return;
          bodiesRemoved = await _removeBodies(
            accountId,
            (storedValidity, _) => storedValidity != validity,
          );
        });
        if (changed || bodiesRemoved > 0) {
          _logRemoved('uidvalidity_changed', headersRemoved, bodiesRemoved);
        }
      }),
    );
    return validated;
  }

  Future<Map<int, MailHeader>> headers(
    String accountId,
    int validity,
    List<int> uids,
  ) async {
    if (!_accepts(accountId, validity) || uids.isEmpty) return {};
    final pack = await _loadHeaders(accountId);
    if (pack == null ||
        pack.validity != validity ||
        !_accepts(accountId, validity)) {
      return {};
    }
    final found = <int, MailHeader>{};
    for (final uid in uids) {
      final entry = pack.entries[uid];
      if (entry != null && !_expired(entry.fetchedAt)) {
        found[uid] = entry.header;
      }
    }
    return found;
  }

  Future<void> saveHeaders(
    String accountId,
    int validity,
    List<MailHeader> headers,
  ) async {
    if (headers.isEmpty) return;
    final fetchedAt = _now();
    await _writeHeaders('save_headers', () async {
      if (!_accepts(accountId, validity)) return;
      final existing = await _loadHeaders(accountId);
      final entries = {
        if (existing?.validity == validity) ...existing!.entries,
        for (final header in headers)
          header.uid: _HeaderEntry(header, fetchedAt),
      };
      await _replaceHeaders(accountId, validity, entries.values);
    });
  }

  Future<MailMessage?> message(String accountId, int validity, int uid) =>
      _guard<MailMessage?>('read_body', null, () async {
        if (!_accepts(accountId, validity)) return null;
        final file = await _bodyFile(accountId, validity, uid);
        if (file == null) return null;
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file || _expired(stat.modified)) {
          return null;
        }
        final message = await _readMessage(await file.readAsBytes());
        if (message.header.uid != uid ||
            !_accepts(accountId, validity) ||
            _expired(stat.modified)) {
          return null;
        }
        return message;
      });

  Future<void> saveMessage(
    String accountId,
    int validity,
    MailMessage message,
  ) async {
    if (!_accepts(accountId, validity)) return;
    final fetchedAt = _now();
    var saved = false;
    await _writeBodies('save_body', () async {
      if (!_accepts(accountId, validity)) return;
      final bytes = await _encodeMessage(message);
      if (bytes.length > _maxBodyBytes || !_accepts(accountId, validity)) {
        return;
      }
      final file = await _bodyFile(accountId, validity, message.header.uid);
      if (file == null) return;
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      try {
        await temporary.writeAsBytes(bytes, flush: true);
        await temporary.setLastModified(fetchedAt);
        await temporary.rename(file.path);
        saved = true;
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    });
    if (saved) unawaited(_sweepMessageCache());
  }

  Future<void> prune(String accountId, int validity, Set<int> liveUids) =>
      _remove(accountId, validity, (uid) => !liveUids.contains(uid));

  Future<void> remove(String accountId, int validity, Iterable<int> uids) {
    final removed = uids.toSet();
    return _remove(accountId, validity, removed.contains);
  }

  Future<void> _remove(
    String accountId,
    int validity,
    bool Function(int uid) matches,
  ) async {
    var headersRemoved = 0;
    var bodiesRemoved = 0;
    await (
      _writeHeaders('remove_headers', () async {
        if (!_accepts(accountId, validity)) return;
        final existing = await _loadHeaders(accountId);
        if (existing?.validity != validity) return;
        final remaining = existing!.entries.values
            .where((entry) => !matches(entry.header.uid))
            .toList();
        headersRemoved = existing.entries.length - remaining.length;
        if (headersRemoved > 0) {
          await _replaceHeaders(accountId, validity, remaining);
        }
      }),
      _writeBodies('remove_bodies', () async {
        if (!_accepts(accountId, validity)) return;
        bodiesRemoved = await _removeBodies(
          accountId,
          (storedValidity, uid) => storedValidity == validity && matches(uid),
        );
      }),
    ).wait;
    if (headersRemoved + bodiesRemoved > 0) {
      _logRemoved('messages_removed', headersRemoved, bodiesRemoved);
    }
  }

  Future<void> disconnect(String accountId) async {
    _disconnected.add(accountId);
    _validities.remove(accountId);
    var headersRemoved = 0;
    var bodiesRemoved = 0;
    await (
      _writeHeaders('disconnect_headers', () async {
        final pack = await _loadHeaders(accountId);
        headersRemoved = await _discardHeaders(
          accountId,
          pack?.entries.length ?? 0,
        );
        _headerPacks.remove(accountId);
      }),
      _writeBodies('disconnect_bodies', () async {
        final directory = await _accountDirectory(accountId);
        if (directory == null || !await directory.exists()) return;
        bodiesRemoved = await directory.list(followLinks: false).length;
        await directory.delete(recursive: true);
      }),
    ).wait;
    _logRemoved('mailbox_disconnected', headersRemoved, bodiesRemoved);
  }

  Future<void> maintain(Iterable<String> accountIds) {
    if (_maintenance case final running?) return running;
    final accounts = accountIds.toList();
    return _maintenance = _maintain(accounts).whenComplete(() {
      _maintenance = null;
    });
  }

  Future<void> _maintain(List<String> accountIds) async {
    var headersRemoved = 0;
    for (final accountId in accountIds) {
      await _writeHeaders('cleanup_headers', () async {
        if (_disconnected.contains(accountId)) return;
        final existing = await _loadHeaders(accountId);
        if (existing == null) return;
        final fresh = existing.entries.values
            .where((entry) => !_expired(entry.fetchedAt))
            .toList();
        if (fresh.length == existing.entries.length) return;
        headersRemoved += existing.entries.length - fresh.length;
        await _replaceHeaders(accountId, existing.validity, fresh);
      });
    }
    if (headersRemoved > 0) _logRemoved('expired', headersRemoved, 0);
    await _sweepMessageCache();
  }

  Future<_HeaderPack?> _loadHeaders(String accountId) =>
      _headerPacks.putIfAbsent(accountId, () async {
        try {
          final raw = await _store.inboxHeaders(accountId);
          if (raw == null) return null;
          return raw.length < _backgroundHeaderChars
              ? _HeaderPack.decode(raw)
              : await _decodeHeaderPack(raw);
        } catch (error, stack) {
          _headerPacks.remove(accountId);
          _reportFailure('read_headers', error, stack);
          return null;
        }
      });

  Future<int> _discardHeaders(String accountId, int count) async {
    _headerPacks[accountId] = Future.value(null);
    return _guard('invalidate_headers', 0, () async {
      await _store.deleteInboxHeaders(accountId);
      return count;
    });
  }

  Future<void> _replaceHeaders(
    String accountId,
    int validity,
    Iterable<_HeaderEntry> entries,
  ) async {
    final cutoff = _now().subtract(_ttl);
    final fresh = entries
        .where((entry) => entry.fetchedAt.isAfter(cutoff))
        .toList();
    if (fresh.isEmpty) {
      _headerPacks[accountId] = Future.value(null);
      await _store.deleteInboxHeaders(accountId);
      return;
    }
    var estimatedChars = 0;
    for (final entry in fresh) {
      estimatedChars +=
          100 + entry.header.sender.length + entry.header.subject.length;
    }
    final (pack, encoded) = estimatedChars >= _backgroundHeaderChars
        ? await _encodeHeaderPack(validity, fresh)
        : _prepareHeaderPack(validity, fresh);
    _headerPacks[accountId] = Future.value(pack);
    await _store.saveInboxHeaders(accountId, encoded);
  }

  Future<Directory?> _bodyDirectory() async {
    if (_directory case final existing?) return existing;
    try {
      return await (_directory = _store.inboxCacheDirectory().then(
        (path) => path == null ? null : Directory(path),
      ));
    } catch (_) {
      _directory = null;
      rethrow;
    }
  }

  Future<Directory?> _accountDirectory(String accountId) async {
    final root = await _bodyDirectory();
    if (root == null) return null;
    final name = base64Url.encode(utf8.encode(accountId));
    return Directory('${root.path}/mailbox-$name');
  }

  Future<File?> _bodyFile(String accountId, int validity, int uid) async {
    final directory = await _accountDirectory(accountId);
    return directory == null
        ? null
        : File('${directory.path}/${validity}_$uid.json');
  }

  Future<int> _removeBodies(
    String accountId,
    bool Function(int validity, int uid) matches,
  ) async {
    final directory = await _accountDirectory(accountId);
    if (directory == null || !await directory.exists()) return 0;
    var removed = 0;
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File) continue;
      final match = _bodyName.firstMatch(file.uri.pathSegments.last);
      if (match != null &&
          matches(int.parse(match[1]!), int.parse(match[2]!))) {
        await file.delete();
        removed++;
      }
    }
    return removed;
  }

  Future<void> _sweepMessageCache() {
    _bodySweepRequested = true;
    return _bodySweep ??= _runBodySweeps();
  }

  Future<void> _runBodySweeps() async {
    try {
      while (_bodySweepRequested) {
        _bodySweepRequested = false;
        await _guard('cleanup_bodies', null, _sweepBodies);
      }
    } finally {
      _bodySweep = null;
    }
  }

  Future<void> _sweepBodies() async {
    final root = await _bodyDirectory();
    if (root == null || !await root.exists()) return;
    final old = <({File file, DateTime modified, int size})>[];
    final fresh = <({File file, DateTime modified, int size})>[];
    var bytes = 0;
    await for (final file in root.list(recursive: true, followLinks: false)) {
      if (file is! File) continue;
      final name = file.uri.pathSegments.last;
      final body = _bodyName.hasMatch(name);
      if (!body && !name.endsWith('.json.tmp')) continue;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final entry = (file: file, modified: stat.modified, size: stat.size);
      if (_expired(stat.modified)) {
        old.add(entry);
      } else if (body) {
        bytes += stat.size;
        fresh.add(entry);
      }
    }
    if (bytes > _maxBodyBytes) {
      fresh.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in fresh) {
        if (bytes <= _maxBodyBytes) break;
        old.add(entry);
        bytes -= entry.size;
      }
    }
    var removed = 0;
    for (var start = 0; start < old.length; start += _deleteBatchSize) {
      await _writeBodies('cleanup_body_batch', () async {
        for (final entry in old.skip(start).take(_deleteBatchSize)) {
          final current = await entry.file.stat();
          if (current.type == FileSystemEntityType.file &&
              current.modified == entry.modified &&
              current.size == entry.size) {
            await entry.file.delete();
            removed++;
          }
        }
      });
    }
    if (removed > 0) _logRemoved('expired_or_over_budget', 0, removed);
  }

  Future<void> _writeHeaders(
    String operation,
    Future<void> Function() action,
  ) => _headerWrites = _headerWrites.then(
    (_) => _guard(operation, null, action),
  );

  Future<void> _writeBodies(String operation, Future<void> Function() action) =>
      _bodyWrites = _bodyWrites.then((_) => _guard(operation, null, action));

  Future<T> _guard<T>(
    String operation,
    T fallback,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } catch (error, stack) {
      _reportFailure(operation, error, stack);
      return fallback;
    }
  }

  void _reportFailure(String operation, Object error, StackTrace stack) {
    AppLog.error('inbox.cache_failed', error, stack, {'operation': operation});
  }

  void _logRemoved(String reason, int headers, int bodies) {
    AppLog.info('inbox.cache_pruned', {
      'reason': reason,
      'headers': headers,
      'bodies': bodies,
    });
  }
}

Future<_HeaderPack> _decodeHeaderPack(String raw) =>
    Isolate.run(() => _HeaderPack.decode(raw));

Future<(_HeaderPack, String)> _encodeHeaderPack(
  int validity,
  List<_HeaderEntry> entries,
) => Isolate.run(() => _prepareHeaderPack(validity, entries));

(_HeaderPack, String) _prepareHeaderPack(
  int validity,
  List<_HeaderEntry> entries,
) {
  entries.sort((a, b) {
    final time = b.fetchedAt.compareTo(a.fetchedAt);
    return time != 0 ? time : b.header.uid.compareTo(a.header.uid);
  });
  final prefix = '{"validity":$validity,"headers":[';
  final retained = <int, _HeaderEntry>{};
  var bytes = prefix.length + 2;
  for (final entry in entries) {
    if (retained.length == InboxCache._maxHeaders) break;
    final size = entry.encodedBytes + (retained.isEmpty ? 0 : 1);
    if (bytes + size > InboxCache._maxHeaderBytes) continue;
    bytes += size;
    retained[entry.header.uid] = entry;
  }
  final jsonEntries = retained.values.map((entry) => entry.encoded).join(',');
  return (_HeaderPack(validity, retained), '$prefix$jsonEntries]}');
}

class _HeaderPack {
  const _HeaderPack(this.validity, this.entries);

  factory _HeaderPack.decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final entries = <int, _HeaderEntry>{};
    for (final item in json['headers'] as List<dynamic>) {
      final row = item as Map<String, dynamic>;
      final header = _decodeHeader(row);
      entries[header.uid] = _HeaderEntry(
        header,
        DateTime.fromMillisecondsSinceEpoch(row['fetchedAt'] as int),
      );
    }
    return _HeaderPack(json['validity'] as int, entries);
  }

  final int validity;
  final Map<int, _HeaderEntry> entries;
}

class _HeaderEntry {
  _HeaderEntry(this.header, this.fetchedAt);

  final MailHeader header;
  final DateTime fetchedAt;

  late final encoded = jsonEncode({
    ..._encodeHeader(header),
    'fetchedAt': fetchedAt.millisecondsSinceEpoch,
  });
  late final encodedBytes = utf8.encode(encoded).length;
}

Map<String, Object?> _encodeHeader(MailHeader header) => {
  'uid': header.uid,
  'sender': header.sender,
  'subject': header.subject,
  'date': header.date?.millisecondsSinceEpoch,
  'sentOffsetMinutes': header.sentOffsetMinutes,
};

MailHeader _decodeHeader(Map<String, dynamic> row) => MailHeader(
  uid: row['uid'] as int,
  sender: row['sender'] as String,
  subject: row['subject'] as String,
  date: switch (row['date']) {
    final int timestamp => DateTime.fromMillisecondsSinceEpoch(
      timestamp,
      isUtc: true,
    ),
    _ => null,
  },
  sentOffsetMinutes: row['sentOffsetMinutes'] as int?,
);

Future<Uint8List> _encodeMessage(MailMessage message) => Isolate.run(
  () => utf8.encode(
    jsonEncode({
      'header': _encodeHeader(message.header),
      'body': message.body,
      'hash': message.hash,
    }),
  ),
);

Future<MailMessage> _readMessage(Uint8List bytes) => Isolate.run(() {
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  return MailMessage(
    header: _decodeHeader(json['header'] as Map<String, dynamic>),
    body: json['body'] as String,
    hash: json['hash'] as String,
  );
});
