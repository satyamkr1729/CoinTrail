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

typedef _Metadata = ({MailHeader header, int? size, bool inInbox});

class GmailSession implements MailboxSession {
  GmailSession.open({
    required this._getToken,
    GmailHttpTransport? transport,
    Future<void> Function(Duration)? wait,
  }) : _transport = transport,
       _wait = wait ?? Future<void>.delayed,
       _client = transport == null
           ? (HttpClient()..connectionTimeout = const Duration(seconds: 12))
           : null;

  static const _host = 'gmail.googleapis.com';
  static const _inbox = 'INBOX';
  static const _metadataBatchSize = 50;
  static const _maxMetadataEntries = 1000;
  static const _maxMessageBytes = 10 * 1024 * 1024;
  static const _targetGroupBytes = 4 * 1024 * 1024;
  static const _maxRawResponseBytes = (_maxMessageBytes + 2) ~/ 3 * 4 + 4096;
  static const _maxBatchResponseBytes = 24 * 1024 * 1024;
  static const _maxJsonBytes = 8 * 1024 * 1024;
  static const _timeout = Duration(seconds: 45);
  static const _retryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];
  static final _senderAddress = RegExp(r'^[a-z0-9._+-]+@[a-z0-9.-]+$');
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
  final HttpClient? _client;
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
    final senders = query.senders.map((sender) => sender.toLowerCase()).toSet();
    final candidates = <String>{};

    if (senders.isNotEmpty && senders.every(_senderAddress.hasMatch)) {
      final terms = senders.map((sender) => 'from:$sender').toList();
      // Keep the query bounded while combining several exact sender candidates.
      for (var index = 0; index < terms.length; index += 20) {
        if (isCurrent?.call() == false) return [];
        final group = terms.skip(index).take(20).join(' ');
        candidates.addAll(await _list(query: '{$group}', isCurrent: isCurrent));
      }
    } else {
      candidates.addAll(await _list(isCurrent: isCurrent));
    }

    final matching = <({String id, int received})>[];
    final ids = candidates.toList();
    for (var index = 0; index < ids.length; index += _metadataBatchSize) {
      if (isCurrent?.call() == false) return [];
      final group = ids.skip(index).take(_metadataBatchSize).toList();
      for (final header in await (readHeaders ?? headers)(group)) {
        // Gmail search indexes a different date than the RFC Date header.
        if (!query.matches(header)) continue;
        matching.add((
          id: header.id!,
          received: header.receivedAt?.millisecondsSinceEpoch ?? 0,
        ));
      }
    }
    matching.sort((a, b) {
      final order = b.received.compareTo(a.received);
      return order == 0 ? b.id.compareTo(a.id) : order;
    });
    AppLog.info('gmail.search_completed', {'matches': matching.length});
    return [for (final match in matching) match.id];
  }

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
      final sizes = window.length == 1
          ? const <String, _Metadata>{}
          : await _readMetadata(window);
      var group = <String>[];
      var bytes = 0;
      for (final id in window) {
        final estimate = sizes[id]?.size;
        final size = estimate == null || estimate <= 0
            ? _maxMessageBytes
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
      _requireSuccess(response.status, 'raw');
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
  void close() => _client?.close(force: true);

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
    while (true) {
      final token = await _accessToken();
      final received = urls.length == 1
          ? [await _request('GET', urls.single, token, operation, maxBytes)]
          : await _postBatch(
              [for (final index in pending) urls[index]],
              token,
              operation,
            );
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
          'attempt': retries,
          'delayMs': delay.inMilliseconds,
        });
        await _wait(delay);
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

  static bool _isTemporary(GmailHttpResponse response) =>
      response.status == HttpStatus.tooManyRequests ||
      response.status >= HttpStatus.internalServerError ||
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
    _requireSuccess(response.status, operation);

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
    _requireSuccess(response.status, operation);
    // Gmail sends no body when none of the requested fields have a value.
    if (response.status == HttpStatus.noContent) return const {};
    return _json(response.body);
  }

  static void _requireSuccess(int status, String operation) {
    if (status >= 200 && status < 300) return;
    final error = status == HttpStatus.unauthorized
        ? const MailboxReconnectRequired()
        : GmailException(
            'Gmail could not complete the request.',
            status: status,
          );
    final stack = StackTrace.current;
    AppLog.error('gmail.api_failed', error, stack, {
      'operation': operation,
      'status': status,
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
