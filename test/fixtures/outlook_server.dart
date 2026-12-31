import 'dart:async';
import 'dart:convert';

import 'package:cointrail/mailbox.dart';
import 'package:cointrail/outlook.dart';
import 'package:cointrail/outlook_auth.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const outlookBank = 'bank@example.org';

typedef _Reply = ({int status, Object? body});

/// Answers Outlook sign-in and Microsoft Graph requests for one Inbox.
class OutlookServer {
  OutlookServer() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(OutlookAuth.channel, _auth);
    addTearDown(
      () => messenger.setMockMethodCallHandler(OutlookAuth.channel, null),
    );
  }

  static const _inbox = '/v1.0/me/mailFolders/inbox/messages';
  static final _condition = RegExp(
    r"from/emailAddress/address eq '([^']*)'"
    r"|contains\(subject,'([^']*)'\)"
    r'|sentDateTime (ge|lt) (\S+)',
  );

  String authorizationId = 'outlook-auth';
  String graphId = 'graph-account';
  String email = 'person@outlook.com';
  final signInHints = <String?>[];
  final tokenRequests = <String>[];
  final removedAuthorizations = <String>[];
  Completer<void>? holdRemoval;

  /// One entry for each request sent, such as `delta 2` or `mime a b`.
  final requests = <String>[];
  final filters = <String>[];

  /// HTTP failures by entry. A batch looks up each of its messages.
  final statuses = <String, int>{};
  final _messages = <String, Map<String, Object?>>{};
  final _changes = <String>[];
  int _oldestDelta = 0;

  InboxCursor get checkpoint => InboxCursor(
    token: _deltaLink,
    generation: OutlookSession.generationId,
    boundary: DateTime.now().toUtc(),
    pending: const [],
  );

  String get _deltaLink =>
      'https://graph.microsoft.com$_inbox/delta?\$deltatoken=${_changes.length}';

  /// Each message without a date is newer than the ones before it.
  void receive(
    String id, {
    String sender = outlookBank,
    String subject = 'Payment confirmation',
    DateTime? at,
  }) {
    final date = (at ?? DateTime.now().add(Duration(seconds: _changes.length)))
        .toUtc()
        .toIso8601String();
    _messages[id] = {
      'id': id,
      'from': {
        'emailAddress': {'address': sender},
      },
      'subject': subject,
      'receivedDateTime': date,
      'sentDateTime': date,
    };
    _changes.add(id);
  }

  void markRead(String id) => _changes.add(id);

  void remove(String id) {
    _messages.remove(id);
    _changes.add(id);
  }

  /// Makes every saved delta token unusable.
  void expireDeltas() {
    _changes.add('expired');
    _oldestDelta = _changes.length;
  }

  Future<Object?> _auth(MethodCall call) async {
    switch (call.method) {
      case 'authorize':
        signInHints.add(call.arguments['email'] as String?);
        return {'accessToken': 'token', 'authorizationId': authorizationId};
      case 'accessToken':
        tokenRequests.add(call.arguments['authorizationId'] as String);
        return 'token';
      case 'removeAuthorization':
        await holdRemoval?.future;
        removedAuthorizations.add(call.arguments['authorizationId'] as String);
        return null;
    }
    throw MissingPluginException(call.method);
  }

  Future<OutlookHttpResponse> request(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required int maxBytes,
    String? body,
  }) async {
    final _Reply reply;
    if (uri.path == r'/v1.0/$batch') {
      final parts = ((jsonDecode(body!) as Map)['requests'] as List)
          .cast<Map<String, dynamic>>();
      final urls = [
        for (final part in parts)
          Uri.parse('https://graph.microsoft.com/v1.0${part['url']}'),
      ];
      requests.add('${_kind(urls.first)} ${urls.map(_messageId).join(' ')}');
      reply = (
        status: 200,
        body: {
          'responses': [
            for (final (index, part) in parts.indexed)
              if (_message(urls[index]) case final _Reply result)
                {
                  'id': part['id'],
                  'status': result.status,
                  'body': switch (result.body) {
                    final String mime => base64.encode(utf8.encode(mime)),
                    final body => body,
                  },
                },
          ],
        },
      );
    } else {
      expect(method, 'GET');
      reply = _single(uri);
    }
    return (
      status: reply.status,
      body: utf8.encode(switch (reply.body) {
        final String mime => mime,
        final json => jsonEncode(json),
      }),
      headers: const <String, String>{},
    );
  }

  _Reply _single(Uri uri) {
    final query = uri.queryParameters;
    final entry = switch (uri.path) {
      '/v1.0/me' => 'profile',
      '$_inbox/delta' => 'delta ${query[r'$deltatoken'] ?? 'start'}',
      _inbox => query.containsKey(r'$filter') ? 'search' : 'list',
      _ => '${_kind(uri)} ${_messageId(uri)}',
    };
    requests.add(entry);
    if (statuses[entry] case final status?) return (status: status, body: {});
    if (entry == 'profile') {
      return (status: 200, body: {'id': graphId, 'mail': email});
    }
    if (entry.startsWith('delta')) return _delta(query[r'$deltatoken']);
    if (entry != 'list' && entry != 'search') return _message(uri);

    final filter = query[r'$filter'];
    if (filter != null) filters.add(filter);
    final found = [
      for (final message in _messages.values)
        if (filter == null || _matches(message, filter)) message,
    ];
    if (filter == null) {
      expect(query[r'$orderby'], 'receivedDateTime desc');
      found.sort(
        (a, b) => (b['receivedDateTime'] as String).compareTo(
          a['receivedDateTime'] as String,
        ),
      );
    }
    return (status: 200, body: {'value': found});
  }

  _Reply _delta(String? token) {
    final start = token == null ? null : int.parse(token);
    if (start != null && start < _oldestDelta) return (status: 410, body: {});
    return (
      status: 200,
      body: {
        'value': [
          for (final id
              in start == null ? _messages.keys : _changes.skip(start).toSet())
            _messages[id] ??
                {
                  'id': id,
                  '@removed': {'reason': 'deleted'},
                },
        ],
        '@odata.deltaLink': _deltaLink,
      },
    );
  }

  _Reply _message(Uri uri) {
    final kind = _kind(uri);
    final id = _messageId(uri);
    if (statuses['$kind $id'] case final status?) {
      return (status: status, body: {});
    }
    final message = _messages[id];
    if (message == null) return (status: 404, body: {});
    return (
      status: 200,
      body: switch (kind) {
        'mime' =>
          'From: ${_address(message)}\r\n'
              'Subject: ${message['subject']}\r\n\r\nPaid 50',
        'sizes' => {
          'singleValueExtendedProperties': [
            {'value': '100'},
          ],
        },
        _ => message,
      },
    );
  }

  static String _kind(Uri uri) => uri.path.endsWith(r'/$value')
      ? 'mime'
      : uri.queryParameters.containsKey(r'$expand')
      ? 'sizes'
      : 'headers';

  static String _messageId(Uri uri) =>
      uri.path.substring(_inbox.length + 1).split('/').first;

  static String _address(Map<String, Object?> message) =>
      ((message['from'] as Map)['emailAddress'] as Map)['address'] as String;

  static bool _matches(Map<String, Object?> message, String filter) {
    final sent = DateTime.parse(message['sentDateTime'] as String);
    final senders = <String>{};
    for (final term in _condition.allMatches(filter)) {
      if (term[1] case final sender?) senders.add(sender);
      if (term[2] case final subject?) {
        final text = (message['subject'] as String).toLowerCase();
        if (!text.contains(subject.toLowerCase())) return false;
      }
      if (term[4] case final value?) {
        final before = sent.isBefore(DateTime.parse(value));
        if (before != (term[3] == 'lt')) return false;
      }
    }
    return senders.isEmpty || senders.contains(_address(message));
  }
}
