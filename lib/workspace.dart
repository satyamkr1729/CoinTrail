import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

import 'app_log.dart';
import 'imap.dart';
import 'mail_content.dart';
import 'rules.dart';
import 'transaction_timestamp.dart';

class InboxCursor {
  const InboxCursor(this.uidValidity, this.lastUid);

  factory InboxCursor.fromJson(Map<String, dynamic> json) =>
      InboxCursor(json['validity'] as int, json['uid'] as int);

  final int uidValidity;
  final int lastUid;

  Map<String, dynamic> toJson() => {'validity': uidValidity, 'uid': lastUid};
}

class SavedTransaction {
  const SavedTransaction({
    required this.hash,
    required this.subject,
    required this.sender,
    required this.ruleName,
    required this.values,
    required this.date,
    this.direction = TransactionDirection.debit,
    this.description = '',
    this.ruleId,
    this.emailBody,
  });

  final String hash;
  final String subject;
  final String sender;
  final String ruleName;
  final RuleValues values;
  final DateTime date;
  final TransactionDirection direction;
  final String description;
  final String? ruleId;
  final String? emailBody;

  SavedTransaction copyWith({
    RuleValues? values,
    DateTime? date,
    TransactionDirection? direction,
    String? description,
  }) => SavedTransaction(
    hash: hash,
    subject: subject,
    sender: sender,
    ruleName: ruleName,
    ruleId: ruleId,
    values: values ?? this.values,
    date: date ?? this.date,
    direction: direction ?? this.direction,
    description: description ?? this.description,
    emailBody: emailBody,
  );

  Map<String, Object?> _editableFields() => {
    'hash': hash,
    'amountMinor': values.amountMinor,
    'occurredAtUtcUs': date.microsecondsSinceEpoch,
    'direction': direction.name,
    'merchant': values.merchant,
    'paymentInstrument': values.instrument,
    'description': description,
  };
}

class CaptureProgress {
  const CaptureProgress({
    required this.stage,
    this.total,
    this.processed = 0,
    this.saved = 0,
    this.duplicates = 0,
    this.skipped = 0,
  });

  final String stage;
  final int? total;
  final int processed;
  final int saved;
  final int duplicates;
  final int skipped;
}

enum _CaptureOutcome { saved, duplicate, skipped }

class CointrailStore {
  const CointrailStore();

  static const channel = MethodChannel('cointrail/storage');
  static const _themeKey = 'settings/theme';

  Future<List<Map<String, dynamic>>> _values(String prefix) async {
    final rows = await channel.invokeListMethod<String>('listValues', {
      'prefix': prefix,
    });
    return [for (final row in rows ?? <String>[]) _json(row)];
  }

  Future<void> _write(String key, Map<String, dynamic> value) =>
      channel.invokeMethod<void>('writeValue', {
        'key': key,
        'value': jsonEncode(value),
      });

  Future<void> _delete(String key) =>
      channel.invokeMethod<void>('deleteValue', {'key': key});

  Future<ThemeMode> themeMode() async {
    final name = (await _values(_themeKey)).singleOrNull?['mode'];
    return ThemeMode.values.where((mode) => mode.name == name).firstOrNull ??
        ThemeMode.system;
  }

  Future<void> setThemeMode(ThemeMode mode) =>
      _write(_themeKey, {'mode': mode.name});

  Future<List<MailboxAccount>> accounts() async => [
    for (final value in await _values('account/'))
      MailboxAccount.fromJson(value),
  ];

  Future<List<MailRule>> rules() async => [
    for (final value in await _values('rule/')) MailRule.fromJson(value),
  ];

  Future<void> saveRule(MailRule rule) =>
      _write('rule/${rule.id}', rule.toJson());

  Future<void> deleteRule(MailRule rule) => _delete('rule/${rule.id}');

  String _inboxHeaderKey(String accountId) => 'inboxHeaders/$accountId/';

  Future<String?> inboxHeaders(String accountId) async =>
      (await channel.invokeListMethod<String>('listValues', {
        'prefix': _inboxHeaderKey(accountId),
      }))?.singleOrNull;

  Future<void> saveInboxHeaders(String accountId, String value) =>
      channel.invokeMethod<void>('writeValue', {
        'key': _inboxHeaderKey(accountId),
        'value': value,
      });

  Future<void> deleteInboxHeaders(String accountId) =>
      _delete(_inboxHeaderKey(accountId));

  Future<String?> inboxCacheDirectory() =>
      channel.invokeMethod<String>('inboxCacheDirectory');

  Future<InboxCursor?> cursor(String id) async {
    final values = await _values('cursor/$id');
    return values.isEmpty ? null : InboxCursor.fromJson(values.single);
  }

  Future<void> saveCursor(String id, InboxCursor cursor) =>
      _write('cursor/$id', cursor.toJson());

  Future<void> addAccount(
    MailboxAccount account,
    String password,
    InboxCursor cursor,
  ) async {
    await channel.invokeMethod<void>('writeSecret', {
      'id': account.id,
      'password': password,
    });
    try {
      await saveCursor(account.id, cursor);
      await _write('account/${account.id}', account.toJson());
    } catch (_) {
      await _delete('cursor/${account.id}');
      await channel.invokeMethod<void>('deleteSecret', {'id': account.id});
      rethrow;
    }
  }

  Future<void> removeAccount(MailboxAccount account) async {
    await _delete('account/${account.id}');
    await _delete('cursor/${account.id}');
    await channel.invokeMethod<void>('deleteSecret', {'id': account.id});
  }

  Future<String?> password(String id) =>
      channel.invokeMethod<String>('readSecret', {'id': id});

  Future<List<SavedTransaction>> transactions() async {
    final rows = await channel.invokeListMethod<Map<Object?, Object?>>(
      'listTransactions',
    );
    final transactions = <SavedTransaction>[];
    for (final row in rows ?? const []) {
      final metadata = _json(row['captureMetadata'] as String);
      if (metadata['demo'] == true) continue;
      transactions.add(
        SavedTransaction(
          hash: row['hash'] as String,
          subject: metadata['subject'] as String,
          sender: metadata['sender'] as String,
          ruleName: metadata['ruleName'] as String,
          ruleId: metadata['ruleId'] as String?,
          values: RuleValues(
            amountMinor: row['amountMinor'] as int,
            merchant: row['merchant'] as String,
            instrument: row['paymentInstrument'] as String?,
          ),
          date: DateTime.fromMicrosecondsSinceEpoch(
            row['occurredAtUtcUs'] as int,
            isUtc: true,
          ),
          direction: TransactionDirection.fromJson(row['direction'] as String),
          description: row['description'] as String,
        ),
      );
    }
    return transactions;
  }

  Future<bool> saveTransaction(SavedTransaction transaction) async =>
      await channel.invokeMethod<bool>('insertTransaction', {
        ...transaction._editableFields(),
        'captureMetadata': jsonEncode({
          'subject': transaction.subject,
          'sender': transaction.sender,
          'ruleName': transaction.ruleName,
          'ruleId': transaction.ruleId,
        }),
        'emailBody': transaction.emailBody,
      }) ??
      false;

  Future<void> updateTransaction(SavedTransaction transaction) => channel
      .invokeMethod<void>('updateTransaction', transaction._editableFields());

  Future<String?> readTransactionEmailBody(String hash) =>
      channel.invokeMethod<String>('readTransactionEmailBody', {'hash': hash});

  Future<void> deleteTransactions(Iterable<String> hashes) => channel
      .invokeMethod<void>('deleteTransactions', {'hashes': hashes.toList()});

  Map<String, dynamic> _json(String value) =>
      jsonDecode(value) as Map<String, dynamic>;
}

class MailWorkspace {
  const MailWorkspace(this.store, {this.openSession});

  final CointrailStore store;
  final ImapConnector? openSession;

  Future<ImapSession> connect(
    MailboxAccount account, {
    ImapProgress? onProgress,
  }) async {
    final password = await store.password(account.id);
    if (password == null) {
      throw const FormatException(
        'Mailbox credentials are missing. Reconnect this mailbox.',
      );
    }
    return _signIn(account, password, onProgress: onProgress);
  }

  Future<ImapSession> _signIn(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) async {
    try {
      final connect = openSession ?? ImapSession.connect;
      return await connect(account, password, onProgress: onProgress);
    } on ImapAuthenticationFailed {
      if (account.isGmail) {
        throw const ImapException(
          'Gmail rejected sign-in. Use your full Gmail address and a Google app password.',
        );
      }
      rethrow;
    }
  }

  Future<void> addAccount(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) async {
    final compactPassword = password.replaceAll(RegExp(r'\s'), '');
    final secret = account.isGmail && compactPassword.length == 16
        ? compactPassword
        : password;
    final session = await _signIn(account, secret, onProgress: onProgress);
    try {
      // Start sync at the point the mailbox was connected. Older messages
      // remain available to browse without scanning them during sign-in.
      final uidNext = session.uidNext;
      final int lastUid;
      if (uidNext == null) {
        onProgress?.call('Checking the inbox…');
        lastUid = (await session.search()).lastOrNull ?? 0;
      } else {
        lastUid = uidNext - 1;
      }
      onProgress?.call('Saving mailbox…');
      try {
        await store.addAccount(
          account,
          secret,
          InboxCursor(session.uidValidity, lastUid),
        );
      } on Exception catch (error, stack) {
        AppLog.error('mailbox.store_failed', error, stack);
        throw const FormatException(
          'Sign-in succeeded, but Cointrail could not save the mailbox on this device.',
        );
      }
    } finally {
      session.close();
    }
  }

  Future<bool> saveMatch(
    MailMessage message,
    MailRule rule,
    RuleValues values,
  ) => store.saveTransaction(
    SavedTransaction(
      hash: message.hash,
      subject: message.header.subject,
      sender: message.header.sender,
      ruleName: rule.name,
      ruleId: rule.id,
      emailBody: message.body,
      values: values,
      date: resolveTransactionTimestamp(
        sentAt: message.header.date ?? DateTime.now(),
        sentOffsetMinutes: message.header.sentOffsetMinutes,
        date: values.transactionDate,
        time: values.transactionTime,
      ),
      direction: rule.direction,
    ),
  );

  Future<void> captureAccount(
    MailboxAccount account,
    List<MailRule> rules, {
    required DateTime start,
    required DateTime end,
    required void Function(CaptureProgress) onProgress,
  }) async {
    if (rules.isEmpty) return;
    void showStage(String stage) => onProgress(CaptureProgress(stage: stage));
    final bySender = _rulesBySender(rules);
    showStage('Connecting to mailbox…');
    final session = await connect(account, onProgress: showStage);
    try {
      showStage('Searching for emails…');
      final uids = await session.searchSentDateRange(start, end);
      AppLog.debug('capture.search_completed', {'candidates': uids.length});
      var processed = 0;
      var saved = 0;
      var duplicates = 0;
      var skipped = 0;
      void showCounts() => onProgress(
        CaptureProgress(
          stage: 'Processing emails…',
          total: uids.length,
          processed: processed,
          saved: saved,
          duplicates: duplicates,
          skipped: skipped,
        ),
      );
      showCounts();
      await _scan(
        session,
        uids,
        bySender,
        logMessages: AppLog.debugEnabled,
        onOutcome: (outcome) {
          processed++;
          switch (outcome) {
            case _CaptureOutcome.saved:
              saved++;
            case _CaptureOutcome.duplicate:
              duplicates++;
            case _CaptureOutcome.skipped:
              skipped++;
          }
          showCounts();
        },
      );
    } finally {
      session.close();
    }
  }

  Future<void> syncAccount(MailboxAccount account, List<MailRule> rules) async {
    if (rules.isEmpty) return;
    final elapsed = Stopwatch()..start();
    final bySender = _rulesBySender(rules);
    final session = await connect(account);
    try {
      final cursor = await store.cursor(account.id);
      final sameInbox = cursor?.uidValidity == session.uidValidity;
      final previousUid = sameInbox ? cursor!.lastUid : 0;
      final uids = await session.search(afterUid: previousUid);
      // A new UIDVALIDITY invalidates the earlier checkpoint. The persisted
      // message hashes make replaying surviving messages safe.
      if (!sameInbox) {
        await store.saveCursor(account.id, InboxCursor(session.uidValidity, 0));
      }
      var saved = 0;
      await _scan(
        session,
        uids,
        bySender,
        onOutcome: (outcome) {
          if (outcome == _CaptureOutcome.saved) saved++;
        },
        onBatch: (lastUid) => store.saveCursor(
          account.id,
          InboxCursor(session.uidValidity, lastUid),
        ),
      );
      final stats = {
        'candidates': uids.length,
        'saved': saved,
        'checkpointReset': !sameInbox,
        'elapsedMs': elapsed.elapsedMilliseconds,
      };
      if (uids.isEmpty && sameInbox) {
        AppLog.debug('sync.completed', stats);
      } else {
        AppLog.info('sync.completed', stats);
      }
    } finally {
      session.close();
    }
  }

  Map<String, List<MailRule>> _rulesBySender(List<MailRule> rules) {
    final bySender = <String, List<MailRule>>{};
    for (final rule in rules) {
      bySender.putIfAbsent(rule.sender, () => []).add(rule);
    }
    for (final alternatives in bySender.values) {
      alternatives.sort((a, b) {
        final specificity = b.fixedTextLength.compareTo(a.fixedTextLength);
        return specificity == 0 ? a.id.compareTo(b.id) : specificity;
      });
    }
    return bySender;
  }

  Future<void> _scan(
    ImapSession session,
    List<int> uids,
    Map<String, List<MailRule>> bySender, {
    bool logMessages = false,
    void Function(_CaptureOutcome)? onOutcome,
    Future<void> Function(int)? onBatch,
  }) async {
    for (var index = 0; index < uids.length; index += 20) {
      final batch = uids.skip(index).take(20).toList();
      final headers = <int, MailHeader>{
        for (final header in await session.headers(batch)) header.uid: header,
      };
      for (final (indexInBatch, uid) in batch.indexed) {
        final header = headers[uid];
        final email = logMessages
            ? <String, Object>{
                'emailPosition': index + indexInBatch + 1,
                if (header != null) ...{
                  'sender': header.sender,
                  'subject': header.subject,
                  'sentDate': ?header.date?.toUtc().toIso8601String(),
                },
              }
            : null;
        final candidates = bySender[header?.sender];
        if (candidates == null) {
          _logCaptureOutcome(
            email,
            'skipped',
            reason: header == null ? 'missing_header' : 'no_sender_rule',
          );
          onOutcome?.call(_CaptureOutcome.skipped);
        } else {
          final outcome = await _captureMessage(
            session,
            uid,
            candidates,
            email: email,
          );
          onOutcome?.call(outcome);
        }
      }
      if (onBatch != null) await onBatch(batch.last);
    }
  }

  Future<_CaptureOutcome> _captureMessage(
    ImapSession session,
    int uid,
    List<MailRule> rules, {
    Map<String, Object>? email,
  }) async {
    final MailMessage? message;
    try {
      message = await session.message(uid);
    } on ImapMessageTooLarge {
      _logCaptureOutcome(email, 'skipped', reason: 'message_too_large');
      return _CaptureOutcome.skipped;
    } catch (_) {
      _logCaptureOutcome(email, 'failed', reason: 'message_fetch_failed');
      rethrow;
    }
    if (message == null) {
      _logCaptureOutcome(email, 'skipped', reason: 'missing_message');
      return _CaptureOutcome.skipped;
    }
    for (final rule in rules) {
      final RuleValues? values;
      try {
        values = _matchCaptureRule(message, rule, email);
      } catch (_) {
        _logCaptureOutcome(
          email,
          'failed',
          reason: 'rule_evaluation_failed',
          rule: rule,
        );
        rethrow;
      }
      if (values == null) continue;
      try {
        final inserted = await saveMatch(message, rule, values);
        final outcome = inserted
            ? _CaptureOutcome.saved
            : _CaptureOutcome.duplicate;
        _logCaptureOutcome(email, outcome.name, rule: rule);
        return outcome;
      } catch (_) {
        _logCaptureOutcome(email, 'failed', reason: 'save_failed', rule: rule);
        rethrow;
      }
    }
    _logCaptureOutcome(email, 'skipped', reason: 'no_matching_rule');
    return _CaptureOutcome.skipped;
  }

  RuleValues? _matchCaptureRule(
    MailMessage message,
    MailRule rule,
    Map<String, Object>? email,
  ) {
    if (email == null) return rule.match(message);

    Map<String, Object>? rejection;
    final values = rule.match(
      message,
      trace: (event, fields) {
        switch (event) {
          case 'sender_checked' when fields['matched'] == false:
            rejection = {'reason': 'sender_mismatch'};
          case 'block_failed':
            rejection = {
              'reason': 'template_mismatch',
              'block': ?fields['block'],
              'part': ?fields['part'],
              'afterField': ?fields['afterField'],
              'beforeField': ?fields['beforeField'],
            };
          case 'field_rejected':
            rejection = {
              'reason': ?fields['reason'],
              'field': ?fields['field'],
              'block': ?fields['block'],
            };
        }
      },
    );
    AppLog.debug('capture.rule_evaluated', {
      ...email,
      'ruleId': rule.id,
      'ruleName': rule.name,
      'matched': values != null,
      if (values == null) ...?rejection,
    });
    return values;
  }

  void _logCaptureOutcome(
    Map<String, Object>? email,
    String outcome, {
    String? reason,
    MailRule? rule,
  }) {
    if (email == null) return;
    AppLog.debug('capture.message_outcome', {
      ...email,
      'outcome': outcome,
      'reason': ?reason,
      if (rule != null) ...{'ruleId': rule.id, 'ruleName': rule.name},
    });
  }
}
