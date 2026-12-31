import 'package:flutter/services.dart';

import 'app_log.dart';
import 'imap.dart';
import 'inbox_cache.dart';
import 'mailbox.dart';
import 'outlook.dart';
import 'workspace.dart';

class AndroidMailSync {
  const AndroidMailSync();

  static const channel = MethodChannel('cointrail/sync');
  static const _recent = Duration(minutes: 1);
  static const _disconnected = 'This mailbox is no longer connected.';

  Future<void> schedule({required bool enabled}) =>
      channel.invokeMethod<void>('schedule', {'enabled': enabled});

  Future<List<String>> request({
    bool force = false,
    bool rulesChanged = false,
    String? mailboxId,
  }) async {
    final result = await channel.invokeMapMethod<String, Object?>('request', {
      'force': force || mailboxId != null,
      'rulesChanged': rulesChanged,
      'mailboxId': ?mailboxId,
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

  Future<void> cancelReconnectNotification(String mailboxId) async {
    try {
      await channel.invokeMethod<void>('cancelReconnectNotification', {
        'mailboxId': mailboxId,
      });
      AppLog.debug('sync.reconnect_notification_cancelled');
    } catch (error, stack) {
      AppLog.error('sync.reconnect_notification_cancel_failed', error, stack);
    }
  }

  Future<void> runWorker({OutlookHttpTransport? outlookTransport}) async {
    final elapsed = Stopwatch()..start();
    var mailboxCount = 0;
    var completed = 0;
    var skippedRecent = 0;
    var skippedDisconnected = 0;
    var reconnectRequired = 0;
    var targeted = false;
    var retry = false;
    final failures = <String>[];
    try {
      final request = await channel.invokeMapMethod<String, Object?>('ready');
      final mailboxId = request?['mailboxId'] as String?;
      targeted = mailboxId != null;
      final force = targeted || request?['force'] == true;
      final notifyInBackground =
          !targeted && request?['notifyTransactions'] == true;
      const store = CointrailStore();
      final workspace = MailWorkspace(
        store,
        outlookTransport: outlookTransport,
      );
      final cache = InboxCache(store, shared: true);
      final (accounts, rules, categorySettings) = await (
        store.accounts(),
        store.rules(),
        store.categoryRuleSettings(),
      ).wait;
      final selected = mailboxId == null
          ? accounts
          : accounts.where((account) => account.id == mailboxId).toList();
      mailboxCount = selected.length;
      if (targeted && selected.isEmpty) failures.add(_disconnected);
      AppLog.debug('sync.worker_requested', {
        'targeted': targeted,
        'force': force,
        'mailboxes': mailboxCount,
      });
      for (final account in selected) {
        try {
          await withMailbox(account.id, () async {
            if (!await store.hasMailbox(account.id)) {
              skippedDisconnected++;
              if (targeted) failures.add(_disconnected);
              return;
            }
            if (!await store.reconnectRequired(account.id)) {
              if (!force && await _syncedRecently(store, account.id)) {
                skippedRecent++;
                return;
              }
              try {
                await workspace.syncAccount(
                  account,
                  rules,
                  categorySettings: categorySettings,
                  cache: cache,
                  onTransactionSaved: notifyInBackground
                      ? _notifyTransactionSaved
                      : null,
                );
                await store.markMailboxSynced(account.id, DateTime.now());
                completed++;
                return;
              } on MailboxReconnectRequired catch (error, stack) {
                AppLog.error('sync.mailbox_authorization_failed', error, stack);
                await store.setReconnectRequired(account.id);
                AppLog.info('sync.mailbox_reconnect_required');
              }
            }
            reconnectRequired++;
            AppLog.debug('sync.mailbox_paused_for_reconnect');
            if (targeted) failures.add('Reconnect this mailbox and try again.');
            if (notifyInBackground) {
              await _notifyMailboxReconnectRequired(store, account.id);
            }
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
      'targeted': targeted,
      'mailboxes': mailboxCount,
      'completed': completed,
      'skippedRecent': skippedRecent,
      'skippedDisconnected': skippedDisconnected,
      'reconnectRequired': reconnectRequired,
      'failures': failures.length,
      'retry': retry,
      'elapsedMs': elapsed.elapsedMilliseconds,
    });
    await channel.invokeMethod<void>('finished', {
      'retry': retry,
      'failures': failures,
    });
  }

  Future<void> _notifyMailboxReconnectRequired(
    CointrailStore store,
    String mailboxId,
  ) async {
    try {
      if (await store.reconnectNotificationPosted(mailboxId)) return;
      AppLog.debug('sync.reconnect_notification_requested');
      final posted = await channel.invokeMethod<bool>(
        'notifyMailboxReconnectRequired',
        {'mailboxId': mailboxId},
      );
      if (posted == true) {
        await store.markReconnectNotificationPosted(mailboxId);
        AppLog.info('sync.reconnect_notification_posted');
      } else {
        AppLog.debug('sync.reconnect_notification_skipped');
      }
    } catch (error, stack) {
      AppLog.error('sync.reconnect_notification_failed', error, stack);
    }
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
