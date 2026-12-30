import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;
import 'package:uuid/uuid.dart';

import 'app_log.dart';
import 'imap.dart';
import 'inbox_cache.dart';
import 'mail_content.dart';
import 'payment_mode.dart';
import 'rules.dart';
import 'transaction_category.dart';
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

enum _CaptureOutcome { saved, duplicate, skipped }

class CointrailStore {
  const CointrailStore();

  static const channel = MethodChannel('cointrail/storage');
  static const _themeKey = 'settings/theme';
  static const _categoryRulesKey = 'settings/categoryRules';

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

  Future<List<MailboxAccount>> accounts() async => [
    for (final value in await _values('account/'))
      MailboxAccount.fromJson(value),
  ];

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
    await _delete('mailSync/${account.id}');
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
    RuleValues values, {
    required CategoryMatch categoryMatch,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    final transaction = SavedTransaction(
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
      paymentMode: rule.paymentMode,
      category: categoryMatch.category,
    );
    final inserted = await store.saveTransaction(transaction);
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
  }) async {
    if (rules.isEmpty) return;
    void showStage(String stage) => onProgress(CaptureProgress(stage: stage));
    final bySender = _rulesBySender(rules);
    showStage('Connecting to mailbox…');
    final session = await connect(account, onProgress: showStage);
    try {
      showStage('Searching for emails…');
      final uids = await session.searchSentDateRange(
        start,
        end,
        senders: bySender.keys.toList(),
      );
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
        categorySettings,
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
      _logDownloads(session);
      session.close();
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
    final session = await connect(account);
    try {
      final cursor = await store.cursor(account.id);
      final sameInbox = cursor?.uidValidity == session.uidValidity;
      final previousUid = sameInbox ? cursor!.lastUid : 0;
      if (cache != null) {
        await _syncCachedInbox(
          account.id,
          session,
          cache,
          bySender,
          categorySettings,
          previousUid: previousUid,
          checkpointReset: !sameInbox,
          elapsed: elapsed,
          onTransactionSaved: onTransactionSaved,
        );
        return;
      }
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
        categorySettings,
        onTransactionSaved: onTransactionSaved,
        onOutcome: (outcome) {
          if (outcome == _CaptureOutcome.saved) saved++;
        },
        onBatch: (lastUid) => store.saveCursor(
          account.id,
          InboxCursor(session.uidValidity, lastUid),
        ),
      );
      _logSync(uids.length, saved, !sameInbox, elapsed);
    } finally {
      _logDownloads(session);
      session.close();
    }
  }

  void _logDownloads(ImapSession session) {
    if (session.downloadedMessages == 0) return;
    AppLog.info('mailbox.messages_downloaded', {
      'messages': session.downloadedMessages,
      'bytes': session.downloadedBytes,
    });
  }

  Future<void> _syncCachedInbox(
    String accountId,
    ImapSession session,
    InboxCache cache,
    Map<String, List<MailRule>> bySender,
    CategoryRuleSettings categorySettings, {
    required int previousUid,
    required bool checkpointReset,
    required Stopwatch elapsed,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    final validity = session.uidValidity;
    final index = await cache.index(accountId, allowExpired: true);
    final live = await session.search();
    await cache.validate(accountId, validity);

    final newest = live.reversed.take(InboxCache.pageSize).toSet();
    final lastServerUid = live.lastOrNull ?? 0;
    final lastIndexed = switch (index) {
      (
        validity: final cachedValidity,
        uids: _,
        syncedThrough: final syncedThrough?,
      )
          when cachedValidity == validity =>
        syncedThrough,
      _ when checkpointReset => lastServerUid,
      _ => previousUid,
    };
    final pending = bySender.isEmpty
        ? const <int>{}
        : live.where((uid) => uid > previousUid).toSet();
    final requested = [
      for (final uid in live)
        if (uid > lastIndexed || pending.contains(uid) || newest.contains(uid))
          uid,
    ];
    final unavailable = <int>{};
    final resolvedPageHeaders = <int>{};
    var saved = 0;
    (Object, StackTrace)? captureFailure;
    if (bySender.isNotEmpty && checkpointReset) {
      try {
        await store.saveCursor(accountId, InboxCursor(validity, 0));
      } catch (error, stack) {
        captureFailure = (error, stack);
      }
    }

    for (var offset = 0; offset < requested.length; offset += _scanBatchSize) {
      final batch = requested.skip(offset).take(_scanBatchSize).toList();
      final headers = await _cacheHeaders(cache, accountId, session, batch);
      unavailable.addAll(batch.where((uid) => !headers.containsKey(uid)));
      resolvedPageHeaders.addAll(headers.keys.where(newest.contains));
      final capture = batch.where(pending.contains).toList();
      if (capture.isEmpty || captureFailure != null) continue;
      try {
        await _scanBatch(
          session,
          capture,
          headers,
          bySender,
          categorySettings,
          onTransactionSaved: onTransactionSaved,
          onOutcome: (outcome) {
            if (outcome == _CaptureOutcome.saved) saved++;
          },
        );
        await store.saveCursor(accountId, InboxCursor(validity, capture.last));
      } catch (error, stack) {
        // Cache later mail even if import has to retry from this batch.
        captureFailure = (error, stack);
      }
    }

    final ordered = live.reversed
        .where((uid) => !unavailable.contains(uid))
        .toList();
    while (true) {
      final missing = ordered
          .take(InboxCache.pageSize)
          .where((uid) => !resolvedPageHeaders.contains(uid))
          .toList();
      if (missing.isEmpty) break;
      // A message can disappear between SEARCH and FETCH. Backfill its slot.
      final headers = await _cacheHeaders(cache, accountId, session, missing);
      resolvedPageHeaders.addAll(headers.keys);
      final gone = missing.where((uid) => !headers.containsKey(uid)).toSet();
      ordered.removeWhere(gone.contains);
    }
    await cache.prune(accountId, validity, ordered.toSet());
    await cache.saveIndex(
      accountId,
      validity,
      ordered,
      syncedThrough: lastServerUid,
    );
    AppLog.debug('sync.inbox_indexed', {
      'messages': ordered.length,
      'transactionCandidates': pending.length,
      'transactionsSaved': saved,
    });
    if (captureFailure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
    _logSync(
      pending.length,
      saved,
      checkpointReset && bySender.isNotEmpty,
      elapsed,
    );
  }

  Future<Map<int, MailHeader>> _cacheHeaders(
    InboxCache cache,
    String accountId,
    ImapSession session,
    List<int> uids,
  ) async {
    final validity = session.uidValidity;
    final cached = await cache.headers(accountId, validity, uids);
    final missing = uids.where((uid) => !cached.containsKey(uid)).toList();
    if (missing.isEmpty) return cached;
    final fetched = await session.headers(missing);
    await cache.saveHeaders(accountId, validity, fetched);
    AppLog.debug('sync.headers_fetched', {
      'requested': missing.length,
      'received': fetched.length,
      'reused': cached.length,
    });
    return {...cached, for (final header in fetched) header.uid: header};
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
    ImapSession session,
    List<int> uids,
    Map<String, List<MailRule>> bySender,
    CategoryRuleSettings categorySettings, {
    bool logMessages = false,
    void Function(_CaptureOutcome)? onOutcome,
    Future<void> Function(int)? onBatch,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    for (var index = 0; index < uids.length; index += _scanBatchSize) {
      final batch = uids.skip(index).take(_scanBatchSize).toList();
      final headers = <int, MailHeader>{
        for (final header in await session.headers(batch)) header.uid: header,
      };
      await _scanBatch(
        session,
        batch,
        headers,
        bySender,
        categorySettings,
        logMessages: logMessages,
        offset: index,
        onOutcome: onOutcome,
        onTransactionSaved: onTransactionSaved,
      );
      if (onBatch != null) await onBatch(batch.last);
    }
  }

  Future<void> _scanBatch(
    ImapSession session,
    List<int> batch,
    Map<int, MailHeader> headers,
    Map<String, List<MailRule>> bySender,
    CategoryRuleSettings categorySettings, {
    bool logMessages = false,
    int offset = 0,
    void Function(_CaptureOutcome)? onOutcome,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    final downloads = StreamIterator(
      session.messages([
        for (final uid in batch)
          if (bySender.containsKey(headers[uid]?.sender)) uid,
      ]),
    );
    try {
      for (final (index, uid) in batch.indexed) {
        final header = headers[uid];
        final email = logMessages
            ? <String, Object>{
                'emailPosition': offset + index + 1,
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
            downloads,
            candidates,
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

  /// Captures the next message from [downloads].
  Future<_CaptureOutcome> _captureMessage(
    StreamIterator<MailDownload> downloads,
    List<MailRule> rules,
    CategoryRuleSettings categorySettings, {
    Map<String, Object>? email,
    Future<void> Function(SavedTransaction transaction)? onTransactionSaved,
  }) async {
    final MailDownload download;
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
        if (match != null) 'merchantSource': rule.merchantSource,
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
