import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cointrail/imap.dart';
import 'package:cointrail/inbox_cache.dart';
import 'package:cointrail/mail_content.dart';
import 'package:cointrail/mail_sync.dart';
import 'package:cointrail/mailbox.dart' show MailboxProvider;
import 'package:cointrail/main.dart' show MyApp;
import 'package:cointrail/outlook.dart' show OutlookHttpTransport;
import 'package:cointrail/outlook_auth.dart';
import 'package:cointrail/rules.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures/outlook_server.dart';
import 'sent_date.dart';

const _primary = MailboxAccount.imap(
  id: 'primary',
  host: 'imap.example.test',
  port: 993,
  username: 'primary@example.test',
);
const _secondary = MailboxAccount.imap(
  id: 'secondary',
  host: 'imap.example.test',
  port: 993,
  username: 'secondary@example.test',
);
const _outlook = MailboxAccount.outlook(
  id: 'outlook-mailbox',
  username: 'person@outlook.com',
  authorizationId: 'outlook-auth',
);
const _gmail = MailboxAccount.gmail(
  id: 'gmail-mailbox',
  username: 'person@gmail.com',
);
const _reconnectBanner = 'Mailbox needs reconnecting';

void main() {
  testWidgets('Adds a mailbox using the shared provider and connection flow', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final workspace = _TestWorkspace(const []);
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');
    expect(find.text('No mailboxes connected'), findsOneWidget);
    expect(find.byType(Card), findsNothing);

    await tester.tap(_addMailbox);
    await tester.pumpAndSettle();
    expect(
      logs,
      contains('Cointrail DEBUG mailbox.add_opened {"mailboxes":0}'),
    );
    expect(find.text('Gmail'), findsOneWidget);
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextFormField, 'IMAP server'),
      _primary.host!,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Username or email address'),
      _primary.username,
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Password or app password'),
      'app-password',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(AppBar, 'Mailboxes'), findsOneWidget);
    expect(_cardFor(_primary), findsOneWidget);
    expect(workspace.commands.values.single, contains('EXAMINE INBOX'));
  });

  for (final size in const [Size(360, 640), Size(1200, 800)]) {
    testWidgets('Keeps Add clear of the mailboxes at '
        '${size.width}x${size.height}', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = size;
      addTearDown(tester.view.reset);
      final accounts = [
        for (var index = 1; index <= 20; index++)
          MailboxAccount.imap(
            id: 'mailbox-$index',
            host: 'imap.example.test',
            port: 993,
            username: 'person$index@example.test',
          ),
      ];
      final workspace = _TestWorkspace(accounts);
      await workspace.start(tester);
      await _openMenuItem(tester, 'Mailboxes');

      final column = tester.getRect(find.byType(ListView));
      expect(column.width, size.width > 760 ? 760 : size.width);
      expect(column.center.dx, size.width / 2);
      expect(
        tester.getBottomRight(_addMailbox),
        Offset(column.right - 16, size.height - 16),
      );
      expect(tester.getRect(_cardFor(accounts.first)).top, column.top + 10);

      await tester.drag(find.byType(ListView), const Offset(0, -5000));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_cardFor(accounts.last)).bottom,
        lessThan(tester.getRect(_addMailbox).top),
      );
    });
  }

  testWidgets('Outlook sign-in handles cancellation and missing setup', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const []);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(
      () => messenger.setMockMethodCallHandler(OutlookAuth.channel, null),
    );
    var attempts = 0;
    messenger.setMockMethodCallHandler(OutlookAuth.channel, (call) async {
      expect(call.method, 'authorize');
      expect(call.arguments, isEmpty);
      if (++attempts == 1) return null;
      throw PlatformException(code: 'unconfigured');
    });
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');

    await _chooseOutlook(tester);
    expect(find.text('No mailboxes connected'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    await _chooseOutlook(tester);
    expect(find.text('No mailboxes connected'), findsOneWidget);
    expect(
      find.text('Outlook sign-in is not configured for this build.'),
      findsOneWidget,
    );
    expect(attempts, 2);
  });

  testWidgets('Connects, refreshes, reconnects, and disconnects Outlook', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary]);
    final server = OutlookServer()..receive('older', subject: 'Older receipt');
    const store = CointrailStore();
    await workspace.start(tester, outlookTransport: server.request);
    await _openMenuItem(tester, 'Mailboxes');
    await _chooseOutlook(tester);

    final account = (await store.accounts()).singleWhere(
      (account) => account.provider == MailboxProvider.outlook,
    );
    expect(account.username, server.email);
    expect(_cardFor(_primary), findsOneWidget);
    expect(
      find.descendant(of: _cardFor(account), matching: find.byIcon(Icons.mail)),
      findsOneWidget,
    );
    expect(server.requests, ['profile', 'delta start']);

    await tester.tap(find.text(server.email));
    await tester.pumpAndSettle();
    expect(find.text('${server.email} · Outlook'), findsOneWidget);
    expect(find.text('Older receipt'), findsOneWidget);

    server.receive('recent', subject: 'Recent receipt');
    await tester.tap(find.byTooltip('Refresh inbox'));
    await tester.pumpAndSettle();
    expect(find.text('Recent receipt'), findsOneWidget);
    expect(server.requests, contains('delta 1'));

    await store.setReconnectRequired(account.id);
    await _resume(tester);
    final cursor = await store.cursor(account.id);
    server
      ..authorizationId = 'new-sign-in'
      ..receive('last', subject: 'Last receipt');
    await tester.tap(find.text('Reconnect'));
    await tester.pumpAndSettle();
    expect(server.signInHints, [null, server.email]);
    expect(cursor?.token, isNot(server.checkpoint.token));
    expect((await store.cursor(account.id))?.token, server.checkpoint.token);
    expect(await store.reconnectRequired(account.id), isFalse);
    expect(find.text(_reconnectBanner), findsNothing);
    expect(find.text('Last receipt'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _disconnect(tester, account);
    expect(_cardFor(account), findsNothing);
    expect(_cardFor(_primary), findsOneWidget);
    expect(server.removedAuthorizations, ['new-sign-in']);
    expect(await store.inboxHeaders(account.id), isNull);
  });

  testWidgets('Shows Outlook connection progress and a sign-in failure', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const []);
    final server = OutlookServer()..statuses['delta start'] = 401;
    final read = Completer<void>();
    await workspace.start(
      tester,
      outlookTransport:
          (method, uri, {required headers, required maxBytes, body}) async {
            if (uri.path.endsWith('/delta')) await read.future;
            return server.request(
              method,
              uri,
              headers: headers,
              maxBytes: maxBytes,
              body: body,
            );
          },
    );
    await _openMenuItem(tester, 'Mailboxes');
    final add = find.byType(FloatingActionButton);
    expect(tester.widget<FloatingActionButton>(add).onPressed, isNotNull);
    await tester.tap(_addMailbox);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Outlook'));
    await _finishNavigation(tester);
    expect(find.text('Reading your inbox…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.widget<FloatingActionButton>(add).onPressed, isNull);

    read.complete();
    await tester.pumpAndSettle();
    expect(
      find.text('Outlook sign-in could not finish. Try again.'),
      findsOneWidget,
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.widget<FloatingActionButton>(add).onPressed, isNotNull);
    expect(find.text('No mailboxes connected'), findsOneWidget);
    expect(server.removedAuthorizations, ['outlook-auth']);
  });

  for (final android in [false, true]) {
    testWidgets(
      'Pages and searches Outlook ${android ? 'on Android' : 'in the app'}',
      (tester) async {
        final workspace = _TestWorkspace(const [_outlook]);
        final server = OutlookServer();
        for (var index = 1; index <= 25; index++) {
          server.receive('mail-$index', subject: 'Receipt $index');
        }
        await const CointrailStore().saveCursor(_outlook.id, server.checkpoint);
        await workspace.start(
          tester,
          android: android,
          outlookTransport: server.request,
        );
        await _openMenuItem(tester, 'Mailboxes');
        await tester.tap(find.text(_outlook.username));
        await tester.pumpAndSettle();
        expect(find.text('1–20 of 25'), findsOneWidget);
        expect(find.text('Receipt 25'), findsOneWidget);

        server.requests.clear();
        await tester.scrollUntilVisible(
          find.byTooltip('Next page'),
          300,
          scrollable: _inboxScroll,
        );
        await tester.tap(find.byTooltip('Next page'));
        await tester.pumpAndSettle();
        expect(find.text('Page 2 of 2'), findsOneWidget);
        expect(server.requests, ['headers mail-5 mail-4 mail-3 mail-2 mail-1']);

        server.requests.clear();
        await tester.tap(find.text('Search emails'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Subject contains'),
          'receipt 24',
        );
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();
        expect(find.text('1–1 of 1'), findsOneWidget);
        expect(find.text('Receipt 24'), findsOneWidget);
        expect(server.requests, ['search']);
      },
    );
  }

  for (final (account, date, subjectLabel) in [
    (_gmail, 'Mar 9, 2025', 'Subject words'),
    (_primary, 'Mar 5, 2025', 'Subject contains'),
  ]) {
    testWidgets(
      'Shows the ${account.provider.name} date and subject search label',
      (tester) async {
        final workspace = _TestWorkspace([account]);
        await workspace.cacheInbox(
          account,
          'Delayed receipt',
          date: DateTime(2025, 3, 5),
          receivedAt: DateTime(2025, 3, 9),
        );
        await workspace.start(tester, android: true);
        await _openMenuItem(tester, 'Mailboxes');
        await tester.tap(find.text(account.username));
        await tester.pumpAndSettle();
        expect(find.text('Delayed receipt'), findsOneWidget);
        expect(find.text(date), findsOneWidget);

        await tester.tap(find.text('Search emails'));
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(TextFormField, subjectLabel),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets('A mailbox being disconnected cannot be reconnected', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_outlook]);
    final server = OutlookServer();
    const store = CointrailStore();
    await store.saveCursor(_outlook.id, server.checkpoint);
    await store.setReconnectRequired(_outlook.id);
    await workspace.start(tester, outlookTransport: server.request);
    await _openMenuItem(tester, 'Mailboxes');
    await tester.tap(find.text(_outlook.username));
    await tester.pumpAndSettle();
    final reconnect = find.widgetWithText(TextButton, 'Reconnect');
    expect(tester.widget<TextButton>(reconnect).onPressed, isNotNull);

    final removal = server.holdRemoval = Completer<void>();
    await tester.tap(find.byTooltip('Disconnect mailbox'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
    await _finishNavigation(tester);
    expect(tester.widget<TextButton>(reconnect).onPressed, isNull);

    removal.complete();
    await tester.pumpAndSettle();
    expect(server.signInHints, isEmpty);
    expect(await store.accounts(), isEmpty);
    expect(find.text('Connect a mailbox'), findsOneWidget);
  });

  testWidgets('The IMAP form points personal Outlook hosts to Outlook', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const []);
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');
    await tester.tap(_addMailbox);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Other'));
    await tester.pumpAndSettle();

    final hint = find.text(
      'Choose Outlook to connect a personal Microsoft mailbox.',
    );
    for (final (host, blocked) in const [
      ('imap-mail.outlook.com', true),
      ('imap.hotmail.com', true),
      ('live.com', true),
      ('outlook.office365.com', false),
      ('imap.notoutlook.com', false),
    ]) {
      await tester.enterText(
        find.widgetWithText(TextFormField, 'IMAP server'),
        host,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pumpAndSettle();
      expect(hint, blocked ? findsOneWidget : findsNothing, reason: host);
    }
    expect(workspace.commands, isEmpty);
  });

  testWidgets('Opens each Inbox and disconnects the selected card only', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.cacheInbox(_primary, 'Primary receipt');
    await workspace.cacheInbox(_secondary, 'Secondary receipt');
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');
    expect(_cardFor(_primary), findsOneWidget);
    expect(_cardFor(_secondary), findsOneWidget);

    await tester.tap(find.text(_secondary.username));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Inbox'), findsOneWidget);
    expect(find.text(_secondary.label), findsOneWidget);
    expect(find.text('Secondary receipt'), findsOneWidget);
    expect(find.text('Primary receipt'), findsNothing);
    expect(find.text('Add mailbox'), findsOneWidget);
    expect(find.byTooltip('Disconnect mailbox'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Mailboxes'), findsOneWidget);

    await tester.tap(_action(_primary, 'Disconnect mailbox'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Remove the saved sign-in'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(_cardFor(_primary), findsOneWidget);

    await _disconnect(tester, _primary);
    expect(_cardFor(_primary), findsNothing);
    expect(_cardFor(_secondary), findsOneWidget);
    expect(workspace.removedPasswords, [_primary.id]);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _openMenuItem(tester, 'Email rules');
    await tester.tap(find.text('Create & test rules'));
    await tester.pumpAndSettle();
    expect(find.text('Secondary receipt'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _openMenuItem(tester, 'Mailboxes');
    await _disconnect(tester, _secondary);
    expect(find.byType(Card), findsNothing);
    expect(_addMailbox, findsOneWidget);
    expect(workspace.removedPasswords, [_primary.id, _secondary.id]);
  });

  testWidgets('Reloads the tapped mailbox and keeps other cards usable', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.cacheInbox(_primary, 'Primary receipt');
    await workspace.cacheInbox(_secondary, 'Earlier receipt');
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');

    final reload = workspace.holdReload();
    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pump();
    expect(workspace.requestedMailboxes, [null, _secondary.id]);
    final otherReload = tester.widget<IconButton>(
      _action(_primary, 'Reload mailbox'),
    );
    expect(otherReload.onPressed, isNull);
    expect(
      tester
          .widget<IconButton>(_action(_primary, 'Disconnect mailbox'))
          .onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<IconButton>(_action(_secondary, 'Disconnect mailbox'))
          .onPressed,
      isNull,
    );
    expect(
      find.descendant(of: _cardFor(_secondary), matching: _reloadProgress),
      findsOneWidget,
    );

    await tester.tap(find.text(_primary.username));
    await tester.pumpAndSettle();
    expect(find.text('Primary receipt'), findsOneWidget);
    await tester.pageBack();
    await _finishNavigation(tester);

    await workspace.cacheInbox(_secondary, 'New receipt');
    await const CointrailStore().saveTransaction(
      SavedTransaction.manualDraft(DateTime.now()).copyWith(
        values: const RuleValues(amountMinor: 1200, merchant: 'New merchant'),
      ),
    );
    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(find.text('Sync completed'), findsOneWidget);
    expect(_reloadProgress, findsNothing);

    await tester.tap(find.text(_secondary.username));
    await tester.pumpAndSettle();
    expect(find.text('New receipt'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('New merchant'), findsOneWidget);
  });

  testWidgets('A failed reload clears progress and can be retried', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary]);
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');

    final reload = workspace.holdReload();
    await tester.tap(_action(_primary, 'Reload mailbox'));
    await tester.pump();
    const failure = 'Mail sync delayed.';
    reload.complete({
      'failures': [failure],
    });
    await tester.pumpAndSettle();
    expect(find.textContaining(failure), findsOneWidget);
    expect(_reloadProgress, findsNothing);

    await tester.tap(_action(_primary, 'Reload mailbox'));
    await tester.pumpAndSettle();
    expect(workspace.requestedMailboxes, [null, _primary.id, _primary.id]);
  });

  testWidgets('Foreground reload refreshes Inbox with no email rules', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.cacheInbox(_secondary, 'An old receipt');
    await workspace.start(tester);
    await _openMenuItem(tester, 'Mailboxes');
    expect(workspace.commands, isEmpty);

    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pumpAndSettle();
    expect(find.text('Sync completed'), findsOneWidget);
    expect(workspace.commands.keys, [_secondary.id]);
    expect(workspace.commands[_secondary.id], contains('UID SEARCH ALL'));
    expect((await const CointrailStore().cursor(_secondary.id))?.token, '1');

    await tester.tap(find.text(_secondary.username));
    await tester.pumpAndSettle();
    expect(find.text('This inbox is empty'), findsOneWidget);
    expect(find.text('An old receipt'), findsNothing);
    expect(
      workspace.commands[_secondary.id]!.where((cmd) => cmd == 'EXAMINE INBOX'),
      hasLength(1),
    );
  });

  testWidgets('Foreground reload captures matching mail only once', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    const store = CointrailStore();
    await _saveReceiptRule();
    await workspace.start(tester);
    workspace.commands.clear();
    workspace.messages[_primary.id] = {2: _receipt};
    workspace.messages[_secondary.id] = {2: _receipt};
    await _openMenuItem(tester, 'Mailboxes');
    await _reloadWithMessageParsing(tester, _secondary);

    expect(workspace.commands.keys, [_secondary.id]);
    expect((await store.cursor(_secondary.id))?.token, '2');
    expect((await store.cursor(_primary.id))?.token, '1');
    expect(
      (await store.transactions()).single.values.merchant,
      'Corner Bakery',
    );

    // Replay the receipt as if sync stopped after saving it but before
    // recording its checkpoint.
    await store.saveCursor(
      _secondary.id,
      const InboxCursor(token: '1', generation: '1'),
    );
    await _reloadWithMessageParsing(tester, _secondary);
    expect(workspace.insertAttempts, 2);
    expect(await store.transactions(), hasLength(1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Corner Bakery'), findsOneWidget);
  });

  testWidgets('A historical scan waits for a mailbox reload to finish', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await _saveReceiptRule();
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');
    final reload = workspace.holdReload();
    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pump();

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _startScan(tester);
    expect(find.text('Waiting for mailbox sync…'), findsOneWidget);
    expect(workspace.commands, isEmpty);

    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(find.text('Waiting for mailbox sync…'), findsNothing);
    expect(find.widgetWithText(AppBar, 'Email rules'), findsOneWidget);
    expect(workspace.commands.keys, [_primary.id]);
    expect(
      workspace.commands[_primary.id],
      contains(startsWith('UID SEARCH SENTSINCE')),
    );
  });

  testWidgets('Mailbox actions and automatic syncs wait for a scan', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await _saveReceiptRule();
    await const CointrailStore().setReconnectRequired(_secondary.id);
    await workspace.start(tester, android: true);
    final search = workspace.holdSearch = Completer<void>();
    final createRules = find.widgetWithText(
      FilledButton,
      'Create & test rules',
    );
    final scan = find.widgetWithText(FilledButton, 'Scan mailbox');
    final reconnect = find.widgetWithText(TextButton, 'Reconnect');

    await _startScan(tester);
    expect(find.text('Searching for emails…'), findsOneWidget);
    expect(tester.widget<FilledButton>(createRules).onPressed, isNull);
    expect(tester.widget<FilledButton>(scan).onPressed, isNull);

    void expectMailboxActions(Matcher state) {
      expect(
        tester.widget<FloatingActionButton>(_addMailboxFab).onPressed,
        state,
      );
      for (final account in const [_primary, _secondary]) {
        final card = find.descendant(
          of: _cardFor(account),
          matching: find.byType(ListTile),
        );
        expect(tester.widget<ListTile>(card).onTap, state);
        expect(
          tester
              .widget<IconButton>(_action(account, 'Disconnect mailbox'))
              .onPressed,
          state,
        );
      }
      expect(
        tester
            .widget<IconButton>(_action(_primary, 'Reload mailbox'))
            .onPressed,
        state,
      );
    }

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(_reloadAll).onPressed, isNull);
    expect(tester.widget<TextButton>(reconnect).onPressed, isNull);
    await _openMenuItem(tester, 'Mailboxes');
    expectMailboxActions(isNull);
    await _resume(tester);
    expect(workspace.requestedMailboxes, [null]);

    search.complete();
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(SnackBar, '0 transactions added'),
      findsOneWidget,
    );
    expect(find.widgetWithText(AppBar, 'Mailboxes'), findsOneWidget);
    expectMailboxActions(isNotNull);
    expect(workspace.requestedMailboxes, [null, null]);
    expect(workspace.commands.keys, [_primary.id]);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(_reloadAll).onPressed, isNotNull);
    expect(tester.widget<TextButton>(reconnect).onPressed, isNotNull);
    await _openMenuItem(tester, 'Email rules');
    expect(tester.widget<FilledButton>(createRules).onPressed, isNotNull);
    expect(tester.widget<FilledButton>(scan).onPressed, isNotNull);
  });

  testWidgets('A rule deleted during a scan does not change the scan', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary]);
    await _saveReceiptRule();
    await workspace.start(tester, android: true);
    workspace.messages[_primary.id] = {2: _receipt};
    final search = workspace.holdSearch = Completer<void>();
    await _startScan(tester);
    await tester.tap(find.byTooltip('Delete Card purchase'));
    await _finishNavigation(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await _finishNavigation(tester);
    expect(find.text('No rules yet'), findsOneWidget);

    search.complete();
    await _finishScan(tester);
    expect(
      find.widgetWithText(SnackBar, '1 transaction added'),
      findsOneWidget,
    );
  });

  testWidgets('A scan waiting for a reload can be cancelled immediately', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await _saveReceiptRule();
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');
    final reload = workspace.holdReload();
    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _startScan(tester);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(SnackBar, 'Scan cancelled.\n0 transactions added'),
      findsOneWidget,
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);

    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(workspace.commands, isEmpty);
  });

  testWidgets('Cancelling a scan keeps what it saved and logs the outcome', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final workspace = _TestWorkspace(const [_primary]);
    await _saveReceiptRule();
    await workspace.start(tester, android: true);
    workspace.messages[_primary.id] = {2: _receipt, 3: _receipt};
    final insert = workspace.holdInsert = Completer<void>();
    await _startScan(tester);
    await _pumpUntil(tester, () => workspace.insertAttempts == 1);
    expect(find.text('Processed 0 of 2 emails'), findsOneWidget);
    expect(find.text('Saved 0'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    final cancelling = find.widgetWithText(TextButton, 'Cancelling…');
    expect(tester.widget<TextButton>(cancelling).onPressed, isNull);

    insert.complete();
    await _finishScan(tester);
    final notice = find.widgetWithText(
      SnackBar,
      'Scan cancelled.\n1 transaction added',
    );
    expect(notice, findsOneWidget);
    expect(tester.widget<SnackBar>(notice).backgroundColor, isNull);
    expect(workspace.insertAttempts, 1);
    expect(
      logs,
      containsAllInOrder([
        startsWith('Cointrail DEBUG capture.cancel_requested '),
        allOf(
          startsWith('Cointrail INFO capture.cancelled '),
          contains('"candidates":2,"processed":1,"saved":1'),
        ),
      ]),
    );
    expect(logs, isNot(contains(contains('capture.failed'))));
  });

  testWidgets('Keeps a transaction edit that finishes as a scan ends', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary]);
    const store = CointrailStore();
    await _saveReceiptRule();
    final saved = SavedTransaction.manualDraft(DateTime.now()).copyWith(
      values: const RuleValues(amountMinor: 1200, merchant: 'Bookshop'),
    );
    await store.saveTransaction(saved);
    await workspace.start(tester, android: true);
    workspace.messages[_primary.id] = {2: _receipt};
    final search = workspace.holdSearch = Completer<void>();
    await _startScan(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();

    Future<void> chooseCategory(String label) async {
      await tester.longPress(find.text('Bookshop'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Change category'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(label),
        ),
      );
      await tester.pumpAndSettle();
    }

    await chooseCategory('Groceries');
    expect(find.text('Groceries'), findsOneWidget);
    expect(workspace.requestedMailboxes, [null]);

    final update = workspace.holdUpdate = Completer<void>();
    await chooseCategory('Shopping');
    search.complete();
    await _pumpUntil(tester, () => workspace.insertAttempts == 2);
    await tester.pump();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('Corner Bakery'), findsNothing);

    update.complete();
    await _finishScan(tester);
    expect(
      find.widgetWithText(SnackBar, '1 transaction added'),
      findsOneWidget,
    );
    expect(find.text('Corner Bakery'), findsOneWidget);
    expect(find.text('Shopping'), findsOneWidget);
    expect(
      (await store.transactions())
          .singleWhere((item) => item.hash == saved.hash)
          .category,
      TransactionCategory.shopping,
    );
  });

  testWidgets('Reloads every mailbox and can retry after a failure', (
    tester,
  ) async {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.start(tester, android: true);
    expect(workspace.forcedSyncs, 0);

    var reload = workspace.holdSync();
    await tester.tap(_reloadAll);
    await tester.pump();
    expect(workspace.requestedMailboxes, [null, null]);
    expect(workspace.forcedSyncs, 1);
    expect(_reloadAllProgress, findsOneWidget);
    expect(_reloadAll, findsNothing);

    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(find.text('Sync completed'), findsOneWidget);
    expect(_reloadAllProgress, findsNothing);
    await _dismissNotice(tester);

    const failure = 'Mail sync delayed.';
    reload = workspace.holdSync();
    await tester.tap(_reloadAll);
    await tester.pump();
    reload.complete({
      'failures': [failure],
    });
    await tester.pumpAndSettle();
    expect(find.text(failure), findsOneWidget);
    expect(_reloadAllProgress, findsNothing);
    await _dismissNotice(tester);
    expect(find.byType(SnackBar), findsNothing);

    await tester.tap(_reloadAll);
    await tester.pumpAndSettle();
    expect(find.text('Sync completed'), findsOneWidget);
    expect(workspace.forcedSyncs, 3);

    Iterable<String> logged(String event) =>
        logs.where((line) => line.startsWith('Cointrail $event '));
    expect(logged('DEBUG sync.reload_requested'), hasLength(3));
    expect(logged('INFO sync.reload_completed'), hasLength(2));
    expect(
      logged('INFO sync.reload_completed'),
      everyElement(contains('"elapsedMs":')),
    );
    expect(logged('ERROR sync.reload_failed'), hasLength(1));
    for (final account in const [_primary, _secondary]) {
      expect(logs.join('\n'), isNot(contains(account.username)));
    }
  });

  testWidgets('Reloading every mailbox needs a connected mailbox', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const []);
    await workspace.start(tester, android: true);
    expect(tester.widget<IconButton>(_reloadAll).onPressed, isNull);
  });

  testWidgets('Reloading every mailbox joins an automatic sync', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary]);
    final sync = workspace.holdSync();
    await workspace.start(tester, android: true);
    expect(workspace.requestedMailboxes, [null]);
    expect(_reloadAllProgress, findsNothing);

    await tester.tap(_reloadAll);
    await tester.pump();
    expect(_reloadAllProgress, findsOneWidget);
    sync.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(workspace.requestedMailboxes, [null]);
    expect(find.text('Sync completed'), findsOneWidget);
    expect(_reloadAllProgress, findsNothing);
  });

  testWidgets('Reloading every mailbox waits for a mailbox reload', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.start(tester, android: true);
    await _openMenuItem(tester, 'Mailboxes');
    final reload = workspace.holdReload();
    await tester.tap(_action(_secondary, 'Reload mailbox'));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(_reloadAll);
    await tester.pump();
    expect(_reloadAllProgress, findsOneWidget);
    expect(workspace.requestedMailboxes, [null, _secondary.id]);

    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(workspace.requestedMailboxes, [null, _secondary.id, null]);
    expect(workspace.forcedSyncs, 1);
    expect(_reloadAllProgress, findsNothing);
  });

  testWidgets('A mailbox reload waits for every mailbox to reload', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary, _secondary]);
    await workspace.start(tester, android: true);
    final reload = workspace.holdSync();
    await tester.tap(_reloadAll);
    await tester.pump();
    await tester.tap(find.byTooltip('App menu'));
    await _finishNavigation(tester);
    await tester.tap(find.text('Mailboxes'));
    await _finishNavigation(tester);

    await tester.tap(_action(_primary, 'Reload mailbox'));
    await tester.pump();
    expect(_reloadProgress, findsOneWidget);
    expect(workspace.requestedMailboxes, [null, null]);

    reload.complete({'failures': <String>[]});
    await tester.pumpAndSettle();
    expect(workspace.requestedMailboxes, [null, null, _primary.id]);
    expect(_reloadProgress, findsNothing);
  });

  for (final android in [false, true]) {
    testWidgets('Reloading reports a mailbox to reconnect '
        '${android ? 'on Android' : 'in the app'}', (tester) async {
      final workspace = _TestWorkspace(const [_primary, _outlook]);
      final server = OutlookServer();
      const store = CointrailStore();
      await store.saveCursor(_outlook.id, server.checkpoint);
      await store.setReconnectRequired(_primary.id);
      await workspace.start(
        tester,
        android: android,
        outlookTransport: server.request,
      );
      await tester.tap(_reloadAll);
      await tester.pumpAndSettle();
      final notice = find.widgetWithText(
        SnackBar,
        'Sync incomplete. Reconnect the mailbox and try again.',
      );
      expect(notice, findsOneWidget);
      await _dismissNotice(tester);
      expect(find.byType(SnackBar), findsNothing);
    });
  }

  testWidgets('Reloading IMAP in the app asks for an email rule', (
    tester,
  ) async {
    final workspace = _TestWorkspace(const [_primary]);
    await workspace.start(tester);
    const notice = 'Add an email rule to sync IMAP mailboxes.';
    await tester.tap(_reloadAll);
    await tester.pumpAndSettle();
    expect(find.text(notice), findsOneWidget);
    expect(workspace.commands, isEmpty);
    await _dismissNotice(tester);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets(
    'Reloading in the app reports skipped IMAP and failed mailboxes',
    (tester) async {
      final workspace = _TestWorkspace(const [_primary, _outlook]);
      final server = OutlookServer();
      await const CointrailStore().saveCursor(_outlook.id, server.checkpoint);
      await workspace.start(tester, outlookTransport: server.request);
      server.requests.clear();
      await tester.tap(_reloadAll);
      await tester.pumpAndSettle();
      expect(server.requests, ['delta 0']);
      expect(workspace.commands, isEmpty);
      expect(
        find.text('Add an email rule to sync IMAP mailboxes.'),
        findsOneWidget,
      );
      await _dismissNotice(tester);

      server.statuses['delta 0'] = 400;
      await tester.tap(_reloadAll);
      await tester.pumpAndSettle();
      expect(find.textContaining('Import delayed for'), findsOneWidget);
      await _dismissNotice(tester);
      expect(find.byType(SnackBar), findsNothing);
    },
  );
}

Finder _cardFor(MailboxAccount account) =>
    find.widgetWithText(Card, account.username);

final _addMailbox = find.byTooltip('Add mailbox');

final _addMailboxFab = find.byWidgetPredicate(
  (widget) => widget is FloatingActionButton && widget.tooltip == 'Add mailbox',
);

final _inboxScroll = find
    .byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.down,
    )
    .last;

final _reloadProgress = find.byWidgetPredicate(
  (widget) =>
      widget is CircularProgressIndicator &&
      widget.semanticsLabel == 'Reloading mailbox',
);

final _reloadAll = find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == 'Reload all mailboxes',
);

final _reloadAllProgress = find.byWidgetPredicate(
  (widget) =>
      widget is CircularProgressIndicator &&
      widget.semanticsLabel == 'Reloading all mailboxes',
);

Finder _action(MailboxAccount account, String tooltip) => find.descendant(
  of: _cardFor(account),
  matching: find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == tooltip,
  ),
);

Future<void> _openMenuItem(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('App menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<void> _chooseOutlook(WidgetTester tester) async {
  await tester.tap(_addMailbox);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Outlook'));
  await tester.pumpAndSettle();
}

Future<void> _resume(WidgetTester tester) async {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await tester.pumpAndSettle();
}

Future<void> _finishNavigation(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _dismissNotice(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

Future<void> _reloadWithMessageParsing(
  WidgetTester tester,
  MailboxAccount account,
) async {
  await tester.tap(_action(account, 'Reload mailbox'));
  await tester.pump();
  await _pumpUntil(tester, () => _reloadProgress.evaluate().isEmpty);
  await tester.pumpAndSettle();
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  await tester.runAsync(() async {
    // The IMAP parser runs in an isolate outside the widget test clock.
    final timeout = Stopwatch()..start();
    while (!done() && timeout.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  expect(done(), isTrue);
}

final _receipt =
    'From: bank@example.test\r\nSubject: Card purchase\r\n'
    'Date: ${sentDate(DateTime.now(), 0)}\r\n\r\n'
    'Amount: 12.00\r\nMerchant: Corner Bakery\r\n';

Future<void> _saveReceiptRule() {
  final sample = MailMessage.parse('2', Uint8List.fromList(_receipt.codeUnits));
  TextMark mark(String value, RuleField field) {
    final start = sample.body.indexOf(value);
    return TextMark(start, start + value.length, field);
  }

  return const CointrailStore().saveRule(
    MailRule.fromSample(
      name: 'Card purchase',
      sample: sample,
      marks: [
        mark('12.00', RuleField.amount),
        mark('Corner Bakery', RuleField.merchant),
      ],
    ),
  );
}

Future<void> _startScan(WidgetTester tester) async {
  await _openMenuItem(tester, 'Email rules');
  await tester.tap(find.text('Scan mailbox'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Scan'));
  await _finishNavigation(tester);
}

Future<void> _finishScan(WidgetTester tester) async {
  await _pumpUntil(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
  await tester.pumpAndSettle();
}

Future<void> _disconnect(WidgetTester tester, MailboxAccount account) async {
  await tester.tap(_action(account, 'Disconnect mailbox'));
  await tester.pumpAndSettle();
  expect(find.textContaining(account.username), findsWidgets);
  await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
  await tester.pumpAndSettle();
}

class _TestWorkspace {
  _TestWorkspace(List<MailboxAccount> accounts) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in [CointrailStore.channel, AndroidMailSync.channel]) {
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    final rows = {
      for (final account in accounts)
        'account/${account.id}': jsonEncode(account.toJson()),
      for (final account in accounts)
        'cursor/${account.id}': jsonEncode(
          const InboxCursor(token: '1', generation: '1').toJson(),
        ),
    };
    final transactions = <String, Map<String, Object?>>{};
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      final args = (call.arguments as Map?) ?? const {};
      switch (call.method) {
        case 'listValues':
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(args['prefix'] as String)) row.value,
          ];
        case 'writeValue':
          rows[args['key'] as String] = args['value'] as String;
          return null;
        case 'deleteValue':
          rows.remove(args['key']);
          return null;
        case 'listTransactions':
          return transactions.values.toList();
        case 'updateTransactionCategories':
          await holdUpdate?.future;
          for (final hash in args['hashes'] as List) {
            transactions[hash]!['category'] = args['category'];
          }
          return null;
        case 'insertTransaction':
          insertAttempts++;
          await holdInsert?.future;
          final hash = args['hash'] as String;
          if (transactions.containsKey(hash)) return false;
          transactions[hash] = Map<String, Object?>.from(args);
          return true;
        case 'readSecret':
          return 'test-password';
        case 'deleteSecret':
          removedPasswords.add(args['id'] as String);
          return null;
        case 'inboxCacheDirectory' || 'writeSecret':
          return null;
        default:
          fail('Unexpected storage operation: ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(AndroidMailSync.channel, (call) async {
      switch (call.method) {
        case 'request':
          final mailboxId = call.arguments['mailboxId'] as String?;
          requestedMailboxes.add(mailboxId);
          if (mailboxId != null) {
            expect(call.arguments['force'], isTrue);
            if (_pendingReload case final pending?) {
              _pendingReload = null;
              return pending.future;
            }
          } else {
            if (call.arguments['force'] == true) forcedSyncs++;
            if (_pendingSync case final pending?) {
              _pendingSync = null;
              return pending.future;
            }
          }
          return {'failures': <String>[]};
        case 'schedule' ||
            'acquireMailbox' ||
            'releaseMailbox' ||
            'cancelReconnectNotification':
          return null;
        default:
          fail('Unexpected sync operation: ${call.method}');
      }
    });
  }

  final commands = <String, List<String>>{};
  final messages = <String, Map<int, String>>{};
  final removedPasswords = <String>[];
  final requestedMailboxes = <String?>[];
  var forcedSyncs = 0;
  var insertAttempts = 0;
  final _cache = InboxCache(const CointrailStore(), shared: true);
  Completer<void>? holdSearch;
  Completer<void>? holdInsert;
  Completer<void>? holdUpdate;
  Completer<Map<String, Object>>? _pendingReload;
  Completer<Map<String, Object>>? _pendingSync;

  Future<void> start(
    WidgetTester tester, {
    bool android = false,
    OutlookHttpTransport? outlookTransport,
  }) async {
    await tester.pumpWidget(
      MyApp(
        androidSync: android,
        openImapSession: _openSession,
        outlookTransport: outlookTransport,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> cacheInbox(
    MailboxAccount account,
    String subject, {
    DateTime? date,
    DateTime? receivedAt,
  }) async {
    await _cache.saveHeaders(account.id, '1', [
      MailHeader(
        id: '1',
        sender: 'bank@example.test',
        subject: subject,
        date: date,
        receivedAt: receivedAt,
      ),
    ]);
    await _cache.saveIndex(account.id, '1', ['1']);
  }

  Completer<Map<String, Object>> holdReload() =>
      _pendingReload = Completer<Map<String, Object>>();

  /// Delays the next request that covers every mailbox.
  Completer<Map<String, Object>> holdSync() =>
      _pendingSync = Completer<Map<String, Object>>();

  Future<ImapSession> _openSession(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  }) {
    final mailboxCommands = commands.putIfAbsent(account.id, () => []);
    final mailboxMessages = messages[account.id] ?? const {};
    final server = StreamController<Uint8List>();
    void reply(String line) =>
        server.add(Uint8List.fromList(utf8.encode(line)));

    reply('* OK Test mailbox\r\n');
    return ImapSession.openTransport(
      server.stream,
      username: account.username,
      password: password,
      onProgress: onProgress,
      disconnect: () => unawaited(server.close()),
      write: (bytes) async {
        final wire = utf8.decode(bytes).trimRight();
        final split = wire.indexOf(' ');
        final tag = wire.substring(0, split);
        final command = wire.substring(split + 1);
        if (!command.startsWith('LOGIN ')) mailboxCommands.add(command);
        if (command == 'EXAMINE INBOX') {
          reply('* OK [UIDVALIDITY 1] Inbox generation\r\n');
          reply('* OK [UIDNEXT 2] Next UID\r\n');
        } else if (command.startsWith('UID SEARCH')) {
          await holdSearch?.future;
          reply('* SEARCH ${mailboxMessages.keys.join(' ')}\r\n');
        } else if (command.startsWith('UID FETCH')) {
          final uids = command.split(' ')[2].split(',').map(int.parse);
          for (final uid in uids) {
            final raw = mailboxMessages[uid];
            if (raw == null) continue;
            if (command.contains('HEADER.FIELDS')) {
              final header = raw.substring(0, raw.indexOf('\r\n\r\n') + 4);
              reply(
                '* $uid FETCH (UID $uid BODY[HEADER.FIELDS (FROM SUBJECT DATE)] '
                '{${utf8.encode(header).length}}\r\n$header)\r\n',
              );
            } else if (command.contains('RFC822.SIZE')) {
              reply(
                '* $uid FETCH (UID $uid RFC822.SIZE ${utf8.encode(raw).length})\r\n',
              );
            } else if (command.endsWith('(UID BODY.PEEK[])')) {
              reply(
                '* $uid FETCH (UID $uid BODY[] {${utf8.encode(raw).length}}\r\n$raw)\r\n',
              );
            }
          }
        }
        reply('$tag OK done\r\n');
      },
    );
  }
}
