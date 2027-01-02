import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'app_log.dart';
import 'mail_content.dart';
import 'mailbox.dart';

typedef OutlookAccessToken = Future<String> Function({String? rejectedToken});

typedef OutlookHttpResponse = ({
  int status,
  Uint8List body,
  Map<String, String> headers,
});

typedef OutlookHttpTransport = Future<OutlookHttpResponse> Function(
  String method,
  Uri uri, {
  required Map<String, String> headers,
  required int maxBytes,
  String? body,
});

class OutlookException implements Exception {
  const OutlookException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

String outlookMessageHash(String mailboxId, String messageId) => sha256
    .convert(utf8.encode(jsonEncode(['outlook', mailboxId, messageId])))
    .toString();

/// A direct response has a [Uint8List] body, a batch part has a JSON value.
typedef _Response = ({int status, Object? body, Map<String, String> headers});

typedef _Delta = ({
  String token,
  List<MailHeader> messages,
  Set<String> removed,
  bool reset,
});

typedef _ParsedMime = ({MailMessage? message, bool tooLarge});

class OutlookSession implements MailboxSession {
  OutlookSession.open({
    required this.getToken,
    required this.mailboxId,
    OutlookHttpTransport? transport,
    Future<void> Function(Duration)? wait,
  }) : _transport = transport,
       _wait = wait ?? Future<void>.delayed,
       _client = transport == null
           ? (HttpClient()..connectionTimeout = const Duration(seconds: 12))
           : null;

  static const generationId = 'outlook';
  static const _host = 'graph.microsoft.com';
  static const _projection = [
    'id',
    'from',
    'subject',
    'receivedDateTime',
    'sentDateTime',
  ];
  static const _messagePath = ['me', 'mailFolders', 'inbox', 'messages'];
  static const _messagePreference = 'IdType="ImmutableId"';
  static const _deltaPreference = '$_messagePreference, odata.maxpagesize=500';
  static const _listPageSize = 1000;
  static const _senderGroupSize = 10;
  static const _maxHeaderEntries = 5000;
  // The device and Outlook clocks can differ. Only needed without known IDs.
  static const _arrivalMargin = Duration(hours: 1);
  static const _maxJsonBytes = 8 * 1024 * 1024;
  static const _maxMessageBytes = 10 * 1024 * 1024;
  static const _targetGroupBytes = 4 * 1024 * 1024;
  static const _maxBatchResponseBytes = 24 * 1024 * 1024;
  static const _batchSize = 20;
  static const _directConcurrency = 4;
  static const _timeout = Duration(seconds: 45);
  static const _maxRetryDelay = Duration(seconds: 30);
  static const _retryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];
  // PidTagMessageSize is approximate, so it only guides grouping.
  static const _sizeQuery =
      r'$select=id&$expand=singleValueExtendedProperties'
      r"($filter=id eq 'Integer 0x0E08')";

  final String mailboxId;
  final OutlookAccessToken getToken;
  final OutlookHttpTransport? _transport;
  final Future<void> Function(Duration) _wait;
  final HttpClient? _client;
  final _closed = Completer<void>();
  final _headers = <String, MailHeader>{};

  /// Messages whose download failed for a reason specific to that message.
  final Set<String> failedIds = {};
  Future<String>? _token;
  bool _directOnly = false;

  @override
  String get generation => generationId;

  Future<({String id, String email})> profile() async {
    final response = (await _fetch([
      _uri(['me'], {r'$select': 'id,mail,userPrincipalName'}),
    ], 'profile')).single;
    final profile = _successObject(response, 'profile');
    final mail = (profile['mail'] as String?)?.trim();
    return (
      id: _requiredString(profile, 'id'),
      email:
          (mail != null && mail.isNotEmpty
                  ? mail
                  : _requiredString(profile, 'userPrincipalName'))
              .toLowerCase(),
    );
  }

  /// Checks Inbox access and starts tracking changes from its current state.
  Future<InboxCursor> initialCheckpoint(DateTime startedAt) async {
    final delta = await _readDelta(null);
    return InboxCursor(
      token: delta.token,
      generation: generation,
      boundary: startedAt,
      pending: [
        for (final header in delta.messages.reversed)
          if (_receivedSince(header, startedAt)) header.id!,
      ],
    );
  }

  @override
  Future<List<String>> list({Set<String> until = const {}}) async =>
      (await _list(until: until)).keys.toList();

  Future<Map<String, Map<String, dynamic>>> _list({
    String? filter,
    bool Function()? isCurrent,
    Set<String> until = const {},
  }) async {
    final items = <String, Map<String, dynamic>>{};
    final pages = <Uri>{};
    // Outlook can reject a filter on these fields combined with an order.
    Uri? page = _uri(_messagePath, {
      r'$select': filter == null ? 'id' : _projection.join(','),
      if (filter == null) r'$orderby': 'receivedDateTime desc',
      r'$filter': ?filter,
      r'$top': '$_listPageSize',
    });
    while (page != null && (until.isEmpty || !until.every(items.containsKey))) {
      if (isCurrent?.call() == false) return const {};
      final result = _successObject(
        (await _fetch([page], 'list')).single,
        'list',
      );
      for (final item in _objects(result, 'value')) {
        items[_requiredString(item, 'id')] = item;
      }
      page = _nextPage(result, pages, '/messages');
    }
    AppLog.debug('outlook.messages_listed', {
      'messages': items.length,
      'complete': page == null,
    });
    return items;
  }

  @override
  Future<List<String>> search(
    MailboxQuery query, {
    bool Function()? isCurrent,
    MailboxHeaderReader? readHeaders,
  }) async {
    if (query.isEmpty) {
      return (await _list(isCurrent: isCurrent)).keys.toList();
    }
    final localQuery = MailboxQuery(
      senders: query.senders.map((sender) => sender.toLowerCase()).toSet(),
      subject: query.subject,
      start: query.start,
      end: query.end,
    );
    final senders = localQuery.senders.toList();
    final candidates = <String, Map<String, dynamic>>{};
    var index = 0;
    do {
      final group = senders.skip(index).take(_senderGroupSize);
      candidates.addAll(
        await _list(filter: _filter(localQuery, group), isCurrent: isCurrent),
      );
      index += _senderGroupSize;
    } while (index < senders.length);
    if (isCurrent?.call() == false) return [];

    final matching =
        candidates.values.map(_header).where(localQuery.matches).toList()
          ..sort(_newestFirst);
    _remember(matching.reversed);
    AppLog.debug('outlook.search_completed', {
      'candidates': candidates.length,
      'matches': matching.length,
    });
    return [for (final header in matching) header.id!];
  }

  static String _filter(MailboxQuery query, Iterable<String> senders) {
    String quote(String value) => "'${value.replaceAll("'", "''")}'";
    String utc(DateTime day, [int days = 0]) =>
        DateTime(day.year, day.month, day.day + days).toUtc().toIso8601String();
    final addresses = [
      for (final sender in senders)
        'from/emailAddress/address eq ${quote(sender)}',
    ];
    return [
      if (addresses.isNotEmpty) '(${addresses.join(' or ')})',
      if (query.subject.isNotEmpty) 'contains(subject,${quote(query.subject)})',
      if (query.start case final start?) 'sentDateTime ge ${utc(start)}',
      if (query.end case final end?) 'sentDateTime lt ${utc(end, 1)}',
    ].join(' and ');
  }

  @override
  Future<List<MailHeader>> headers(List<String> ids) async {
    final result = {for (final id in ids) id: ?_headers[id]};
    final missing = ids.toSet().difference(result.keys.toSet());
    final items = await _readMetadata(missing.toList());
    final read = items.map((id, item) => MapEntry(id, _header(item)));
    _remember(read.values);
    result.addAll(read);
    return [for (final id in ids) ?result[id]];
  }

  void _remember(Iterable<MailHeader> headers) {
    for (final header in headers) {
      _headers.remove(header.id);
      _headers[header.id!] = header;
    }
    while (_headers.length > _maxHeaderEntries) {
      _headers.remove(_headers.keys.first);
    }
  }

  @override
  Future<MailboxChanges> changes(
    InboxCursor checkpoint, {
    bool includeInbox = true,
    Set<String>? knownIds,
  }) async {
    final boundary = DateTime.now().toUtc();
    final delta = await _readDelta(checkpoint.token);
    final ids = [for (final header in delta.messages) header.id!];
    final present = ids.toSet();
    var since = checkpoint.boundary ?? boundary;
    if (knownIds == null) since = since.subtract(_arrivalMargin);
    final captureIds = {
      for (final id in checkpoint.pending ?? const <String>[])
        if (delta.reset ? present.contains(id) : !delta.removed.contains(id))
          id,
      // Mail moved into the Inbox keeps its original received date.
      for (final header in delta.messages.reversed)
        if (_receivedSince(header, since) ||
            knownIds?.contains(header.id) == false)
          header.id!,
    }.toList();
    InboxCursor cursor(List<String> pending) => InboxCursor(
      token: delta.token,
      generation: generation,
      boundary: boundary,
      pending: pending,
    );
    return MailboxChanges(
      inboxIds: delta.reset ? ids : null,
      updatedIds: delta.reset ? const [] : ids,
      removedIds: delta.reset ? const {} : delta.removed,
      captureIds: captureIds,
      checkpoint: cursor(captureIds),
      reset: delta.reset,
      checkpointAfter: (id) {
        final next = captureIds.indexOf(id) + 1;
        return cursor([
          ...captureIds.take(next).where(failedIds.contains),
          ...captureIds.skip(next),
        ]);
      },
    );
  }

  static bool _receivedSince(MailHeader header, DateTime since) =>
      header.receivedAt?.isBefore(since) == false;

  /// Reads every page of changes after [token], or the whole Inbox without a
  /// usable one. Messages are newest first.
  Future<_Delta> _readDelta(String? token) async {
    const path = '/messages/delta';
    final first = _uri(
      [..._messagePath, 'delta'],
      {r'$select': _projection.join(',')},
    );
    Uri? page = token == null ? first : _inboxUri(token, path);
    var reset = false;
    late String terminal;
    final pages = <Uri>{};
    final present = <String, Map<String, dynamic>>{};
    final removed = <String>{};
    while (page != null) {
      final response = (await _fetch(
        [page],
        'delta',
        prefer: _deltaPreference,
      )).single;
      if (token != null && !reset && _expiredDelta(response)) {
        reset = true;
        page = first;
        pages.clear();
        present.clear();
        removed.clear();
        continue;
      }
      final result = _successObject(response, 'delta');
      for (final item in _objects(result, 'value')) {
        final id = _requiredString(item, 'id');
        if (item.containsKey('@removed')) {
          removed.add(id);
        } else {
          // A later page can repeat a message with only its changed fields.
          (present[id] ??= {}).addAll(item);
        }
      }
      page = _nextPage(result, pages, path);
      if (page == null) {
        terminal = _requiredString(result, '@odata.deltaLink');
        _inboxUri(terminal, path);
      }
    }

    // The order of a removal and an update in one round is not reliable.
    final conflicts = removed.where(present.containsKey).toList();
    final current = await _readMetadata(conflicts);
    conflicts.forEach(present.remove);
    present.addAll(current);
    removed.removeAll(current.keys);

    final messages = present.values.map(_header).toList()..sort(_newestFirst);
    _remember([
      for (final header in messages.reversed)
        if (_projection.every(present[header.id]!.containsKey)) header,
    ]);
    AppLog.debug('outlook.delta_read', {
      'pages': pages.length + 1,
      'present': messages.length,
      'removed': removed.length,
      'metadataLookups': conflicts.length,
    });
    if (reset) {
      AppLog.info('outlook.delta_rebuilt', {'messages': messages.length});
    }
    return (
      token: terminal,
      messages: messages,
      removed: removed,
      reset: reset,
    );
  }

  static int _newestFirst(MailHeader a, MailHeader b) {
    final first = a.receivedAt?.microsecondsSinceEpoch ?? 0;
    final second = b.receivedAt?.microsecondsSinceEpoch ?? 0;
    final order = second.compareTo(first);
    return order == 0 ? b.id!.compareTo(a.id!) : order;
  }

  @override
  Stream<MailboxDownload> messages(List<String> ids) async* {
    for (var index = 0; index < ids.length; index += _batchSize) {
      yield* _download(ids.skip(index).take(_batchSize).toList());
    }
  }

  /// Downloads in request order. Outlook allows four concurrent requests per
  /// mailbox and a batch can use all of them, so batches never overlap.
  Stream<MailboxDownload> _download(List<String> ids) async* {
    final sizes = ids.length > 1 && !_directOnly
        ? await _readSizes(ids)
        : const <String, int>{};
    if (sizes.isEmpty) {
      yield* _downloadDirect(ids);
      return;
    }
    int size(String id) => sizes[id] ?? _maxMessageBytes;
    var start = 0;
    while (start < ids.length && !_directOnly) {
      var end = start + 1;
      var bytes = size(ids[start]);
      while (end < ids.length && bytes + size(ids[end]) <= _targetGroupBytes) {
        bytes += size(ids[end++]);
      }
      yield* _downloadGroup(ids.sublist(start, end));
      start = end;
    }
    yield* _downloadDirect(ids.sublist(start));
  }

  Stream<MailboxDownload> _downloadGroup(List<String> ids) async* {
    if (ids.length == 1) {
      yield* _downloadDirect(ids);
      return;
    }
    final List<_Response> responses;
    try {
      responses = await _fetch(
        [for (final id in ids) _mimeUri(id)],
        'mime',
        maxBytes: _maxBatchResponseBytes,
      );
    } on _OutlookBatchRejected {
      _useDirectDownloads('batch_rejected');
      yield* _downloadDirect(ids);
      return;
    } on _OutlookResponseTooLarge {
      final middle = ids.length ~/ 2;
      yield* _downloadGroup(ids.sublist(0, middle));
      yield* _downloadGroup(ids.sublist(middle));
      return;
    }

    final parsed = await _parseMime(ids, responses);
    final anySucceeded = _anySucceeded(responses);
    final unusable = {
      for (final (index, result) in parsed.indexed)
        if (_succeeded(responses[index].status) &&
            result.message == null &&
            !result.tooLarge)
          index,
    };
    if (unusable.isNotEmpty) _useDirectDownloads('unusable_body');
    var index = 0;
    while (index < ids.length) {
      final start = index;
      while (unusable.contains(index)) {
        index++;
      }
      if (index > start) {
        yield* _downloadDirect(ids.sublist(start, index));
      } else {
        yield _result(
          ids[index],
          responses[index].status,
          parsed: parsed[index],
          othersSucceeded: anySucceeded,
        );
        index++;
      }
    }
  }

  Stream<MailboxDownload> _downloadDirect(List<String> ids) async* {
    for (var index = 0; index < ids.length; index += _directConcurrency) {
      final downloads = [
        for (final id in ids.skip(index).take(_directConcurrency))
          _downloadOne(id),
      ];
      try {
        await Future.wait(downloads);
      } catch (_) {
        // Thrown again below, after the messages that precede it.
      }
      for (final download in downloads) {
        yield await download;
      }
    }
  }

  Future<MailboxDownload> _downloadOne(String id) async {
    final List<_Response> responses;
    try {
      responses = await _fetch(
        [_mimeUri(id)],
        'mime',
        maxBytes: _maxMessageBytes,
      );
    } on _OutlookResponseTooLarge {
      return _result(id, HttpStatus.requestEntityTooLarge);
    }
    final status = responses.single.status;
    return _result(
      id,
      status,
      parsed: _succeeded(status)
          ? (await _parseMime([id], responses)).single
          : null,
    );
  }

  MailboxDownload _result(
    String id,
    int status, {
    _ParsedMime? parsed,
    bool othersSucceeded = false,
  }) {
    if (status == HttpStatus.notFound) {
      return (id: id, message: null, tooLarge: false);
    }
    if (status == HttpStatus.requestEntityTooLarge ||
        parsed?.tooLarge == true) {
      AppLog.debug('outlook.message_too_large');
      return (id: id, message: null, tooLarge: true);
    }
    if (!_messageFailure(status, othersSucceeded: othersSucceeded)) {
      _requireSuccess(status, 'mime');
    }
    final content = parsed?.message;
    if (content == null) {
      failedIds.add(id);
      AppLog.error(
        'outlook.message_failed',
        const OutlookException('Outlook could not provide this message.'),
        StackTrace.current,
        {'status': status},
      );
      return (id: id, message: null, tooLarge: false);
    }
    final message = MailMessage(
      header: content.header,
      body: content.body,
      hash: outlookMessageHash(mailboxId, id),
    );
    return (id: id, message: message, tooLarge: false);
  }

  void _useDirectDownloads(String reason) {
    if (_directOnly) return;
    _directOnly = true;
    AppLog.info('outlook.batch_downloads_disabled', {'reason': reason});
  }

  Future<Map<String, int>> _readSizes(List<String> ids) async {
    final List<_Response> responses;
    try {
      responses = await _fetch([
        for (final id in ids)
          _uri([..._messagePath, id]).replace(query: _sizeQuery),
      ], 'sizes');
    } on _OutlookBatchRejected {
      _useDirectDownloads('batch_rejected');
      return const {};
    }
    final result = <String, int>{};
    final anySucceeded = _anySucceeded(responses);
    for (final (index, response) in responses.indexed) {
      if (_messageFailure(response.status, othersSucceeded: anySucceeded) ||
          response.status == HttpStatus.notFound) {
        continue;
      }
      _requireSuccess(response.status, 'sizes');
      // Graph can return the property ID in a different form, but only one
      // property was requested.
      if (response.body case {
        'singleValueExtendedProperties': [{'value': final String value}, ...],
      }) {
        final size = int.tryParse(value);
        if (size != null && size > 0) result[ids[index]] = size;
      }
    }
    return result;
  }

  Future<Map<String, Map<String, dynamic>>> _readMetadata(
    List<String> ids,
  ) async {
    final result = <String, Map<String, dynamic>>{};
    for (var index = 0; index < ids.length; index += _batchSize) {
      final group = ids.skip(index).take(_batchSize).toList();
      final responses = await _fetch([
        for (final id in group)
          _uri([..._messagePath, id], {r'$select': _projection.join(',')}),
      ], 'metadata');
      for (final (offset, response) in responses.indexed) {
        if (response.status == HttpStatus.notFound) continue;
        final item = _successObject(response, 'metadata');
        _validateMessage(item, group[offset]);
        result[group[offset]] = item;
      }
    }
    return result;
  }

  /// Sends one request directly and several as a batch. Repeats only the
  /// requests whose token was rejected or that failed temporarily.
  Future<List<_Response>> _fetch(
    List<Uri> urls,
    String operation, {
    String prefer = _messagePreference,
    int maxBytes = _maxJsonBytes,
  }) async {
    final batch = urls.length > 1;
    final responses = <int, _Response>{};
    var pending = List.generate(urls.length, (index) => index);
    var renewed = false;
    var retries = 0;
    while (true) {
      final token = _token ??= getToken();
      final accessToken = await token;
      final OutlookHttpResponse response;
      try {
        response = await (_transport ?? _send)(
          batch ? 'POST' : 'GET',
          batch ? _uri([r'$batch']) : urls.single,
          headers: {
            HttpHeaders.authorizationHeader: 'Bearer $accessToken',
            'Prefer': prefer,
            if (batch) HttpHeaders.contentTypeHeader: 'application/json',
          },
          body: batch ? _batchBody(urls, pending) : null,
          maxBytes: maxBytes,
        );
      } on _OutlookResponseTooLarge {
        rethrow;
      } on Exception catch (error, stack) {
        if ((error is IOException || error is TimeoutException) &&
            retries < _retryDelays.length) {
          await _waitToRetry(
            operation,
            pending.length,
            _retryDelays[retries++],
          );
          continue;
        }
        AppLog.error('outlook.request_failed', error, stack, {
          'operation': operation,
        });
        throw const OutlookException('Could not reach Outlook. Try again.');
      }
      AppLog.debug('outlook.request_completed', {
        'operation': operation,
        'subrequests': batch ? pending.length : 0,
        'status': response.status,
        'bytes': response.body.length,
      });
      if (response.body.length > maxBytes) {
        throw const _OutlookResponseTooLarge();
      }

      final batchFailed = batch && !_succeeded(response.status);
      if (batch && !batchFailed) {
        responses.addAll(_batchParts(response, pending));
      } else {
        for (final index in pending) {
          responses[index] = response;
        }
      }
      final rejected = <int>[];
      final failed = <int>[];
      for (final index in pending) {
        final status = responses[index]!.status;
        if (status == HttpStatus.unauthorized) {
          rejected.add(index);
        } else if (_temporary(status)) {
          failed.add(index);
        }
      }
      final renew = rejected.isNotEmpty && !renewed;
      var retry = failed.isNotEmpty && retries < _retryDelays.length;
      var delay = Duration.zero;
      if (retry) {
        for (final index in failed) {
          final requested = _retryDelay(responses[index]!.headers, retries);
          if (requested > delay) delay = requested;
        }
        if (delay > _maxRetryDelay) {
          retry = false;
          AppLog.debug('outlook.retry_deferred', {
            'operation': operation,
            'status': responses[failed.first]!.status,
            'delayMs': delay.inMilliseconds,
          });
          // Report every waiting request as throttled, so that an unretried
          // 500 is not mistaken for a broken message.
          for (final index in failed) {
            responses[index] = _throttled;
          }
        }
      }
      if (!renew && !retry) {
        if (batchFailed) {
          final status = responses[pending.first]!.status;
          if (status == HttpStatus.requestEntityTooLarge) {
            throw const _OutlookResponseTooLarge();
          }
          if (status == HttpStatus.badRequest && operation != 'metadata') {
            throw const _OutlookBatchRejected();
          }
          _requireSuccess(status, operation);
        }
        if (retries > 0 && failed.isEmpty) {
          AppLog.info('outlook.requests_recovered', {
            'operation': operation,
            'retries': retries,
          });
        }
        return [
          for (var index = 0; index < urls.length; index++) responses[index]!,
        ];
      }
      if (renew) {
        renewed = true;
        await _renew(token, accessToken);
      }
      if (retry) {
        retries++;
        await _waitToRetry(
          operation,
          failed.length,
          delay,
          status: responses[failed.first]!.status,
        );
      }
      pending = [if (renew) ...rejected, if (retry) ...failed];
    }
  }

  Future<void> _waitToRetry(
    String operation,
    int requests,
    Duration delay, {
    int? status,
  }) {
    AppLog.debug('outlook.retry_scheduled', {
      'operation': operation,
      'requests': requests,
      'status': ?status,
      'delayMs': delay.inMilliseconds,
    });
    return Future.any([_wait(delay), _closed.future]);
  }

  static String _batchBody(List<Uri> urls, List<int> pending) => jsonEncode({
    'requests': [
      for (final index in pending)
        {
          'id': '$index',
          'method': 'GET',
          'url': urls[index].toString().substring('https://$_host/v1.0'.length),
          'headers': {'Prefer': _messagePreference},
        },
    ],
  });

  static Map<int, _Response> _batchParts(
    OutlookHttpResponse response,
    List<int> pending,
  ) {
    final batch = _successObject(response, 'batch');
    final parts = <int, _Response>{};
    for (final part in _objects(batch, 'responses')) {
      final index = int.tryParse(_requiredString(part, 'id'));
      final status = part['status'];
      if (index == null ||
          !pending.contains(index) ||
          parts.containsKey(index) ||
          status is! int) {
        throw const OutlookException(
          'Outlook returned an invalid batch response.',
        );
      }
      parts[index] = (
        status: status,
        body: part['body'],
        headers: _partHeaders(part),
      );
    }
    if (parts.length != pending.length) {
      throw const OutlookException(
        'Outlook returned an incomplete batch response.',
      );
    }
    return parts;
  }

  Future<void> _renew(Future<String> token, String rejected) async {
    if (identical(_token, token)) _token = getToken(rejectedToken: rejected);
    await _token;
  }

  Future<OutlookHttpResponse> _send(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required int maxBytes,
    String? body,
  }) async {
    final request = await _client!.openUrl(method, uri).timeout(_timeout);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    if (body != null) request.add(utf8.encode(body));
    try {
      final response = await request.close().timeout(_timeout);
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(_timeout)) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const _OutlookResponseTooLarge();
        }
        bytes.add(chunk);
      }
      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        if (values.isNotEmpty) responseHeaders[name] = values.first;
      });
      return (
        status: response.statusCode,
        headers: responseHeaders,
        body: bytes.takeBytes(),
      );
    } catch (error) {
      request.abort(error);
      rethrow;
    }
  }

  @override
  void close() {
    if (!_closed.isCompleted) _closed.complete();
    _client?.close(force: true);
  }

  static Uri _uri(List<String> path, [Map<String, String>? query]) => Uri(
    scheme: 'https',
    host: _host,
    pathSegments: ['v1.0', ...path],
    // Unlike queryParameters, this does not encode spaces as plus signs.
    query: query?.entries
        .map((entry) => '${entry.key}=${Uri.encodeComponent(entry.value)}')
        .join('&'),
  );

  static Uri _mimeUri(String id) => _uri([..._messagePath, id, r'$value']);

  static Uri? _nextPage(
    Map<String, dynamic> result,
    Set<Uri> seen,
    String path,
  ) {
    if (result['@odata.nextLink'] == null) return null;
    final next = _inboxUri(_requiredString(result, '@odata.nextLink'), path);
    if (!seen.add(next)) {
      throw const OutlookException('Outlook repeated a page of results.');
    }
    return next;
  }

  /// Checks a link from Outlook before a token is sent to it.
  static Uri _inboxUri(String url, String path) {
    final uri = Uri.tryParse(url);
    if (uri != null &&
        uri.scheme == 'https' &&
        uri.host == _host &&
        uri.port == 443 &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment &&
        uri.path.startsWith('/v1.0/') &&
        uri.path.toLowerCase().endsWith(path)) {
      return uri;
    }
    throw const OutlookException('Outlook returned an invalid Inbox link.');
  }

  static bool _expiredDelta(_Response response) {
    if (response.status == HttpStatus.gone) return true;
    if (response.status != HttpStatus.badRequest &&
        response.status != HttpStatus.notFound) {
      return false;
    }
    final body = response.body;
    final object = body is Uint8List ? _tryObject(body) : null;
    final error = object?['error'];
    final code = error is Map ? error['code'] : null;
    return code is String &&
        const {
          'syncstatenotfound',
          'errorinvalidsyncstatedata',
          'invaliddeltatoken',
          'resyncrequired',
        }.contains(code.toLowerCase());
  }

  static MailHeader _header(Map<String, dynamic> item) => MailHeader(
    id: item['id'] as String,
    sender: switch (item['from']) {
      {'emailAddress': {'address': final String address}} =>
        address.trim().toLowerCase(),
      _ => '',
    },
    subject: switch (item['subject']) {
      final String subject => subject,
      _ => '(No subject)',
    },
    date: _date(item['sentDateTime']),
    receivedAt: _date(item['receivedDateTime']),
  );

  static DateTime? _date(Object? value) =>
      value is String ? DateTime.tryParse(value)?.toUtc() : null;

  static const _Response _throttled = (
    status: HttpStatus.tooManyRequests,
    body: null,
    headers: {},
  );

  static bool _succeeded(int status) => status >= 200 && status < 300;

  static bool _anySucceeded(List<_Response> responses) =>
      responses.any((response) => _succeeded(response.status));

  static bool _temporary(int status) =>
      status == HttpStatus.tooManyRequests ||
      status == HttpStatus.internalServerError ||
      status == HttpStatus.badGateway ||
      status == HttpStatus.serviceUnavailable ||
      status == HttpStatus.gatewayTimeout;

  /// Whether a final status concerns one message instead of the mailbox.
  static bool _messageFailure(int status, {required bool othersSucceeded}) =>
      status == HttpStatus.internalServerError ||
      othersSucceeded && status > HttpStatus.internalServerError ||
      status >= 400 &&
          status < 500 &&
          status != HttpStatus.unauthorized &&
          status != HttpStatus.forbidden &&
          status != HttpStatus.tooManyRequests;

  static Duration _retryDelay(Map<String, String> headers, int attempt) {
    final value = headers.entries
        .where(
          (entry) => entry.key.toLowerCase() == HttpHeaders.retryAfterHeader,
        )
        .firstOrNull
        ?.value
        .trim();
    var delay = Duration.zero;
    if (int.tryParse(value ?? '') case final seconds?) {
      delay = Duration(seconds: seconds.clamp(0, 3600));
    } else if (value != null) {
      try {
        delay = HttpDate.parse(value).difference(DateTime.now());
      } on Exception {
        // Fall back to the usual delay.
      }
    }
    return delay > Duration.zero ? delay : _retryDelays[attempt];
  }

  static Map<String, String> _partHeaders(Map<String, dynamic> part) {
    final headers = part['headers'];
    return {
      if (headers is Map)
        for (final field in headers.entries) '${field.key}': '${field.value}',
    };
  }

  static Map<String, dynamic> _successObject(
    _Response response,
    String operation,
  ) {
    _requireSuccess(response.status, operation);
    final body = response.body;
    final value = body is Uint8List ? _tryObject(body) : body;
    if (value is Map<String, dynamic>) return value;
    throw const OutlookException('Outlook returned an invalid response.');
  }

  static void _requireSuccess(int status, String operation) {
    if (_succeeded(status)) return;
    final error = status == HttpStatus.unauthorized
        ? const MailboxReconnectRequired()
        : OutlookException(switch (status) {
            HttpStatus.tooManyRequests || HttpStatus.serviceUnavailable =>
              'Outlook is busy. Try again later.',
            HttpStatus.notFound when operation == 'delta' => 'This Microsoft account does not have an accessible Outlook Inbox.',
            _ => 'Outlook could not complete the request. Try again.',
          }, status: status);
    final stack = StackTrace.current;
    AppLog.error('outlook.api_failed', error, stack, {
      'operation': operation,
      'status': status,
    });
    Error.throwWithStackTrace(error, stack);
  }

  static Map<String, dynamic>? _tryObject(Uint8List bytes) {
    try {
      final value = jsonDecode(utf8.decode(bytes));
      if (value is Map<String, dynamic>) return value;
    } on FormatException {
      // Do not include a response body in errors or diagnostics.
    }
    return null;
  }

  static Iterable<Map<String, dynamic>> _objects(
    Map<String, dynamic> source,
    String key,
  ) {
    final entries = source[key];
    if (entries is! List ||
        entries.any((item) => item is! Map<String, dynamic>)) {
      throw const OutlookException('Outlook returned an incomplete response.');
    }
    return entries.cast<Map<String, dynamic>>();
  }

  static String _requiredString(Map<String, dynamic> source, String key) {
    final value = source[key];
    if (value is String && value.isNotEmpty) return value;
    throw const OutlookException('Outlook returned an incomplete response.');
  }

  static void _validateMessage(Map<String, dynamic> item, String id) {
    if (item['id'] != id) {
      throw const OutlookException('Outlook returned an unexpected message.');
    }
  }
}

final _headerLine = RegExp(r'[A-Za-z0-9_-]+[ \t]*:');

Future<List<_ParsedMime>> _parseMime(
  List<String> ids,
  List<_Response> responses,
) async {
  final parsed = await Isolate.run(
    () => [
      for (final (index, id) in ids.indexed)
        _parseBody(id, responses[index].body),
    ],
  );
  AppLog.mailParsed('outlook', parsed.map((result) => result.message).nonNulls);
  return parsed;
}

/// Returns neither a message nor `tooLarge` when [body] is not a MIME message.
_ParsedMime _parseBody(String id, Object? body) {
  const maxBytes = OutlookSession._maxMessageBytes;
  const unusable = (message: null, tooLarge: false);
  const tooLarge = (message: null, tooLarge: true);
  try {
    final Uint8List bytes;
    if (body is Uint8List) {
      bytes = body;
    } else if (body is String) {
      if (body.length > (maxBytes + 2) ~/ 3 * 4) return tooLarge;
      bytes = base64.decode(base64.normalize(body));
    } else {
      return unusable;
    }
    final start = latin1.decode(bytes.take(200).toList());
    if (_headerLine.matchAsPrefix(start) == null) return unusable;
    if (bytes.length > maxBytes) return tooLarge;
    return (message: MailMessage.parse(id, bytes), tooLarge: false);
  } catch (_) {
    // One malformed message must not stop the messages after it.
    return unusable;
  }
}

class _OutlookResponseTooLarge extends OutlookException {
  const _OutlookResponseTooLarge() : super('Outlook returned too much data.');
}

class _OutlookBatchRejected implements Exception {
  const _OutlookBatchRejected();
}
