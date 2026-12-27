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
  InboxCache(this._store, {DateTime Function()? now, this.shared = false})
    : _now = now ?? DateTime.now;

  static const pageSize = 20;
  static const _ttl = Duration(days: 7);
  static const _maxHeaders = 1000;
  static const _maxHeaderBytes = 512 * 1024;
  static const _maxBodyBytes = 100 * 1024 * 1024;
  static const _backgroundHeaderChars = 64 * 1024;
  static const _deleteBatchSize = 20;
  static final _bodyName = RegExp(r'^(\d+)_(\d+)\.json$');

  final CointrailStore _store;
  final DateTime Function() _now;
  // Engines share the persisted cache. Callers serialize each mailbox's live
  // operations, and readers always load the latest committed row.
  final bool shared;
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
      (shared || (_validities[accountId] ?? validity) == validity);

  bool _expired(DateTime fetchedAt) => !_now().isBefore(fetchedAt.add(_ttl));

  Future<void> validate(String accountId, int validity) {
    if (_disconnected.contains(accountId)) return Future.value();
    final previous = _validities[accountId];
    if (!shared && previous == validity) return Future.value();
    _validities[accountId] = validity;
    var changed = previous != null && previous != validity;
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
    final invalidated = validated.then((_) async {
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
    });
    if (shared) return invalidated;
    unawaited(invalidated);
    return validated;
  }

  /// The last complete unfiltered mailbox listing, in newest-first order.
  Future<({int validity, List<int> uids, int? syncedThrough})?> index(
    String accountId, {
    bool allowExpired = false,
  }) async {
    final pack = await _loadHeaders(accountId);
    final index = pack?.index;
    if (_disconnected.contains(accountId) ||
        index == null ||
        (!allowExpired && _expired(index.fetchedAt))) {
      return null;
    }
    return (
      validity: pack!.validity,
      uids: index.uids,
      syncedThrough: index.syncedThrough,
    );
  }

  /// A page assembled from one durable snapshot, so its counts and rows agree.
  Future<({int validity, List<int> uids, List<MailHeader> headers})?>
  indexedPage(String accountId, int offset, int limit) async {
    final pack = await _loadHeaders(accountId);
    final index = pack?.index;
    if (_disconnected.contains(accountId) ||
        index == null ||
        _expired(index.fetchedAt) ||
        (offset != 0 && offset >= index.uids.length)) {
      return null;
    }
    final headers = <MailHeader>[];
    for (final uid in index.uids.skip(offset).take(limit)) {
      final entry = pack!.entries[uid];
      if (entry == null || _expired(entry.fetchedAt)) return null;
      headers.add(entry.header);
    }
    return (validity: pack!.validity, uids: index.uids, headers: headers);
  }

  Future<void> saveIndex(
    String accountId,
    int validity,
    List<int> uids, {
    int? syncedThrough,
  }) {
    final fetchedAt = _now();
    final ordered = List<int>.unmodifiable(uids);
    return _writeHeaders('save_index', () async {
      if (!_accepts(accountId, validity)) return;
      final stored = await _loadHeaders(accountId);
      final previous = stored?.validity == validity ? stored : null;
      final previousWatermark = previous?.index?.syncedThrough;
      // A foreground listing only fetched its visible page. Its highest UID
      // does not establish how far the worker processed new headers.
      final watermark = switch ((previousWatermark, syncedThrough)) {
        (final int previous, final int current) when previous > current =>
          previous,
        (_, final int current) => current,
        (final previous, null) => previous,
      };
      await _replaceHeaders(
        accountId,
        validity,
        previous?.entries.values ?? [],
        index: _InboxIndex(ordered, fetchedAt, watermark),
      );
    });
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
      final stored = await _loadHeaders(accountId);
      final existing = stored?.validity == validity ? stored : null;
      final entries = {
        ...?existing?.entries,
        for (final header in headers)
          header.uid: _HeaderEntry(header, fetchedAt),
      };
      await _replaceHeaders(
        accountId,
        validity,
        entries.values,
        index: existing?.index,
      );
    });
  }

  Future<MailMessage?> message(String accountId, int validity, int uid) =>
      _guard<MailMessage?>('read_body', null, () async {
        if (!_accepts(accountId, validity)) return null;
        if (shared) {
          final pack = await _loadHeaders(accountId);
          if (pack != null && pack.validity != validity) return null;
        }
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
        final index = existing.index;
        final retainedUids = index?.uids.where((uid) => !matches(uid)).toList();
        if (headersRemoved > 0 || retainedUids?.length != index?.uids.length) {
          await _replaceHeaders(
            accountId,
            validity,
            remaining,
            index: index == null
                ? null
                : _InboxIndex(
                    retainedUids!,
                    index.fetchedAt,
                    index.syncedThrough,
                  ),
          );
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
    // Shared rows are trimmed by writes inside the mailbox lock. Expired
    // entries remain unreadable if maintenance runs before the next write.
    if (shared) {
      await _sweepMessageCache();
      return;
    }
    for (final accountId in accountIds) {
      await _writeHeaders('cleanup_headers', () async {
        if (_disconnected.contains(accountId)) return;
        final existing = await _loadHeaders(accountId);
        if (existing == null) return;
        final fresh = existing.entries.values
            .where((entry) => !_expired(entry.fetchedAt))
            .toList();
        final index = existing.index;
        if (fresh.length == existing.entries.length &&
            (index == null || !_expired(index.fetchedAt))) {
          return;
        }
        headersRemoved += existing.entries.length - fresh.length;
        await _replaceHeaders(
          accountId,
          existing.validity,
          fresh,
          index: index != null && !_expired(index.fetchedAt) ? index : null,
        );
      });
    }
    if (headersRemoved > 0) _logRemoved('expired', headersRemoved, 0);
    await _sweepMessageCache();
  }

  Future<_HeaderPack?> _loadHeaders(String accountId) => shared
      ? _readHeaders(accountId)
      : _headerPacks.putIfAbsent(accountId, () => _readHeaders(accountId));

  Future<_HeaderPack?> _readHeaders(String accountId) async {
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
  }

  Future<int> _discardHeaders(String accountId, int count) async {
    if (!shared) _headerPacks[accountId] = Future.value(null);
    return _guard('invalidate_headers', 0, () async {
      await _store.deleteInboxHeaders(accountId);
      return count;
    });
  }

  Future<void> _replaceHeaders(
    String accountId,
    int validity,
    Iterable<_HeaderEntry> entries, {
    _InboxIndex? index,
  }) async {
    final cutoff = _now().subtract(_ttl);
    final fresh = entries
        .where((entry) => entry.fetchedAt.isAfter(cutoff))
        .toList();
    if (fresh.isEmpty && index == null) {
      if (!shared) _headerPacks[accountId] = Future.value(null);
      await _store.deleteInboxHeaders(accountId);
      return;
    }
    var estimatedChars = 0;
    for (final entry in fresh) {
      estimatedChars +=
          100 + entry.header.sender.length + entry.header.subject.length;
    }
    final (
      pack,
      encoded,
    ) = estimatedChars + (index?.uids.length ?? 0) * 6 >= _backgroundHeaderChars
        ? await _encodeHeaderPack(validity, fresh, index)
        : _prepareHeaderPack(validity, fresh, index);
    if (!shared) _headerPacks[accountId] = Future.value(pack);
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
  _InboxIndex? index,
) => Isolate.run(() => _prepareHeaderPack(validity, entries, index));

(_HeaderPack, String) _prepareHeaderPack(
  int validity,
  List<_HeaderEntry> entries,
  _InboxIndex? index,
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
  final indexField = index == null ? '' : ',"index":${index.encoded}';
  return (
    _HeaderPack(validity, retained, index),
    '$prefix$jsonEntries]$indexField}',
  );
}

class _HeaderPack {
  const _HeaderPack(this.validity, this.entries, this.index);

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
    final index = json['index'] as Map<String, dynamic>?;
    return _HeaderPack(
      json['validity'] as int,
      entries,
      index == null
          ? null
          : _InboxIndex(
              (index['uids'] as List<dynamic>).cast<int>(),
              DateTime.fromMillisecondsSinceEpoch(index['fetchedAt'] as int),
              index['syncedThrough'] as int?,
            ),
    );
  }

  final int validity;
  final Map<int, _HeaderEntry> entries;
  final _InboxIndex? index;
}

class _InboxIndex {
  _InboxIndex(List<int> uids, this.fetchedAt, this.syncedThrough)
    : uids = List.unmodifiable(uids);

  final List<int> uids;
  final DateTime fetchedAt;
  final int? syncedThrough;

  late final encoded = jsonEncode({
    'uids': uids,
    'fetchedAt': fetchedAt.millisecondsSinceEpoch,
    'syncedThrough': ?syncedThrough,
  });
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
