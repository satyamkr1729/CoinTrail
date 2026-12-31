import 'mail_content.dart';

enum MailboxProvider { gmail, imap, outlook }

class MailboxAccount {
  const MailboxAccount.imap({
    required this.id,
    required String this.host,
    required int this.port,
    required this.username,
  }) : provider = MailboxProvider.imap,
       authorizationId = null;

  const MailboxAccount.gmail({required this.id, required this.username})
    : provider = MailboxProvider.gmail,
      host = null,
      port = null,
      authorizationId = null;

  const MailboxAccount.outlook({
    required this.id,
    required this.username,
    required String this.authorizationId,
  }) : provider = MailboxProvider.outlook,
       host = null,
       port = null;

  factory MailboxAccount.fromJson(Map<String, dynamic> json) =>
      switch (MailboxProvider.values.byName(json['provider'] as String)) {
        MailboxProvider.imap => MailboxAccount.imap(
          id: json['id'] as String,
          host: json['host'] as String,
          port: json['port'] as int,
          username: json['username'] as String,
        ),
        MailboxProvider.gmail => MailboxAccount.gmail(
          id: json['id'] as String,
          username: json['username'] as String,
        ),
        MailboxProvider.outlook => MailboxAccount.outlook(
          id: json['id'] as String,
          username: json['username'] as String,
          authorizationId: json['authorizationId'] as String,
        ),
      };

  final String id;
  final MailboxProvider provider;
  final String username;
  final String? host;
  final int? port;
  final String? authorizationId;

  String get label =>
      '$username · ${switch (provider) {
        MailboxProvider.gmail => 'Gmail',
        MailboxProvider.imap => host!,
        MailboxProvider.outlook => 'Outlook',
      }}';

  Map<String, Object> toJson() => {
    'id': id,
    'provider': provider.name,
    'username': username,
    'host': ?host,
    'port': ?port,
    'authorizationId': ?authorizationId,
  };
}

class InboxCursor {
  const InboxCursor({
    required this.token,
    this.generation,
    this.boundary,
    this.pending,
  });

  factory InboxCursor.fromJson(Map<String, dynamic> json) => InboxCursor(
    token: json['token'] as String,
    generation: json['generation'] as String?,
    boundary: switch (json['boundary']) {
      final int value => DateTime.fromMillisecondsSinceEpoch(
        value,
        isUtc: true,
      ),
      _ => null,
    },
    pending: (json['pending'] as List?)?.cast<String>(),
  );

  final String token;
  final String? generation;
  final DateTime? boundary;

  /// Mail still to capture, for a provider whose token covers a whole round.
  final List<String>? pending;

  Map<String, Object> toJson() => {
    'token': token,
    'generation': ?generation,
    'boundary': ?boundary?.millisecondsSinceEpoch,
    'pending': ?pending,
  };
}

class MailboxQuery {
  const MailboxQuery({
    this.senders = const {},
    this.subject = '',
    this.start,
    this.end,
    this.scan = false,
  });

  final Set<String> senders;
  final String subject;
  final DateTime? start;
  final DateTime? end;
  final bool scan;

  bool get isEmpty =>
      senders.isEmpty && subject.isEmpty && start == null && end == null;

  /// Counts [start] and [end] as whole days in the device's time zone.
  bool matches(MailHeader header) {
    if (senders.isNotEmpty && !senders.contains(header.sender)) return false;
    if (!header.subject.toLowerCase().contains(subject.toLowerCase())) {
      return false;
    }
    final first = start;
    final last = end;
    if (first == null && last == null) return true;
    final sent = header.date;
    if (sent == null) return false;
    return (first == null ||
            !sent.isBefore(DateTime(first.year, first.month, first.day))) &&
        (last == null ||
            sent.isBefore(DateTime(last.year, last.month, last.day + 1)));
  }
}

typedef MailboxDownload = ({String id, MailMessage? message, bool tooLarge});

class MailboxChanges {
  const MailboxChanges({
    this.inboxIds,
    this.updatedIds = const [],
    this.removedIds = const {},
    required this.captureIds,
    required this.checkpoint,
    this.reset = false,
    this.checkpointAfter,
  });

  /// Complete, authoritative inbox listing when the provider supplies one.
  final List<String>? inboxIds;
  final List<String> updatedIds;
  final Set<String> removedIds;
  final List<String> captureIds;
  final InboxCursor checkpoint;
  final bool reset;

  /// A provider can offer durable checkpoints before the whole round completes.
  final InboxCursor Function(String id)? checkpointAfter;
}

typedef MailboxHeaderReader = Future<List<MailHeader>> Function(
  List<String> ids,
);

abstract interface class MailboxSession {
  String get generation;

  /// Lists the inbox newest first. A provider that pages its listing can stop
  /// once every ID in [until] is found.
  Future<List<String>> list({Set<String> until = const {}});

  /// [readHeaders] lets callers reuse cached headers while verifying matches.
  /// It must return headers in the requested order.
  Future<List<String>> search(
    MailboxQuery query, {
    bool Function()? isCurrent,
    MailboxHeaderReader? readHeaders,
  });
  Future<List<MailHeader>> headers(List<String> ids);
  Stream<MailboxDownload> messages(List<String> ids);

  /// [knownIds] are the inbox IDs saved by the previous sync, for a provider
  /// whose changes don't tell arrivals from updates.
  Future<MailboxChanges> changes(
    InboxCursor checkpoint, {
    bool includeInbox = true,
    Set<String>? knownIds,
  });
  void close();
}

class MailboxReconnectRequired implements Exception {
  const MailboxReconnectRequired([
    this.message = 'Mailbox sign-in has expired. Reconnect this mailbox.',
  ]);

  final String message;
  @override
  String toString() => message;
}

class MailboxMessageTooLarge implements Exception {
  const MailboxMessageTooLarge();

  @override
  String toString() => 'This email exceeds the 10 MiB limit.';
}
