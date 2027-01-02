import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:uuid/uuid.dart';

import 'app_log.dart';
import 'gmail.dart';
import 'gmail_auth.dart';
import 'imap.dart';
import 'imap_mailbox.dart';
import 'inbox_cache.dart';
import 'mail_content.dart';
import 'mailbox.dart';
import 'outlook.dart';
import 'outlook_auth.dart';
import 'payment_mode.dart';
import 'rules.dart';
import 'saved_filters.dart';
import 'transaction_category.dart';
import 'transaction_timestamp.dart';

export 'mailbox.dart' show InboxCursor;

class SavedTransaction {
  const SavedTransaction({
    required this.hash,
    required this.subject,
    required this.sender,
    required this.ruleName,
    required this.values,
    required this.date,
    this.direction = TransactionDirection.debit,
    this.paymentMode = PaymentMode.others,
    this.category = TransactionCategory.others,
    this.description = '',
    this.ruleId,
    this.emailBody,
  });

  factory SavedTransaction.manualDraft(DateTime date) => SavedTransaction(
    hash: '$_manualPrefix${const Uuid().v4()}',
    subject: '',
    sender: '',
    ruleName: '',
    values: const RuleValues(amountMinor: 0, merchant: ''),
    date: date,
  );

  static const _manualPrefix = 'manual:';

  final String hash;
  final String subject;
  final String sender;
  final String ruleName;
  final RuleValues values;
  final DateTime date;
  final TransactionDirection direction;
  final PaymentMode paymentMode;
  final TransactionCategory category;
  final String description;
  final String? ruleId;
  final String? emailBody;

  bool get isManual => hash.startsWith(_manualPrefix);

  SavedTransaction copyWith({
    RuleValues? values,
    DateTime? date,
    TransactionDirection? direction,
    PaymentMode? paymentMode,
    TransactionCategory? category,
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
    paymentMode: paymentMode ?? this.paymentMode,
    category: category ?? this.category,
    description: description ?? this.description,
    emailBody: emailBody,
  );

  Map<String, Object?> _editableFields() => {
    'hash': hash,
    'amountMinor': values.amountMinor,
    'occurredAtUtcUs': date.microsecondsSinceEpoch,
    'direction': direction.name,
    'paymentMode': paymentMode.id,
    'category': category.id,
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

class CaptureCancelled implements Exception {
  const CaptureCancelled();
}

/// Lets the app stop a running mailbox scan.
class CaptureCancellation {
  final _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!isCancelled) _cancelled.complete();
  }

  void check() {
    if (isCancelled) throw const CaptureCancelled();
  }
}

enum _CaptureOutcome { saved, duplicate, skipped }

class CointrailStore {
  const CointrailStore();

  static const channel = MethodChannel('cointrail/storage');
  static const _themeKey = 'settings/theme';
  static const _categoryRulesKey = 'settings/categoryRules';
  static const _savedFiltersKey = 'settings/savedFilters';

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

  Future<CategoryRuleSettings> categoryRuleSettings() async {
    final stored = (await _values(_categoryRulesKey)).singleOrNull;
    return stored == null
        ? CategoryRuleSettings()
        : CategoryRuleSettings.fromJson(stored);
  }

  Future<void> saveCategoryRuleSettings(CategoryRuleSettings settings) async {
    await _write(_categoryRulesKey, settings.toJson());
    AppLog.info('category_rules.saved', {
      'rules': settings.rules.length,
      'debitDefault': settings.debitDefault.id,
      'creditDefault': settings.creditDefault.id,
    });
  }

  Future<SavedFilterSettings> savedFilterSettings() async {
    final stored = (await _values(_savedFiltersKey)).singleOrNull;
    return stored == null
        ? SavedFilterSettings()
        : SavedFilterSettings.fromJson(stored);
  }

  Future<void> saveSavedFilterSettings(SavedFilterSettings settings) async {
    await _write(_savedFiltersKey, settings.toJson());
    AppLog.info('saved_filters.saved', {
      'filters': settings.filters.length,
      'hasDefault': settings.defaultId != null,
    });
  }

  Future<List<MailboxAccount>> accounts() async => [
    for (final value in await _values('account/'))
      MailboxAccount.fromJson(value),
  ];

  Future<MailboxAccount?> account(String id) async {
    final row = (await _values('account/$id'))
        .where((row) => row['id'] == id)
        .firstOrNull;
    return row == null ? null : MailboxAccount.fromJson(row);
  }

  Future<bool> hasMailbox(String id) async =>
      (await _values('account/$id')).any((row) => row['id'] == id);

  Future<DateTime?> lastMailboxSync(String id) async {
    final values = await _values('mailSync/$id');
    final last =
        values.where((row) => row['id'] == id).singleOrNull?['completedAt']
            as int?;
    return last == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(last, isUtc: true);
  }

  Future<void> markMailboxSynced(String id, DateTime at) => _write(
    'mailSync/$id',
    {'id': id, 'completedAt': at.millisecondsSinceEpoch},
  );

  Future<List<MailRule>> rules() async => [
    for (final value in await _values('rule/')) MailRule.fromJson(value),
  ];

  Future<void> saveRule(MailRule rule) =>
      _write('rule/${rule.id}', rule.toJson());

  Future<void> deleteRule(MailRule rule) => _delete('rule/${rule.id}');

  String _inboxHeaderKey(String accountId) => 'inboxCache/$accountId/';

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
    String? password,
    InboxCursor cursor,
  ) async {
    if (password != null) await savePassword(account.id, password);
    try {
      await saveCursor(account.id, cursor);
      await _write('account/${account.id}', account.toJson());
    } catch (_) {
      await _delete('cursor/${account.id}');
      if (password != null) await _deletePassword(account.id);
      rethrow;
    }
  }

  /// Saves a reconnected account, whose authorization can be a new one.
  Future<void> updateAccount(MailboxAccount account) =>
      _write('account/${account.id}', account.toJson());

  Future<void> removeAccount(MailboxAccount account) async {
    await _delete('account/${account.id}');
    await _delete('cursor/${account.id}');
    await _delete('mailSync/${account.id}');
    await clearReconnectRequired(account.id);
    if (account.provider == MailboxProvider.imap) {
      await _deletePassword(account.id);
    }
  }

  Future<void> savePassword(String id, String password) => channel
      .invokeMethod<void>('writeSecret', {'id': id, 'password': password});

  Future<void> _deletePassword(String id) =>
      channel.invokeMethod<void>('deleteSecret', {'id': id});

  Future<String?> password(String id) =>
      channel.invokeMethod<String>('readSecret', {'id': id});

  Future<bool> reconnectRequired(String id) async =>
      (await _values('mailboxAuth/$id/')).isNotEmpty;

  Future<void> setReconnectRequired(String id) async {
    if (!await reconnectRequired(id)) {
      await _write('mailboxAuth/$id/', {'notified': false});
    }
  }

  Future<bool> reconnectNotificationPosted(String id) async =>
      (await _values('mailboxAuth/$id/')).singleOrNull?['notified'] == true;

  Future<void> markReconnectNotificationPosted(String id) =>
      _write('mailboxAuth/$id/', {'notified': true});

  Future<void> clearReconnectRequired(String id) => _delete('mailboxAuth/$id/');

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
          paymentMode: PaymentMode.fromId(row['paymentMode'] as String),
          category: TransactionCategory.fromId(row['category'] as String),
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

  Future<void> updateTransactionCategories(
    Iterable<String> hashes,
    TransactionCategory category,
  ) => channel.invokeMethod<void>('updateTransactionCategories', {
    'hashes': hashes.toList(),
    'category': category.id,
  });

  Future<String?> readTransactionEmailBody(String hash) =>
      channel.invokeMethod<String>('readTransactionEmailBody', {'hash': hash});

  Future<Set<String>> existingTransactionHashes(Iterable<String> hashes) async {
    if (hashes.isEmpty) return const {};
    final values = await channel.invokeListMethod<String>(
      'existingTransactionHashes',
      {'hashes': hashes.toList()},
    );
    return values?.toSet() ?? const {};
  }

  Future<void> deleteTransactions(Iterable<String> hashes) => channel
      .invokeMethod<void>('deleteTransactions', {'hashes': hashes.toList()});

  Map<String, dynamic> _json(String value) =>
      jsonDecode(value) as Map<String, dynamic>;
}

class MailWorkspace {
  MailWorkspace(
    this.store, {
    this.openSession,
    this.gmailTransport,
    this.outlookTransport,
  });

  final CointrailStore store;
  final ImapConnector? openSession;
  final GmailHttpTransport? gmailTransport;
  final OutlookHttpTransport? outlookTransport;

  static const _gmailAuth = GmailAuth();
  static const _outlookAuth = OutlookAuth();
  final _gmailQuotas = <String, GmailQuota>{};

  Future<T> withSession<T>(
    MailboxAccount account,
    Future<T> Function(MailboxSession) action, {
    bool spreadRequests = false,
  }) async {
    try {
      final session = switch (account.provider) {
        MailboxProvider.gmail => GmailSession.open(
          getToken: ({rejectedToken}) =>
              _gmailAuth.accessToken(account, rejectedToken: rejectedToken),
          transport: gmailTransport,
          quota: _gmailQuotas.putIfAbsent(account.id, GmailQuota.new),
          spreadRequests: spreadRequests,
        ),
        MailboxProvider.imap => await _connectImap(account),
        MailboxProvider.outlook => await _connectOutlook(account.id),
      };
      try {
        return await action(session);
      } finally {
        session.close();
      }
    } on MailboxReconnectRequired {
      if (await store.hasMailbox(account.id)) {
        await store.setReconnectRequired(account.id);
      }
      rethrow;
    }
  }

  Future<OutlookSession> _connectOutlook(String id) async {
    // A reconnect can replace the sign-in while the caller waits for the mailbox.
    final account = await store.account(id);
    if (account == null) {
      throw const FormatException('This mailbox is no longer connected.');
    }
    return OutlookSession.open(
      mailboxId: id,
      getToken: ({rejectedToken}) => _outlookAuth.accessToken(
        account.authorizationId!,
        rejectedToken: rejectedToken,
      ),
      transport: outlookTransport,
    );
  }

  Future<MailboxSession> _connectImap(MailboxAccount account) async =>
      ImapMailboxSession(
        await _openImap(account),
        reconnect: () => _openImap(account),
      );

  Future<ImapSession> _openImap(MailboxAccount account) async {
    final password = await store.password(account.id);
    if (password == null) {
      throw const MailboxReconnectRequired(
        'Mailbox credentials are missing. Reconnect this mailbox.',
      );
    }
    try {
      return await (openSession ?? ImapSession.connect)(account, password);
    } on ImapAuthenticationFailed {
      throw const MailboxReconnectRequired(
        'The IMAP server rejected sign-in. Reconnect this mailbox.',
      );
    }
  }

  Future<ImapMailboxSession> _signInImap(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) async {
    final connect = openSession ?? ImapSession.connect;
    return ImapMailboxSession(
      await connect(account, password, onProgress: onProgress),
    );
  }

  Future<void> addAccount(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) async {
    final session = await _signInImap(
      account,
      password,
      onProgress: onProgress,
    );
    try {
      final checkpoint = await session.initialCheckpoint(
        onProgress: onProgress,
      );
      onProgress?.call('Saving mailbox…');
      await store.addAccount(account, password, checkpoint);
    } finally {
      session.close();
    }
  }

  Future<void> reconnectImap(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) async {
    final session = await _signInImap(
      account,
      password,
      onProgress: onProgress,
    );
    session.close();
    await store.savePassword(account.id, password);
    await store.clearReconnectRequired(account.id);
  }

  Future<MailboxAccount?> authorizeGmail({MailboxAccount? reconnect}) async {
    final authorization = await _gmailAuth.authorize(
      email: reconnect?.username,
    );
    if (authorization == null) return null;
    final startedAt = DateTime.now().toUtc();
    final session = GmailSession.open(
      getToken: ({rejectedToken}) async {
        if (rejectedToken != null) {
          await _gmailAuth.discard(
            authorization.authorizationId,
            rejectedToken: rejectedToken,
          );
          throw const GmailAuthException();
        }
        return authorization.token;
      },
      transport: gmailTransport,
    );
    try {
      final profile = await session.profile();
      final email = profile.email.trim().toLowerCase();
      final account = MailboxAccount.gmail(
        id: sha256.convert(utf8.encode('gmail\n$email')).toString(),
        username: email,
      );
      if (reconnect != null && reconnect.id != account.id) {
        throw const FormatException(
          'Choose the Google account already linked to this mailbox.',
        );
      }
      if (reconnect == null && await store.hasMailbox(account.id)) {
        throw const FormatException('This mailbox is already connected.');
      }
      await _gmailAuth.save(account.id, authorization.authorizationId);
      if (reconnect == null) {
        try {
          await store.addAccount(
            account,
            null,
            InboxCursor(token: profile.historyId, boundary: startedAt),
          );
        } catch (_) {
          await _gmailAuth.remove(account.id);
          rethrow;
        }
      } else {
        await store.clearReconnectRequired(account.id);
      }
      AppLog.info('mailbox.gmail_authorized', {'reconnect': reconnect != null});
      return account;
    } finally {
      session.close();
      await _gmailAuth.discard(authorization.authorizationId);
    }
  }

  Future<MailboxAccount?> authorizeOutlook({
    MailboxAccount? reconnect,
    ImapProgress? onProgress,
  }) async {
    final authorization = await _outlookAuth.authorize(
      email: reconnect?.username,
    );
    if (authorization == null) return null;
    onProgress?.call('Connecting to Outlook…');
    final startedAt = DateTime.now().toUtc();
    final authorizationId = authorization.authorizationId;
    final session = OutlookSession.open(
      mailboxId: '',
      getToken: ({rejectedToken}) => rejectedToken == null
          ? Future.value(authorization.token)
          : _outlookAuth.accessToken(
              authorizationId,
              rejectedToken: rejectedToken,
            ),
      transport: outlookTransport,
    );
    try {
      final profile = await session.profile();
      final account = MailboxAccount.outlook(
        id: sha256.convert(utf8.encode('outlook\n${profile.id}')).toString(),
        username: profile.email,
        authorizationId: authorizationId,
      );
      if (reconnect != null && reconnect.id != account.id) {
        throw const FormatException(
          'Choose the personal Microsoft account already linked to this mailbox.',
        );
      }
      final connected = await store.hasMailbox(account.id);
      if (reconnect == null) {
        if (connected) {
          throw const FormatException('This mailbox is already connected.');
        }
        onProgress?.call('Reading your inbox…');
        final checkpoint = await session.initialCheckpoint(startedAt);
        onProgress?.call('Saving mailbox…');
        await store.addAccount(account, null, checkpoint);
      } else {
        if (!connected) {
          throw const FormatException('This mailbox is no longer connected.');
        }
        await store.updateAccount(account);
        await store.clearReconnectRequired(account.id);
      }
      AppLog.info('mailbox.outlook_authorized', {
        'reconnect': reconnect != null,
      });
      return account;
    } catch (error) {
      await _discardOutlook(authorizationId);
      if (error is MailboxReconnectRequired) throw const OutlookAuthException();
      rethrow;
    } finally {
      session.close();
    }
  }

  /// Removes a sign-in that could not be used, unless a mailbox depends on it.
  Future<void> _discardOutlook(String authorizationId) async {
    try {
      final accounts = await store.accounts();
      if (accounts.any((item) => item.authorizationId == authorizationId)) {
        return;
      }
      await _outlookAuth.remove(authorizationId);
    } catch (error, stack) {
      AppLog.error(
        'mailbox.outlook_authorization_cleanup_failed',
        error,
        stack,
      );
    }
  }

  Future<void> removeAccount(MailboxAccount account) async {
    if (account.provider == MailboxProvider.gmail) {
      await _gmailAuth.remove(account.id);
    }
    if (account.provider == MailboxProvider.outlook) {
      await _outlookAuth.remove(account.authorizationId!);
    }
    await store.removeAccount(account);
  }

  Future<bool> saveMatch(
    MailMessage message,
    MailRule rule,
    RuleValues values, {
    required CategoryMatch categoryMatch,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    final sentAt = message.header.date;
    final date = resolveTransactionTimestamp(
      sentAt: sentAt ?? DateTime.now(),
      sentOffsetMinutes: message.header.sentOffsetMinutes,
      date: values.transactionDate,
      time: values.transactionTime,
    );
    final logFields = {
      'ruleId': rule.id,
      'dateCaptured': values.transactionDate != null,
      'timeCaptured': values.transactionTime != null,
    };
    AppLog.debug('transaction.timestamp_resolved', {
      ...logFields,
      'sentDateAvailable': sentAt != null,
    });
    final transaction = SavedTransaction(
      hash: message.hash,
      subject: message.header.subject,
      sender: message.header.sender,
      ruleName: rule.name,
      ruleId: rule.id,
      emailBody: message.body,
      values: values,
      date: date,
      direction: rule.direction,
      paymentMode: rule.paymentMode,
      category: categoryMatch.category,
      description: values.description ?? '',
    );
    final inserted = await store.saveTransaction(transaction);
    if (inserted) AppLog.info('transaction.match_saved', logFields);
    if (inserted && onTransactionSaved != null) {
      try {
        await onTransactionSaved(transaction);
      } catch (error, stack) {
        AppLog.error('sync.transaction_notification_failed', error, stack);
      }
    }
    return inserted;
  }

  Future<void> captureAccount(
    MailboxAccount account,
    List<MailRule> rules, {
    required CategoryRuleSettings categorySettings,
    required DateTime start,
    required DateTime end,
    required void Function(CaptureProgress) onProgress,
    CaptureCancellation? cancellation,
  }) async {
    if (rules.isEmpty) return;
    void showStage(String stage) => onProgress(CaptureProgress(stage: stage));
    final bySender = _rulesBySender(rules);
    showStage('Connecting to mailbox…');
    Future<void> capture(MailboxSession session) async {
      cancellation?.check();
      unawaited(cancellation?.whenCancelled.then((_) => session.close()));
      showStage('Searching for emails…');
      final ids = (await session.search(
        MailboxQuery(
          senders: bySender.keys.toSet(),
          start: start,
          end: end,
          scan: true,
        ),
      )).reversed.toList();
      cancellation?.check();
      AppLog.debug('capture.search_completed', {'candidates': ids.length});
      var processed = 0;
      var saved = 0;
      var duplicates = 0;
      var skipped = 0;
      void showCounts() => onProgress(
        CaptureProgress(
          stage: 'Processing emails…',
          total: ids.length,
          processed: processed,
          saved: saved,
          duplicates: duplicates,
          skipped: skipped,
        ),
      );
      showCounts();
      await _scan(
        session,
        ids,
        bySender,
        categorySettings,
        logMessages:
            AppLog.debugEnabled && account.provider != MailboxProvider.outlook,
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
          cancellation?.check();
        },
      );
      if (session is OutlookSession && session.failedIds.isNotEmpty) {
        throw const OutlookException(
          'Some emails could not be downloaded. Scan again to retry them.',
        );
      }
    }

    try {
      await withSession(account, capture, spreadRequests: true);
    } catch (_) {
      // Closing the session makes its remaining work fail.
      cancellation?.check();
      rethrow;
    }
  }

  Future<void> syncAccount(
    MailboxAccount account,
    List<MailRule> rules, {
    required CategoryRuleSettings categorySettings,
    InboxCache? cache,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    if (rules.isEmpty && cache == null) return;
    final elapsed = Stopwatch()..start();
    final bySender = _rulesBySender(rules);

    await withSession(account, (session) async {
      final cursor = await store.cursor(account.id);
      if (cursor == null) {
        throw const FormatException(
          'Mailbox sync information is missing. Disconnect and add this mailbox again.',
        );
      }
      final changes = await session.changes(
        cursor,
        includeInbox: cache != null,
        knownIds: (await cache?.index(
          account.id,
          allowExpired: true,
        ))?.ids.toSet(),
      );
      final pending = changes.checkpoint.pending;
      if (cache != null) {
        if (pending != null && pending.isNotEmpty) {
          // The new index makes these messages known. If this sync stops before
          // saving its checkpoint, the repeated round finds them here instead.
          await store.saveCursor(
            account.id,
            InboxCursor(
              token: cursor.token,
              generation: cursor.generation,
              boundary: cursor.boundary,
              pending: pending,
            ),
          );
        }
        await _refreshInbox(cache, account.id, session, changes);
      }

      final candidates = bySender.isEmpty
          ? const <String>[]
          : changes.captureIds;
      final checkpointAfter = changes.checkpointAfter;
      if (pending != null) {
        // This checkpoint lists the mail still to capture, so a failed capture
        // or a wait for the first rule never repeats the round.
        await store.saveCursor(account.id, changes.checkpoint);
      } else if (changes.reset &&
          checkpointAfter != null &&
          candidates.isNotEmpty) {
        await store.saveCursor(account.id, checkpointAfter('0'));
      }
      var saved = 0;
      await _scan(
        session,
        candidates,
        bySender,
        categorySettings,
        cache: cache,
        accountId: account.id,
        onTransactionSaved: onTransactionSaved,
        onOutcome: (outcome) {
          if (outcome == _CaptureOutcome.saved) saved++;
        },
        onBatch: checkpointAfter == null
            ? null
            : (id) => store.saveCursor(account.id, checkpointAfter(id)),
      );
      // Without rules, the checkpoint waits so the first rule can capture mail
      // received since the mailbox was connected.
      if (bySender.isNotEmpty &&
          (checkpointAfter == null || candidates.isNotEmpty || changes.reset)) {
        final last = candidates.lastOrNull;
        if (last == null ||
            checkpointAfter == null ||
            checkpointAfter(last).token != changes.checkpoint.token) {
          await store.saveCursor(account.id, changes.checkpoint);
        }
      }
      if (session is OutlookSession && session.failedIds.isNotEmpty) {
        AppLog.error(
          'outlook.messages_deferred',
          const OutlookException('Some emails could not be downloaded.'),
          StackTrace.current,
          {'messages': session.failedIds.length},
        );
      }
      _logSync(candidates.length, saved, changes.reset, elapsed);
    });
  }

  Future<void> _refreshInbox(
    InboxCache cache,
    String accountId,
    MailboxSession session,
    MailboxChanges changes,
  ) async {
    final generation = session.generation;
    await cache.validate(accountId, generation);
    final index = await cache.index(accountId, allowExpired: true);
    final List<String> ids;
    if (changes.inboxIds case final complete?) {
      ids = complete;
    } else if (index == null) {
      ids = await session.list();
    } else {
      final added = changes.updatedIds.toSet().difference(index.ids.toSet());
      if (added.isEmpty) {
        ids = index.ids;
      } else {
        // Finding every added ID establishes its position. The saved order
        // below the listed pages is still valid.
        final listed = await session.list(until: added);
        ids = listed.toSet().containsAll(added)
            ? {...listed, ...index.ids}.toList()
            : listed;
      }
    }
    final live = ids.where((id) => !changes.removedIds.contains(id)).toList();
    final liveIds = live.toSet();
    final requested = {
      for (final id in changes.updatedIds)
        if (liveIds.contains(id)) id,
      ...live.take(InboxCache.pageSize).toList().reversed,
    }.toList();
    final gone = <String>{};
    final resolved = <String>{};
    for (var offset = 0; offset < requested.length; offset += _scanBatchSize) {
      final batch = requested.skip(offset).take(_scanBatchSize).toList();
      final headers = await cachedHeaders(cache, accountId, session, batch);
      gone.addAll(batch.where((id) => !headers.containsKey(id)));
      resolved.addAll(headers.keys);
    }
    live.removeWhere(gone.contains);
    while (true) {
      final unresolved = live
          .take(InboxCache.pageSize)
          .where((id) => !resolved.contains(id))
          .toList();
      if (unresolved.isEmpty) break;
      final headers = await cachedHeaders(
        cache,
        accountId,
        session,
        unresolved,
      );
      resolved.addAll(headers.keys);
      final missing = unresolved
          .where((id) => !headers.containsKey(id))
          .toSet();
      live.removeWhere(missing.contains);
    }
    await cache.prune(accountId, generation, live.toSet());
    await cache.saveIndex(accountId, generation, live);
    AppLog.debug('sync.inbox_indexed', {'messages': live.length});
  }

  Future<Map<String, MailHeader>> cachedHeaders(
    InboxCache cache,
    String accountId,
    MailboxSession session,
    List<String> ids,
  ) async {
    final generation = session.generation;
    final cached = await cache.headers(accountId, generation, ids);
    final missing = ids.where((id) => !cached.containsKey(id)).toList();
    if (missing.isEmpty) return cached;
    final fetched = await session.headers(missing);
    await cache.saveHeaders(accountId, generation, fetched);
    AppLog.debug('mailbox.headers_fetched', {
      'requested': missing.length,
      'received': fetched.length,
      'reused': cached.length,
    });
    return {...cached, for (final header in fetched) header.id!: header};
  }

  void _logSync(
    int candidates,
    int saved,
    bool checkpointReset,
    Stopwatch elapsed,
  ) {
    final stats = {
      'candidates': candidates,
      'saved': saved,
      'checkpointReset': checkpointReset,
      'elapsedMs': elapsed.elapsedMilliseconds,
    };
    if (candidates == 0 && !checkpointReset) {
      AppLog.debug('sync.completed', stats);
    } else {
      AppLog.info('sync.completed', stats);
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

  static const _scanBatchSize = 100;

  Future<void> _scan(
    MailboxSession session,
    List<String> ids,
    Map<String, List<MailRule>> bySender,
    CategoryRuleSettings categorySettings, {
    bool logMessages = false,
    void Function(_CaptureOutcome)? onOutcome,
    Future<void> Function(String)? onBatch,
    InboxCache? cache,
    String? accountId,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    for (var index = 0; index < ids.length; index += _scanBatchSize) {
      final batch = ids.skip(index).take(_scanBatchSize).toList();
      // A Gmail scan already filtered its IDs. Each download has the headers.
      final headers = cache == null && session is GmailSession
          ? null
          : cache == null
          ? {
              for (final header in await session.headers(batch))
                header.id!: header,
            }
          : await cachedHeaders(cache, accountId!, session, batch);
      final alreadySaved = session is OutlookSession
          ? await _savedOutlook(session.mailboxId, batch, headers!, bySender)
          : const <String>{};
      await _scanBatch(
        session,
        batch,
        headers,
        bySender,
        categorySettings,
        logMessages: logMessages,
        offset: index,
        alreadySaved: alreadySaved,
        onOutcome: onOutcome,
        onTransactionSaved: onTransactionSaved,
      );
      if (onBatch != null) await onBatch(batch.last);
    }
  }

  /// An Outlook transaction's hash is known before its message is downloaded.
  Future<Set<String>> _savedOutlook(
    String mailboxId,
    List<String> batch,
    Map<String, MailHeader> headers,
    Map<String, List<MailRule>> bySender,
  ) async {
    final hashes = {
      for (final id in batch)
        if (bySender.containsKey(headers[id]?.sender))
          id: outlookMessageHash(mailboxId, id),
    };
    final existing = await store.existingTransactionHashes(hashes.values);
    AppLog.debug('outlook.capture_existing_checked', {
      'candidates': hashes.length,
      'alreadySaved': existing.length,
    });
    return {
      for (final entry in hashes.entries)
        if (existing.contains(entry.value)) entry.key,
    };
  }

  Future<void> _scanBatch(
    MailboxSession session,
    List<String> batch,
    Map<String, MailHeader>? headers,
    Map<String, List<MailRule>> bySender,
    CategoryRuleSettings categorySettings, {
    bool logMessages = false,
    int offset = 0,
    Set<String> alreadySaved = const {},
    void Function(_CaptureOutcome)? onOutcome,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    final downloads = StreamIterator(
      session.messages([
        for (final id in batch)
          if (!alreadySaved.contains(id) &&
              (headers == null || bySender.containsKey(headers[id]?.sender)))
            id,
      ]),
    );
    try {
      for (final (index, id) in batch.indexed) {
        if (alreadySaved.contains(id)) {
          onOutcome?.call(_CaptureOutcome.duplicate);
          continue;
        }
        final header = headers?[id];
        final email = logMessages
            ? <String, Object>{
                'emailPosition': offset + index + 1,
                if (header != null) ..._emailLogFields(header),
              }
            : null;
        final candidates = bySender[header?.sender];
        if (headers != null && candidates == null) {
          _logCaptureOutcome(
            email,
            'skipped',
            reason: header == null ? 'missing_header' : 'no_sender_rule',
          );
          onOutcome?.call(_CaptureOutcome.skipped);
        } else {
          final outcome = await _captureMessage(
            downloads,
            (message) => candidates ?? bySender[message.header.sender],
            categorySettings,
            email: email,
            onTransactionSaved: onTransactionSaved,
          );
          onOutcome?.call(outcome);
        }
      }
    } finally {
      await downloads.cancel();
    }
  }

  Map<String, Object> _emailLogFields(MailHeader header) => {
    'sender': header.sender,
    'subject': header.subject,
    'sentDate': ?header.date?.toUtc().toIso8601String(),
  };

  /// Captures the next message from [downloads].
  Future<_CaptureOutcome> _captureMessage(
    StreamIterator<MailboxDownload> downloads,
    List<MailRule>? Function(MailMessage) rulesFor,
    CategoryRuleSettings categorySettings, {
    Map<String, Object>? email,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    final MailboxDownload download;
    try {
      await downloads.moveNext();
      download = downloads.current;
    } catch (_) {
      _logCaptureOutcome(email, 'failed', reason: 'message_fetch_failed');
      rethrow;
    }
    if (download.tooLarge) {
      _logCaptureOutcome(email, 'skipped', reason: 'message_too_large');
      return _CaptureOutcome.skipped;
    }
    final message = download.message;
    if (message == null) {
      _logCaptureOutcome(email, 'skipped', reason: 'missing_message');
      return _CaptureOutcome.skipped;
    }
    if (email != null && !email.containsKey('sender')) {
      email.addAll(_emailLogFields(message.header));
    }
    final rules = rulesFor(message);
    if (rules == null) {
      _logCaptureOutcome(email, 'skipped', reason: 'no_sender_rule');
      return _CaptureOutcome.skipped;
    }
    for (final rule in rules) {
      final ({RuleValues values, CategoryMatch categoryMatch})? match;
      try {
        match = _matchCaptureRule(message, rule, categorySettings, email);
      } catch (error, stack) {
        AppLog.error('capture.rule_evaluation_failed', error, stack, {
          'ruleId': rule.id,
          'merchantSource': rule.merchantSource,
          'markedSources': [
            for (final source in rule.markedSources) source.name,
          ],
        });
        _logCaptureOutcome(
          email,
          'failed',
          reason: 'rule_evaluation_failed',
          rule: rule,
        );
        rethrow;
      }
      if (match == null) continue;
      try {
        final inserted = await saveMatch(
          message,
          rule,
          match.values,
          categoryMatch: match.categoryMatch,
          onTransactionSaved: onTransactionSaved,
        );
        final outcome = inserted
            ? _CaptureOutcome.saved
            : _CaptureOutcome.duplicate;
        _logCaptureOutcome(email, outcome.name, rule: rule);
        return outcome;
      } catch (error, stack) {
        AppLog.error('capture.transaction_save_failed', error, stack, {
          'ruleId': rule.id,
          'merchantSource': rule.merchantSource,
          'dateCaptured': match.values.transactionDate != null,
          'timeCaptured': match.values.transactionTime != null,
          'hasDescription': match.values.description != null,
          ...match.categoryMatch.logFields,
        });
        _logCaptureOutcome(email, 'failed', reason: 'save_failed', rule: rule);
        rethrow;
      }
    }
    _logCaptureOutcome(email, 'skipped', reason: 'no_matching_rule');
    return _CaptureOutcome.skipped;
  }

  ({RuleValues values, CategoryMatch categoryMatch})? _matchCaptureRule(
    MailMessage message,
    MailRule rule,
    CategoryRuleSettings categorySettings,
    Map<String, Object>? email,
  ) {
    Map<String, Object>? rejection;
    void trace(String event, Map<String, Object> fields) {
      switch (event) {
        case 'sender_checked' when fields['matched'] == false:
          rejection = {'reason': 'sender_mismatch'};
        case 'block_failed':
          rejection = {
            'reason': fields['reason'] ?? 'template_mismatch',
            'source': ?fields['source'],
            'block': ?fields['block'],
            'part': ?fields['part'],
            'afterField': ?fields['afterField'],
            'beforeField': ?fields['beforeField'],
          };
        case 'field_rejected':
          rejection = {
            'reason': ?fields['reason'],
            'source': ?fields['source'],
            'field': ?fields['field'],
            'block': ?fields['block'],
          };
      }
    }

    final values = rule.match(message, trace: email == null ? null : trace);
    final match = values == null
        ? null
        : (
            values: values,
            categoryMatch: categorySettings.resolve(values, rule.direction),
          );
    if (email != null) {
      AppLog.debug('capture.rule_evaluated', {
        ...email,
        'ruleId': rule.id,
        'ruleName': rule.name,
        'matched': match != null,
        if (match != null) ...{
          'merchantSource': rule.merchantSource,
          'hasDescription': match.values.description != null,
        },
        if (match != null && rule.configuredValues.isNotEmpty)
          'configuredFields': [
            for (final field in rule.configuredValues.keys) field.name,
          ],
        if (match == null) ...?rejection else ...match.categoryMatch.logFields,
      });
    }
    return match;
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
