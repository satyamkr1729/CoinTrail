import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' show ThemeMode;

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
    required this.demo,
  });

  factory SavedTransaction.fromJson(Map<String, dynamic> json) =>
      SavedTransaction(
        hash: json['hash'] as String,
        subject: json['subject'] as String,
        sender: json['sender'] as String,
        ruleName: json['ruleName'] as String,
        values: RuleValues.fromJson(json['values'] as Map<String, dynamic>),
        date: DateTime.parse(json['date'] as String),
        demo: json['demo'] as bool,
      );

  final String hash;
  final String subject;
  final String sender;
  final String ruleName;
  final RuleValues values;
  final DateTime date;
  final bool demo;

  Map<String, dynamic> toJson() => {
    'hash': hash,
    'subject': subject,
    'sender': sender,
    'ruleName': ruleName,
    'values': values.toJson(),
    'date': date.toIso8601String(),
    'demo': demo,
  };
}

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
    final rows = await channel.invokeListMethod<String>('listTransactions');
    return [
      for (final row in rows ?? <String>[])
        SavedTransaction.fromJson(_json(row)),
    ];
  }

  Future<bool> saveTransaction(SavedTransaction transaction) async =>
      await channel.invokeMethod<bool>('insertTransaction', {
        'hash': transaction.hash,
        'value': jsonEncode(transaction.toJson()),
      }) ??
      false;

  Map<String, dynamic> _json(String value) =>
      jsonDecode(value) as Map<String, dynamic>;
}

class MailWorkspace {
  const MailWorkspace(this.store, {this.openSession});

  final CointrailStore store;
  final ImapConnector? openSession;

  Future<ImapSession> connect(MailboxAccount account) async {
    final password = await store.password(account.id);
    if (password == null) {
      throw const FormatException(
        'Mailbox credentials are missing. Reconnect this mailbox.',
      );
    }
    return _signIn(account, password);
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
      } on Exception {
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
    required bool demo,
  }) => store.saveTransaction(
    SavedTransaction(
      hash: message.hash,
      subject: message.header.subject,
      sender: message.header.sender,
      ruleName: rule.name,
      values: values,
      date: resolveTransactionTimestamp(
        sentAt: message.header.date ?? DateTime.now(),
        sentOffsetMinutes: message.header.sentOffsetMinutes,
        date: values.transactionDate,
        time: values.transactionTime,
      ),
      demo: demo,
    ),
  );

  Future<void> syncAccount(MailboxAccount account, List<MailRule> rules) async {
    if (rules.isEmpty) return;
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
      for (var index = 0; index < uids.length; index += 20) {
        final batch = uids.skip(index).take(20).toList();
        final headers = <int, MailHeader>{
          for (final header in await session.headers(batch)) header.uid: header,
        };
        for (final uid in batch) {
          final candidates = bySender[headers[uid]?.sender];
          if (candidates != null) {
            try {
              final message = await session.message(uid);
              if (message != null) {
                for (final rule in candidates) {
                  final values = rule.match(message);
                  if (values == null) continue;
                  await saveMatch(message, rule, values, demo: false);
                  break;
                }
              }
            } on ImapMessageTooLarge {
              // Keep later messages moving. Oversized messages remain visible
              // in the inbox and opening one explains the detail limit.
            }
          }
        }
        await store.saveCursor(
          account.id,
          InboxCursor(session.uidValidity, batch.last),
        );
      }
    } finally {
      session.close();
    }
  }
}
