import 'mail_content.dart';

enum MailboxProvider { gmail, imap }

class MailboxAccount {
  const MailboxAccount.imap({
    required this.id,
    required String this.host,
    required int this.port,
    required this.username,
  }) : provider = MailboxProvider.imap;

  const MailboxAccount.gmail({required this.id, required this.username})
    : provider = MailboxProvider.gmail,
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
      };

  final String id;
  final MailboxProvider provider;
  final String username;
  final String? host;
  final int? port;

  String get label => '$username · ${host ?? 'Gmail'}';

  Map<String, Object> toJson() => {
    'id': id,
    'provider': provider.name,
    'username': username,
    'host': ?host,
    'port': ?port,
  };
}

class InboxCursor {
  const InboxCursor({required this.token, this.generation, this.boundary});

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
  );

  final String token;
  final String? generation;
  final DateTime? boundary;

  Map<String, Object> toJson() => {
    'token': token,
    'generation': ?generation,
    'boundary': ?boundary?.millisecondsSinceEpoch,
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

  bool matches(MailHeader header) {
    if (senders.isNotEmpty && !senders.contains(header.sender)) return false;
    if (!header.subject.toLowerCase().contains(subject.toLowerCase())) {
      return false;
    }
    final first = start;
    final last = end;
    if (first == null && last == null) return true;
    final sentAt = header.date;
    if (sentAt == null) return false;
    final sent = sentAt.toUtc().add(
      Duration(minutes: header.sentOffsetMinutes ?? 0),
    );
    final date = DateTime.utc(sent.year, sent.month, sent.day);
    return (first == null ||
            !date.isBefore(DateTime.utc(first.year, first.month, first.day))) &&
        (last == null ||
            !date.isAfter(DateTime.utc(last.year, last.month, last.day)));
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
  Future<MailboxChanges> changes(
    InboxCursor checkpoint, {
    bool includeInbox = true,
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
