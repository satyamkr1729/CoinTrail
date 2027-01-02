import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:mime/mime.dart';
import 'package:uuid/uuid.dart';

import 'app_log.dart';
import 'mail_content.dart';
import 'mailbox.dart';

typedef GmailAccessToken = Future<String> Function({String? rejectedToken});

typedef GmailHttpResponse = ({int status, String? contentType, Uint8List body});

typedef GmailHttpTransport = Future<GmailHttpResponse> Function(
  String method,
  Uri uri, {
  required String accessToken,
  required int maxBytes,
  String? body,
  String? contentType,
});

class GmailException implements Exception {
  const GmailException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// Tracks the quota that one Gmail user has spent, across sessions.
class GmailQuota {
  GmailQuota({Duration Function()? elapsed})
    : _elapsed = elapsed ?? _startClock();

  // Gmail's limit for one user of one Google Cloud project.
  static const _limit = 6000;
  static const _spreadLimit = 5000;
  static const _window = Duration(minutes: 1);

  final Duration Function() _elapsed;
  final _uses = <({Duration at, int units})>[];

  static Duration Function() _startClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsed;
  }

  /// Reserves [units] and returns how long to wait before spending them. With
  /// [spread], requests are spaced evenly instead of sent until the limit.
  Duration reserve(int units, {bool spread = false}) {
    final now = _elapsed();
    _uses.removeWhere((use) => now - use.at >= _window);
    var at = now;
    if (_uses.lastOrNull case final last?) {
      final next = spread
          ? last.at + _window * (last.units / _spreadLimit)
          : last.at;
      if (next > at) at = next;
    }
    var used = _uses.fold(0, (total, use) => total + use.units);
    for (final use in _uses) {
      if (used + units <= _limit) break;
      used -= use.units;
      if (use.at + _window > at) at = use.at + _window;
    }
    _uses.add((at: at, units: units));
    return at - now;
  }
}

typedef _Metadata = ({MailHeader header, int? size, bool inInbox});

class GmailSession implements MailboxSession {
  GmailSession.open({
    required this._getToken,
    GmailHttpTransport? transport,
    Future<void> Function(Duration)? wait,
    GmailQuota? quota,
    this.spreadRequests = false,
  }) : _transport = transport,
       _wait = wait ?? Future<void>.delayed,
       _quota = quota ?? GmailQuota(),
       _client = transport == null
           ? (HttpClient()..connectionTimeout = const Duration(seconds: 12))
           : null;

  static const _host = 'gmail.googleapis.com';
  static const _inbox = 'INBOX';
  static const _metadataBatchSize = 50;
  static const _senderGroupSize = 20;
  static const _maxMetadataEntries = 1000;
  static const _maxMessageBytes = 10 * 1024 * 1024;
  static const _targetGroupBytes = 4 * 1024 * 1024;
  // Groups up to ten messages whose sizes haven't been read.
  static const _unknownMessageBytes = _targetGroupBytes ~/ 10;
  static const _maxRawResponseBytes = (_maxMessageBytes + 2) ~/ 3 * 4 + 4096;
  static const _maxBatchResponseBytes = 24 * 1024 * 1024;
  static const _maxJsonBytes = 8 * 1024 * 1024;
  static const _timeout = Duration(seconds: 45);
  static const _retryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 16),
    Duration(seconds: 32),
  ];
  static const _connectionRetries = 3;
  static final _senderAddress = RegExp(r'^[a-z0-9._+-]+@[a-z0-9.-]+$');
  static final _whitespace = RegExp(r'\s+');
  static final _headerNewline = RegExp(r'[\r\n]+[\t ]*');
  static final _contentId = RegExp(r'^<response-(\d+)>$');
  static final _statusLine = RegExp(r'^HTTP/\d(?:\.\d)? (\d{3})(?: |$)');
  static final _rateLimitReason = RegExp(
    'rateLimitExceeded',
    caseSensitive: false,
  );

  final GmailAccessToken _getToken;
  final GmailHttpTransport? _transport;
  final Future<void> Function(Duration) _wait;
  final GmailQuota _quota;

  /// Spaces requests evenly, for long work that runs beside other tasks.
  final bool spreadRequests;
  final HttpClient? _client;
  final _closed = Completer<void>();
  final _metadata = <String, _Metadata>{};
  String? _token;

  @override
  String get generation => 'gmail';

  Future<({String email, String historyId})> profile() async {
    final profile = await _object(_uri(['profile']), 'profile');
    return (
      email: _requiredString(profile, 'emailAddress'),
      historyId: _requiredString(profile, 'historyId'),
    );
  }

  @override
  Future<List<String>> list({Set<String> until = const {}}) =>
      _list(until: until);

  Future<List<String>> _list({
    String? query,
    bool Function()? isCurrent,
    Set<String> until = const {},
  }) async {
    final ids = <String>{};
    final pages = <String>{};
    String? page;
    do {
      if (isCurrent?.call() == false) return [];
      final result = await _object(
        _uri(
          ['messages'],
          {
            'labelIds': _inbox,
            'maxResults': '500',
            'fields': 'messages(id),nextPageToken',
            'q': ?query,
            'pageToken': ?page,
          },
        ),
        'list',
      );
      for (final message in _objects(result, 'messages')) {
        ids.add(_requiredString(message, 'id'));
      }
      page = _nextPage(result, pages);
    } while (page != null && (until.isEmpty || !ids.containsAll(until)));
    AppLog.debug('gmail.messages_listed', {
      'messages': ids.length,
      'complete': page == null,
    });
    return ids.toList();
  }

  @override
  Future<List<String>> search(
    MailboxQuery query, {
    bool Function()? isCurrent,
    MailboxHeaderReader? readHeaders,
  }) async {
    if (query.isEmpty) return _list(isCurrent: isCurrent);
    final senders = [
      for (final sender in query.senders)
        if (sender.isNotEmpty) 'from:${_searchTerm(sender.toLowerCase())}',
    ];
    if (senders.isEmpty && query.senders.isNotEmpty) return [];
    final filters = _filters(query);
    final ids = <String>{};
    var index = 0;
    do {
      // Keep the query bounded while combining several senders.
      final group = senders.skip(index).take(_senderGroupSize);
      ids.addAll(
        await _list(
          query: [
            if (group.isNotEmpty) '{${group.join(' ')}}',
            ...filters,
          ].join(' '),
          isCurrent: isCurrent,
        ),
      );
      if (isCurrent?.call() == false) return [];
      index += _senderGroupSize;
    } while (index < senders.length);
    AppLog.info('gmail.search_completed', {'matches': ids.length});
    return ids.toList();
  }

  /// Gmail matches whole subject words, and dates by when it received the mail.
  static List<String> _filters(MailboxQuery query) {
    int seconds(DateTime day, [int days = 0]) =>
        DateTime(day.year, day.month, day.day + days).millisecondsSinceEpoch ~/
        1000;
    final words = query.subject
        .replaceAll('"', ' ')
        .split(_whitespace)
        .where((word) => word.isNotEmpty);
    return [
      if (query.subject.isNotEmpty)
        'subject:(${words.map((word) => '"$word"').join(' ')})',
      if (query.start case final start?) 'after:${seconds(start) - 1}',
      if (query.end case final end?) 'before:${seconds(end, 1)}',
    ];
  }

  static String _searchTerm(String sender) => _senderAddress.hasMatch(sender)
      ? sender
      : '"${sender.replaceAll('"', '')}"';

  @override
  Future<List<MailHeader>> headers(List<String> ids) async {
    final result = await _readMetadata(ids);
    return [
      for (final id in ids)
        if (result[id] case final item? when item.inInbox) item.header,
    ];
  }

  Future<Map<String, _Metadata>> _readMetadata(
    List<String> ids, {
    bool refresh = false,
  }) async {
    final result = <String, _Metadata>{};
    final missing = <String>[];
    for (final id in ids.toSet()) {
      final known = refresh ? _metadata.remove(id) : _metadata[id];
      if (known != null && !refresh) {
        result[id] = known;
      } else {
        missing.add(id);
      }
    }
    for (var index = 0; index < missing.length; index += _metadataBatchSize) {
      final group = missing.skip(index).take(_metadataBatchSize).toList();
      final responses = await _fetch([
        for (final id in group)
          _uri(
            ['messages', id],
            {
              'format': 'metadata',
              'metadataHeaders': ['From', 'Subject', 'Date'],
              'fields':
                  'id,internalDate,labelIds,sizeEstimate,payload(headers)',
            },
          ),
      ], 'metadata');
      for (final (offset, response) in responses.indexed) {
        if (response.status == HttpStatus.notFound) continue;
        final id = group[offset];
        final item = _decodeObject(response, 'metadata');
        _validateMessage(item, id);
        final payload = item['payload'] as Map<String, dynamic>?;
        final headers = <String>[
          for (final header in _objects(payload ?? {}, 'headers'))
            '${_requiredString(header, 'name')}: '
                '${(header['value'] as String? ?? '').replaceAll(_headerNewline, ' ')}',
        ];
        final parsed = MailHeader.parse(id, utf8.encode(headers.join('\r\n')));
        final millis = int.tryParse(item['internalDate'] as String? ?? '');
        final metadata = (
          header: MailHeader(
            id: id,
            sender: parsed.sender,
            subject: parsed.subject,
            date: parsed.date,
            sentOffsetMinutes: parsed.sentOffsetMinutes,
            receivedAt: millis == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true),
          ),
          size: item['sizeEstimate'] as int?,
          inInbox: (item['labelIds'] as List?)?.contains(_inbox) ?? false,
        );
        result[id] = metadata;
        _metadata[id] = metadata;
      }
      while (_metadata.length > _maxMetadataEntries) {
        _metadata.remove(_metadata.keys.first);
      }
    }
    return result;
  }

  @override
  Stream<MailboxDownload> messages(List<String> ids) async* {
    for (var index = 0; index < ids.length; index += _metadataBatchSize) {
      final window = ids.skip(index).take(_metadataBatchSize).toList();
      var group = <String>[];
      var bytes = 0;
      for (final id in window) {
        final estimate = _metadata[id]?.size;
        final size = estimate == null || estimate <= 0
            ? _unknownMessageBytes
            : estimate;
        if (group.isNotEmpty && bytes + size > _targetGroupBytes) {
          yield* _download(group);
          group = [];
          bytes = 0;
        }
        group.add(id);
        bytes += size;
      }
      if (group.isNotEmpty) yield* _download(group);
    }
  }

  Stream<MailboxDownload> _download(List<String> ids) async* {
    final paths = [
      for (final id in ids)
        _uri(['messages', id], {'format': 'raw', 'fields': 'id,raw,labelIds'}),
    ];
    final List<GmailHttpResponse> responses;
    try {
      responses = await _fetch(paths, 'raw', maxBytes: _maxRawResponseBytes);
    } on _ResponseTooLarge {
      if (ids.length == 1) {
        yield (id: ids.single, message: null, tooLarge: true);
      } else {
        final middle = ids.length ~/ 2;
        yield* _download(ids.sublist(0, middle));
        yield* _download(ids.sublist(middle));
      }
      return;
    }

    final parsed = await Isolate.run(() => _parseBodies(ids, responses));
    AppLog.mailParsed(
      'gmail',
      parsed.values.map((download) => download.message).nonNulls,
    );
    // Emit in request order. An error leaves sync behind the failed message.
    for (final (index, response) in responses.indexed) {
      final id = ids[index];
      if (response.status == HttpStatus.notFound) {
        yield (id: id, message: null, tooLarge: false);
        continue;
      }
      _requireSuccess(response, 'raw');
      final result = parsed[index];
      if (result == null) {
        const error = GmailException('Gmail returned an invalid message.');
        final stack = StackTrace.current;
        AppLog.error('gmail.message_decode_failed', error, stack);
        Error.throwWithStackTrace(error, stack);
      }
      yield result;
    }
  }

  static Map<int, MailboxDownload> _parseBodies(
    List<String> ids,
    List<GmailHttpResponse> responses,
  ) {
    final result = <int, MailboxDownload>{};
    for (final (index, response) in responses.indexed) {
      if (response.status == HttpStatus.notFound) continue;
      if (response.status != HttpStatus.ok) break;
      try {
        result[index] = _parseRaw(ids[index], response.body);
      } on FormatException {
        break;
      } on GmailException {
        break;
      }
    }
    return result;
  }

  static MailboxDownload _parseRaw(String id, Uint8List bytes) {
    final item = _json(bytes);
    _validateMessage(item, id);
    if (!(item['labelIds'] as List? ?? const []).contains(_inbox)) {
      return (id: id, message: null, tooLarge: false);
    }
    final encoded = _requiredString(item, 'raw');
    if (encoded.length > (_maxMessageBytes + 2) ~/ 3 * 4) {
      return (id: id, message: null, tooLarge: true);
    }
    final raw = base64Url.decode(base64Url.normalize(encoded));
    if (raw.length > _maxMessageBytes) {
      return (id: id, message: null, tooLarge: true);
    }
    return (id: id, message: MailMessage.parse(id, raw), tooLarge: false);
  }

  @override
  Future<MailboxChanges> changes(
    InboxCursor checkpoint, {
    bool includeInbox = true,
    Set<String>? knownIds,
  }) async {
    final boundary = DateTime.now().toUtc();
    final touched = <String>{};
    final arrivals = <String>{};
    final pages = <String>{};
    String? page;
    String historyId;
    do {
      final response = await _get(
        _uri(
          ['history'],
          {
            'startHistoryId': checkpoint.token,
            'maxResults': '500',
            'pageToken': ?page,
          },
        ),
        'history',
      );
      if (response.status == HttpStatus.notFound) {
        return _recover(checkpoint, boundary);
      }
      final history = _decodeObject(response, 'history');
      for (final record in _objects(history, 'history')) {
        for (final kind in const [
          'messagesAdded',
          'messagesDeleted',
          'labelsAdded',
          'labelsRemoved',
        ]) {
          for (final event in _objects(record, kind)) {
            if (kind.startsWith('labels') &&
                !(event['labelIds'] as List).contains(_inbox)) {
              continue;
            }
            final message = event['message'] as Map<String, dynamic>;
            final id = _requiredString(message, 'id');
            touched.add(id);
            if (kind == 'messagesAdded' || kind == 'labelsAdded') {
              arrivals.add(id);
            }
          }
        }
      }
      historyId = _requiredString(history, 'historyId');
      page = _nextPage(history, pages);
    } while (page != null);

    final metadata = await _readMetadata(touched.toList(), refresh: true);
    final updated = [
      for (final item in metadata.entries)
        if (item.value.inInbox) item.key,
    ]..sort((a, b) => _compareReceived(metadata, b, a));
    final removed = touched.difference(updated.toSet());
    AppLog.debug('gmail.history_read', {
      'upserts': updated.length,
      'removals': removed.length,
      'pages': pages.length + 1,
    });
    return MailboxChanges(
      updatedIds: updated,
      removedIds: removed,
      captureIds: updated.reversed.where(arrivals.contains).toList(),
      checkpoint: InboxCursor(token: historyId, boundary: boundary),
    );
  }

  Future<MailboxChanges> _recover(
    InboxCursor checkpoint,
    DateTime boundary,
  ) async {
    // Read the new history anchor first so updates arriving during listing
    // remain visible to the next incremental sync.
    final anchor = await profile();
    final inbox = await list();
    final previous = checkpoint.boundary;
    final seconds = previous == null
        ? null
        : previous.millisecondsSinceEpoch ~/ 1000 - 1;
    final recent = seconds == null
        ? inbox
        : await _list(query: 'after:$seconds');
    final inboxSet = inbox.toSet();
    final metadata = await _readMetadata(
      recent.where(inboxSet.contains).toList(),
      refresh: true,
    );
    final candidates = [
      for (final item in metadata.entries)
        if (item.value.inInbox &&
            (previous == null ||
                !(item.value.header.receivedAt?.isBefore(previous) ?? false)))
          item.key,
    ]..sort((a, b) => _compareReceived(metadata, a, b));
    AppLog.info('gmail.history_rebuilt', {
      'inboxMessages': inbox.length,
      'captureCandidates': candidates.length,
    });
    return MailboxChanges(
      inboxIds: inbox,
      captureIds: candidates,
      checkpoint: InboxCursor(token: anchor.historyId, boundary: boundary),
      reset: true,
    );
  }

  static int _compareReceived(
    Map<String, _Metadata> metadata,
    String a,
    String b,
  ) {
    final first = metadata[a]?.header.receivedAt?.millisecondsSinceEpoch ?? 0;
    final second = metadata[b]?.header.receivedAt?.millisecondsSinceEpoch ?? 0;
    final order = first.compareTo(second);
    return order == 0 ? a.compareTo(b) : order;
  }

  @override
  void close() {
    if (!_closed.isCompleted) _closed.complete();
    _client?.close(force: true);
  }

  /// Ends early when the session closes, so that the next request fails.
  Future<void> _pause(Duration delay) =>
      Future.any([_wait(delay), _closed.future]);

  static Uri _uri(List<String> path, [Map<String, dynamic>? query]) => Uri(
    scheme: 'https',
    host: _host,
    pathSegments: ['gmail', 'v1', 'users', 'me', ...path],
    queryParameters: query,
  );

  Future<String> _accessToken() async => _token ??= await _getToken();

  Future<String> _renew(String rejected) async {
    _token = null;
    final next = _token = await _getToken(rejectedToken: rejected);
    AppLog.debug('gmail.access_renewed');
    return next;
  }

  Future<GmailHttpResponse> _get(Uri uri, String operation) async =>
      (await _fetch([uri], operation)).single;

  Future<Map<String, dynamic>> _object(Uri uri, String operation) async =>
      _decodeObject(await _get(uri, operation), operation);

  /// Sends one request directly and several as a batch. Repeats only the
  /// requests whose token was rejected or that failed temporarily.
  Future<List<GmailHttpResponse>> _fetch(
    List<Uri> urls,
    String operation, {
    int maxBytes = _maxJsonBytes,
  }) async {
    final responses = <int, GmailHttpResponse>{};
    var pending = List.generate(urls.length, (index) => index);
    var renewedRequests = 0;
    var retries = 0;
    var connectionFailures = 0;
    while (true) {
      await _reserveQuota(pending.length, operation);
      final token = await _accessToken();
      final List<GmailHttpResponse> received;
      try {
        received = urls.length == 1
            ? [await _request('GET', urls.single, token, operation, maxBytes)]
            : await _postBatch(
                [for (final index in pending) urls[index]],
                token,
                operation,
              );
      } on Exception catch (error, stack) {
        if (error is! IOException && error is! TimeoutException) rethrow;
        if (connectionFailures == _connectionRetries) {
          AppLog.error('gmail.request_failed', error, stack, {
            'operation': operation,
          });
          throw const GmailException('Could not reach Gmail. Try again.');
        }
        final delay = _retryDelays[connectionFailures++];
        AppLog.debug('gmail.reconnect_scheduled', {
          'operation': operation,
          'requests': pending.length,
          'attempt': connectionFailures,
          'delayMs': delay.inMilliseconds,
        });
        await _pause(delay);
        continue;
      }
      final rejected = <int>[];
      final failed = <int>[];
      for (final (offset, response) in received.indexed) {
        final index = pending[offset];
        responses[index] = response;
        if (response.status == HttpStatus.unauthorized) {
          rejected.add(index);
        } else if (_isTemporary(response)) {
          failed.add(index);
        }
      }
      final renew = rejected.isNotEmpty && renewedRequests == 0;
      final retry = failed.isNotEmpty && retries < _retryDelays.length;
      if (!renew && !retry) {
        if (retries > 0 && failed.isEmpty) {
          AppLog.info('gmail.requests_recovered', {
            'operation': operation,
            'retries': retries,
          });
        }
        break;
      }
      if (renew) {
        renewedRequests = rejected.length;
        await _renew(token);
      }
      if (retry) {
        final delay = _retryDelays[retries++];
        AppLog.debug('gmail.retry_scheduled', {
          'operation': operation,
          'requests': failed.length,
          'status': responses[failed.first]!.status,
          'attempt': retries,
          'delayMs': delay.inMilliseconds,
        });
        await _pause(delay);
      }
      pending = [if (renew) ...rejected, if (retry) ...failed];
    }
    if (urls.length > 1) {
      AppLog.debug('gmail.batch_read', {
        'operation': operation,
        'requests': urls.length,
        'renewedRequests': renewedRequests,
      });
    }
    return [
      for (var index = 0; index < urls.length; index++) responses[index]!,
    ];
  }

  /// Waits until [requests] fit within Gmail's limit. Every request in a batch
  /// counts, including those that fail.
  Future<void> _reserveQuota(int requests, String operation) async {
    final units =
        requests *
        switch (operation) {
          'raw' => 60,
          'metadata' => 20,
          _ => 5,
        };
    final delay = _quota.reserve(units, spread: spreadRequests);
    if (delay == Duration.zero) return;
    AppLog.debug('gmail.quota_wait', {
      'operation': operation,
      'requests': requests,
      'delayMs': delay.inMilliseconds,
    });
    await _pause(delay);
  }

  static bool _isTemporary(GmailHttpResponse response) =>
      response.status >= HttpStatus.internalServerError ||
      _isRateLimited(response);

  static bool _isRateLimited(GmailHttpResponse response) =>
      response.status == HttpStatus.tooManyRequests ||
      (response.status == HttpStatus.forbidden &&
          _rateLimitReason.hasMatch(
            utf8.decode(response.body, allowMalformed: true),
          ));

  Future<List<GmailHttpResponse>> _postBatch(
    List<Uri> urls,
    String token,
    String operation,
  ) async {
    final boundary = 'cointrail_${const Uuid().v4()}';
    final payload = StringBuffer();
    for (final (index, url) in urls.indexed) {
      payload
        ..write('--$boundary\r\n')
        ..write('Content-Type: application/http\r\n')
        ..write('Content-ID: <$index>\r\n\r\n')
        ..write('GET ${url.path}?${url.query} HTTP/1.1\r\n\r\n');
    }
    payload.write('--$boundary--\r\n');
    final response = await _request(
      'POST',
      Uri.https(_host, '/batch/gmail/v1'),
      token,
      operation,
      _maxBatchResponseBytes,
      body: payload.toString(),
      contentType: 'multipart/mixed; boundary=$boundary',
    );
    if (response.status == HttpStatus.unauthorized || _isTemporary(response)) {
      return List.filled(urls.length, response);
    }
    _requireSuccess(response, operation);

    final responseType = ContentType.parse(
      response.contentType ?? 'application/octet-stream',
    );
    final responseBoundary = responseType.parameters['boundary'];
    if (responseType.mimeType != 'multipart/mixed' ||
        responseBoundary == null ||
        responseBoundary.isEmpty) {
      throw const GmailException('Gmail returned an invalid batch response.');
    }
    final results = List<GmailHttpResponse?>.filled(urls.length, null);
    final parts = Stream<List<int>>.value(response.body)
        .transform(MimeMultipartTransformer(responseBoundary));
    await for (final part in parts) {
      final match = _contentId.firstMatch(part.headers['content-id'] ?? '');
      final index = match == null ? null : int.tryParse(match[1]!);
      if (index == null || index >= results.length || results[index] != null) {
        throw const GmailException('Gmail returned an invalid batch response.');
      }
      final builder = BytesBuilder(copy: false);
      await for (final bytes in part) {
        builder.add(bytes);
      }
      results[index] = _partResponse(builder.takeBytes());
    }
    if (results.contains(null)) {
      throw const GmailException(
        'Gmail returned an incomplete batch response.',
      );
    }
    return results.cast<GmailHttpResponse>();
  }

  static GmailHttpResponse _partResponse(Uint8List bytes) {
    for (var offset = 0; offset + 3 < bytes.length; offset++) {
      if (bytes[offset] == 13 &&
          bytes[offset + 1] == 10 &&
          bytes[offset + 2] == 13 &&
          bytes[offset + 3] == 10) {
        final match = _statusLine.firstMatch(
          latin1.decode(Uint8List.sublistView(bytes, 0, offset)),
        );
        if (match != null) {
          return (
            status: int.parse(match[1]!),
            contentType: null,
            body: Uint8List.sublistView(bytes, offset + 4),
          );
        }
        break;
      }
    }
    throw const GmailException('Gmail returned an invalid batch part.');
  }

  Future<GmailHttpResponse> _request(
    String method,
    Uri uri,
    String token,
    String operation,
    int maxBytes, {
    String? body,
    String? contentType,
  }) async {
    final elapsed = Stopwatch()..start();
    try {
      final response = await (_transport ?? _exchange)(
        method,
        uri,
        accessToken: token,
        maxBytes: maxBytes,
        body: body,
        contentType: contentType,
      );
      AppLog.debug('gmail.request_completed', {
        'operation': operation,
        'status': response.status,
        'bytes': response.body.length,
        'elapsedMs': elapsed.elapsedMilliseconds,
      });
      if (response.body.length > maxBytes) throw const _ResponseTooLarge();
      return response;
    } on _ResponseTooLarge {
      rethrow;
    } on IOException {
      rethrow;
    } on TimeoutException {
      rethrow;
    } catch (error, stack) {
      AppLog.error('gmail.request_failed', error, stack, {
        'operation': operation,
      });
      throw const GmailException('Could not reach Gmail. Try again.');
    }
  }

  Future<GmailHttpResponse> _exchange(
    String method,
    Uri uri, {
    required String accessToken,
    required int maxBytes,
    String? body,
    String? contentType,
  }) async {
    final request = await _client!.openUrl(method, uri).timeout(_timeout);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
    if (contentType != null) {
      request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
    if (body != null) request.add(utf8.encode(body));
    try {
      final response = await request.close().timeout(_timeout);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(_timeout)) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const _ResponseTooLarge();
        }
        bytes.add(chunk);
      }
      return (
        status: response.statusCode,
        contentType: response.headers.value(HttpHeaders.contentTypeHeader),
        body: bytes.takeBytes(),
      );
    } catch (error) {
      request.abort(error);
      rethrow;
    }
  }

  static Map<String, dynamic> _decodeObject(
    GmailHttpResponse response,
    String operation,
  ) {
    _requireSuccess(response, operation);
    // Gmail sends no body when none of the requested fields have a value.
    if (response.status == HttpStatus.noContent) return const {};
    return _json(response.body);
  }

  static void _requireSuccess(GmailHttpResponse response, String operation) {
    final status = response.status;
    if (status >= 200 && status < 300) return;
    final rateLimited = _isRateLimited(response);
    final error = status == HttpStatus.unauthorized
        ? const MailboxReconnectRequired()
        : GmailException(
            rateLimited
                ? "Gmail's request limit was reached. Try again in a few minutes."
                : 'Gmail could not complete the request.',
            status: status,
          );
    final stack = StackTrace.current;
    AppLog.error('gmail.api_failed', error, stack, {
      'operation': operation,
      'status': status,
      'rateLimited': rateLimited,
    });
    Error.throwWithStackTrace(error, stack);
  }

  static Map<String, dynamic> _json(Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // Avoid passing response content through a FormatException's source.
    }
    throw const GmailException('Gmail returned an invalid response.');
  }

  static Iterable<Map<String, dynamic>> _objects(
    Map<String, dynamic> map,
    String key,
  ) => (map[key] as List? ?? const []).cast<Map<String, dynamic>>();

  static String _requiredString(Map<String, dynamic> map, String key) {
    final value = map[key];
    if (value is String && value.isNotEmpty) return value;
    throw const GmailException('Gmail returned an incomplete response.');
  }

  static String? _nextPage(Map<String, dynamic> result, Set<String> seen) {
    final next = result['nextPageToken'] as String?;
    if (next != null && !seen.add(next)) {
      throw const GmailException('Gmail repeated a page of results.');
    }
    return next;
  }

  static void _validateMessage(Map<String, dynamic> item, String id) {
    if (item['id'] != id) {
      throw const GmailException('Gmail returned an unexpected message.');
    }
  }
}

class _ResponseTooLarge implements Exception {
  const _ResponseTooLarge();
}
