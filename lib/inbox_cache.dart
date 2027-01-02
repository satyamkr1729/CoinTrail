import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'app_log.dart';
import 'mail_content.dart';
import 'workspace.dart';

/// A disposable cache of mailbox listings, headers, and message previews.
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
  static final _bodyName = RegExp(r'^([A-Za-z0-9_-]+=*)\.json$');

  final CointrailStore _store;
  final DateTime Function() _now;
  // Engines share the persisted cache. Callers serialize each mailbox's live
  // operations, and readers always load the latest committed row.
  final bool shared;
  final _headerPacks = <String, Future<_HeaderPack?>>{};
  final _generations = <String, String>{};
  final _disconnected = <String>{};

  Future<Directory?>? _directory;
  Future<void> _headerWrites = Future.value();
  Future<void> _bodyWrites = Future.value();
  Future<void>? _maintenance;
  Future<void>? _bodySweep;
  bool _bodySweepRequested = false;

  bool _accepts(String accountId, String generation) =>
      !_disconnected.contains(accountId) &&
      (shared || (_generations[accountId] ?? generation) == generation);

  bool _expired(DateTime fetchedAt) => !_now().isBefore(fetchedAt.add(_ttl));

  Future<void> validate(String accountId, String generation) {
    if (_disconnected.contains(accountId)) return Future.value();
    final previous = _generations[accountId];
    if (!shared && previous == generation) return Future.value();
    _generations[accountId] = generation;
    var changed = previous != null && previous != generation;
    var hasHeaders = false;
    var headersRemoved = 0;
    final validated = _writeHeaders('validate', () async {
      if (!_accepts(accountId, generation)) return;
      final existing = await _loadHeaders(accountId);
      hasHeaders = existing != null;
      if (existing != null && existing.generation != generation) {
        changed = true;
        headersRemoved = await _discardHeaders(
          accountId,
          existing.entries.length,
        );
      }
    });
    final invalidated = validated.then((_) async {
      if ((!changed && hasHeaders) || !_accepts(accountId, generation)) return;
      var bodiesRemoved = 0;
      await _writeBodies('invalidate_bodies', () async {
        if (!_accepts(accountId, generation)) return;
        bodiesRemoved = await _removeBodies(
          accountId,
          (storedGeneration, _) => storedGeneration != generation,
        );
      });
      if (changed || bodiesRemoved > 0) {
        _logRemoved(
          'mailbox_generation_changed',
          headersRemoved,
          bodiesRemoved,
        );
      }
    });
    if (shared) return invalidated;
    unawaited(invalidated);
    return validated;
  }

  /// The last complete unfiltered mailbox listing, in newest-first order.
  Future<({String generation, List<String> ids})?> index(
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
    return (generation: pack!.generation, ids: index.ids);
  }

  /// A page assembled from one durable snapshot, so its counts and rows agree.
  Future<({String generation, List<String> ids, List<MailHeader> headers})?>
  indexedPage(String accountId, int offset, int limit) async {
    final pack = await _loadHeaders(accountId);
    final index = pack?.index;
    if (_disconnected.contains(accountId) ||
        index == null ||
        _expired(index.fetchedAt) ||
        (offset != 0 && offset >= index.ids.length)) {
      return null;
    }
    final headers = <MailHeader>[];
    for (final id in index.ids.skip(offset).take(limit)) {
      final entry = pack!.entries[id];
      if (entry == null || _expired(entry.fetchedAt)) return null;
      headers.add(entry.header);
    }
    return (generation: pack!.generation, ids: index.ids, headers: headers);
  }

  Future<void> saveIndex(
    String accountId,
    String generation,
    List<String> ids,
  ) {
    final fetchedAt = _now();
    final ordered = List<String>.unmodifiable(ids);
    return _writeHeaders('save_index', () async {
      if (!_accepts(accountId, generation)) return;
      final stored = await _loadHeaders(accountId);
      final previous = stored?.generation == generation ? stored : null;
      await _replaceHeaders(
        accountId,
        generation,
        previous?.entries.values ?? [],
        index: _InboxIndex(ordered, fetchedAt),
      );
    });
  }

  Future<Map<String, MailHeader>> headers(
    String accountId,
    String generation,
    List<String> ids,
  ) async {
    if (!_accepts(accountId, generation) || ids.isEmpty) return {};
    final pack = await _loadHeaders(accountId);
    if (pack == null ||
        pack.generation != generation ||
        !_accepts(accountId, generation)) {
      return {};
    }
    final found = <String, MailHeader>{};
    for (final id in ids) {
      final entry = pack.entries[id];
      if (entry != null && !_expired(entry.fetchedAt)) {
        found[id] = entry.header;
      }
    }
    return found;
  }

  Future<void> saveHeaders(
    String accountId,
    String generation,
    List<MailHeader> headers,
  ) async {
    if (headers.isEmpty) return;
    final fetchedAt = _now();
    await _writeHeaders('save_headers', () async {
      if (!_accepts(accountId, generation)) return;
      final stored = await _loadHeaders(accountId);
      final existing = stored?.generation == generation ? stored : null;
      final entries = {
        ...?existing?.entries,
        for (final header in headers)
          header.id!: _HeaderEntry(header, fetchedAt),
      };
      await _replaceHeaders(
        accountId,
        generation,
        entries.values,
        index: existing?.index,
      );
    });
  }

  Future<MailMessage?> message(
    String accountId,
    String generation,
    String id,
  ) => _guard<MailMessage?>('read_body', null, () async {
    if (!_accepts(accountId, generation)) return null;
    if (shared) {
      final pack = await _loadHeaders(accountId);
      if (pack != null && pack.generation != generation) return null;
    }
    final file = await _bodyFile(accountId, generation, id);
    if (file == null) return null;
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file || _expired(stat.modified)) {
      return null;
    }
    final message = await _readMessage(await file.readAsBytes());
    if (message == null) {
      AppLog.info('inbox.cached_message_outdated');
      return null;
    }
    if (message.header.id != id ||
        !_accepts(accountId, generation) ||
        _expired(stat.modified)) {
      return null;
    }
    return message;
  });

  Future<void> saveMessage(
    String accountId,
    String generation,
    MailMessage message,
  ) async {
    if (!_accepts(accountId, generation)) return;
    final fetchedAt = _now();
    var saved = false;
    await _writeBodies('save_body', () async {
      if (!_accepts(accountId, generation)) return;
      final bytes = await _encodeMessage(message);
      if (bytes.length > _maxBodyBytes || !_accepts(accountId, generation)) {
        return;
      }
      final file = await _bodyFile(accountId, generation, message.header.id!);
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

  Future<void> prune(
    String accountId,
    String generation,
    Set<String> liveUids,
  ) => _remove(accountId, generation, (id) => !liveUids.contains(id));

  Future<void> remove(
    String accountId,
    String generation,
    Iterable<String> ids,
  ) {
    final removed = ids.toSet();
    return _remove(accountId, generation, removed.contains);
  }

  Future<void> _remove(
    String accountId,
    String generation,
    bool Function(String id) matches,
  ) async {
    var headersRemoved = 0;
    var bodiesRemoved = 0;
    await (
      _writeHeaders('remove_headers', () async {
        if (!_accepts(accountId, generation)) return;
        final existing = await _loadHeaders(accountId);
        if (existing?.generation != generation) return;
        final remaining = existing!.entries.values
            .where((entry) => !matches(entry.header.id!))
            .toList();
        headersRemoved = existing.entries.length - remaining.length;
        final index = existing.index;
        final retainedUids = index?.ids.where((id) => !matches(id)).toList();
        if (headersRemoved > 0 || retainedUids?.length != index?.ids.length) {
          await _replaceHeaders(
            accountId,
            generation,
            remaining,
            index: index == null
                ? null
                : _InboxIndex(retainedUids!, index.fetchedAt),
          );
        }
      }),
      _writeBodies('remove_bodies', () async {
        if (!_accepts(accountId, generation)) return;
        bodiesRemoved = await _removeBodies(
          accountId,
          (storedGeneration, id) =>
              storedGeneration == generation && matches(id),
        );
      }),
    ).wait;
    if (headersRemoved + bodiesRemoved > 0) {
      _logRemoved('messages_removed', headersRemoved, bodiesRemoved);
    }
  }

  void allowAccount(String accountId) => _disconnected.remove(accountId);

  Future<void> disconnect(String accountId) async {
    _disconnected.add(accountId);
    _generations.remove(accountId);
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
          existing.generation,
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
    String generation,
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
    ) = estimatedChars + (index?.ids.length ?? 0) * 6 >= _backgroundHeaderChars
        ? await _encodeHeaderPack(generation, fresh, index)
        : _prepareHeaderPack(generation, fresh, index);
    if (!shared) _headerPacks[accountId] = Future.value(pack);
    await _store.saveInboxHeaders(accountId, encoded);
  }

  Future<Directory?> _bodyDirectory() async {
    if (_directory case final existing?) return existing;
    try {
      return await (_directory = _store.inboxCacheDirectory().then(
        (path) => path == null ? null : Directory('$path/providers'),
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

  Future<File?> _bodyFile(
    String accountId,
    String generation,
    String id,
  ) async {
    final directory = await _accountDirectory(accountId);
    return directory == null
        ? null
        : File(
            '${directory.path}/${base64Url.encode(utf8.encode(jsonEncode([generation, id])))}.json',
          );
  }

  Future<int> _removeBodies(
    String accountId,
    bool Function(String generation, String id) matches,
  ) async {
    final directory = await _accountDirectory(accountId);
    if (directory == null || !await directory.exists()) return 0;
    var removed = 0;
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File) continue;
      final match = _bodyName.firstMatch(file.uri.pathSegments.last);
      if (match == null) continue;
      final identity =
          jsonDecode(utf8.decode(base64Url.decode(match[1]!))) as List;
      if (matches(identity[0] as String, identity[1] as String)) {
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
  String generation,
  List<_HeaderEntry> entries,
  _InboxIndex? index,
) => Isolate.run(() => _prepareHeaderPack(generation, entries, index));

(_HeaderPack, String) _prepareHeaderPack(
  String generation,
  List<_HeaderEntry> entries,
  _InboxIndex? index,
) {
  entries.sort((a, b) {
    final time = b.fetchedAt.compareTo(a.fetchedAt);
    return time != 0 ? time : b.header.id!.compareTo(a.header.id!);
  });
  final prefix = '{"generation":${jsonEncode(generation)},"headers":[';
  final retained = <String, _HeaderEntry>{};
  var bytes = prefix.length + 2;
  for (final entry in entries) {
    if (retained.length == InboxCache._maxHeaders) break;
    final size = entry.encodedBytes + (retained.isEmpty ? 0 : 1);
    if (bytes + size > InboxCache._maxHeaderBytes) continue;
    bytes += size;
    retained[entry.header.id!] = entry;
  }
  final jsonEntries = retained.values.map((entry) => entry.encoded).join(',');
  final indexField = index == null ? '' : ',"index":${index.encoded}';
  return (
    _HeaderPack(generation, retained, index),
    '$prefix$jsonEntries]$indexField}',
  );
}

class _HeaderPack {
  const _HeaderPack(this.generation, this.entries, this.index);

  factory _HeaderPack.decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final entries = <String, _HeaderEntry>{};
    for (final item in json['headers'] as List<dynamic>) {
      final row = item as Map<String, dynamic>;
      final header = _decodeHeader(row);
      entries[header.id!] = _HeaderEntry(
        header,
        DateTime.fromMillisecondsSinceEpoch(row['fetchedAt'] as int),
      );
    }
    final index = json['index'] as Map<String, dynamic>?;
    return _HeaderPack(
      json['generation'] as String,
      entries,
      index == null
          ? null
          : _InboxIndex(
              (index['ids'] as List<dynamic>).cast<String>(),
              DateTime.fromMillisecondsSinceEpoch(index['fetchedAt'] as int),
            ),
    );
  }

  final String generation;
  final Map<String, _HeaderEntry> entries;
  final _InboxIndex? index;
}

class _InboxIndex {
  _InboxIndex(List<String> ids, this.fetchedAt) : ids = List.unmodifiable(ids);

  final List<String> ids;
  final DateTime fetchedAt;

  late final encoded = jsonEncode({
    'ids': ids,
    'fetchedAt': fetchedAt.millisecondsSinceEpoch,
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
  'id': header.id,
  'sender': header.sender,
  'subject': header.subject,
  'date': header.date?.millisecondsSinceEpoch,
  'sentOffsetMinutes': header.sentOffsetMinutes,
  'receivedAt': ?header.receivedAt?.millisecondsSinceEpoch,
};

MailHeader _decodeHeader(Map<String, dynamic> row) => MailHeader(
  id: row['id'] as String,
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
  receivedAt: switch (row['receivedAt']) {
    final int value => DateTime.fromMillisecondsSinceEpoch(value, isUtc: true),
    _ => null,
  },
);

// Increase this when the text that MailMessage.parse produces changes, so that
// cached messages are downloaded and converted again.
const _messageFormat = 3;

Future<Uint8List> _encodeMessage(MailMessage message) => Isolate.run(
  () => utf8.encode(
    jsonEncode({
      'format': _messageFormat,
      'header': _encodeHeader(message.header),
      'body': message.body,
      'hash': message.hash,
    }),
  ),
);

/// Returns null when [bytes] hold text from an older converter.
Future<MailMessage?> _readMessage(Uint8List bytes) => Isolate.run(() {
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  if (json['format'] != _messageFormat) return null;
  return MailMessage(
    header: _decodeHeader(json['header'] as Map<String, dynamic>),
    body: json['body'] as String,
    hash: json['hash'] as String,
  );
});
