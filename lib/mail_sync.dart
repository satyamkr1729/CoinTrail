import 'package:flutter/services.dart';

import 'app_log.dart';
import 'imap.dart';
import 'inbox_cache.dart';
import 'workspace.dart';

class AndroidMailSync {
  const AndroidMailSync();

  static const channel = MethodChannel('cointrail/sync');
  static const _recent = Duration(minutes: 1);

  Future<void> schedule({required bool enabled}) =>
      channel.invokeMethod<void>('schedule', {'enabled': enabled});

  Future<List<String>> request({
    bool force = false,
    bool rulesChanged = false,
  }) async {
    final result = await channel.invokeMapMethod<String, Object?>('request', {
      'force': force,
      'rulesChanged': rulesChanged,
    });
    return (result?['failures'] as List?)?.cast<String>() ?? const [];
  }

  void listen(Future<void> Function()? onCompleted) {
    channel.setMethodCallHandler(
      onCompleted == null
          ? null
          : (call) async {
              if (call.method == 'completed') await onCompleted();
            },
    );
  }

  Future<T> withMailbox<T>(String id, Future<T> Function() action) async {
    final arguments = {'id': id};
    await channel.invokeMethod<void>('acquireMailbox', arguments);
    try {
      return await action();
    } finally {
      await channel.invokeMethod<void>('releaseMailbox', arguments);
    }
  }

  Future<void> runWorker() async {
    final elapsed = Stopwatch()..start();
    var mailboxCount = 0;
    var completed = 0;
    var skippedRecent = 0;
    var skippedDisconnected = 0;
    var retry = false;
    final failures = <String>[];
    try {
      final request = await channel.invokeMapMethod<String, Object?>('ready');
      final force = request?['force'] == true;
      final notifyTransactions = request?['notifyTransactions'] == true;
      const store = CointrailStore();
      const workspace = MailWorkspace(store);
      final cache = InboxCache(store, shared: true);
      final (accounts, rules, categorySettings) = await (
        store.accounts(),
        store.rules(),
        store.categoryRuleSettings(),
      ).wait;
      mailboxCount = accounts.length;
      for (final account in accounts) {
        try {
          await withMailbox(account.id, () async {
            if (!await store.hasMailbox(account.id)) {
              skippedDisconnected++;
              return;
            }
            if (!force && await _syncedRecently(store, account.id)) {
              skippedRecent++;
              return;
            }
            await workspace.syncAccount(
              account,
              rules,
              categorySettings: categorySettings,
              cache: cache,
              onTransactionSaved: notifyTransactions
                  ? _notifyTransactionSaved
                  : null,
            );
            await store.markMailboxSynced(account.id, DateTime.now());
            completed++;
          });
        } catch (error, stack) {
          AppLog.error('sync.mailbox_failed', error, stack);
          failures.add('Mail sync delayed for ${account.username}.');
          retry =
              retry ||
              (error is! ImapAuthenticationFailed && error is! FormatException);
        }
      }
    } catch (error, stack) {
      AppLog.error('sync.worker_failed', error, stack);
      failures.add('Mail sync could not finish.');
      retry = true;
    }
    AppLog.info('sync.worker_completed', {
      'mailboxes': mailboxCount,
      'completed': completed,
      'skippedRecent': skippedRecent,
      'skippedDisconnected': skippedDisconnected,
      'failures': failures.length,
      'retry': retry,
      'elapsedMs': elapsed.elapsedMilliseconds,
    });
    await channel.invokeMethod<void>('finished', {
      'retry': retry,
      'failures': failures,
    });
  }

  Future<void> _notifyTransactionSaved(SavedTransaction transaction) async {
    AppLog.debug('sync.transaction_notification_requested');
    final posted = await channel.invokeMethod<bool>('notifyTransactionSaved', {
      'hash': transaction.hash,
      'merchant': transaction.values.merchantDisplayName,
      'amount': transaction.values.amount,
      'direction': transaction.direction.name,
    });
    if (posted == true) {
      AppLog.info('sync.transaction_notification_posted');
    } else {
      AppLog.debug('sync.transaction_notification_skipped');
    }
  }

  Future<bool> _syncedRecently(CointrailStore store, String accountId) async {
    final completed = await store.lastMailboxSync(accountId);
    if (completed == null) return false;
    final elapsed = DateTime.now().difference(completed);
    return !elapsed.isNegative && elapsed < _recent;
  }
}
