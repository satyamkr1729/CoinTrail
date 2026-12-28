import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'category_rule_pages.dart';
import 'imap.dart';
import 'inbox.dart';
import 'inbox_cache.dart';
import 'inbox_search.dart';
import 'mail_content.dart';
import 'mail_sync.dart';
import 'rule_editor.dart';
import 'rules.dart';
import 'transaction_details_page.dart';
import 'transactions_view.dart';
import 'workspace.dart';

void main() => runApp(MyApp(androidSync: Platform.isAndroid));

@pragma('vm:entry-point')
Future<void> cointrailBackgroundSync() async {
  WidgetsFlutterBinding.ensureInitialized();
  await const AndroidMailSync().runWorker();
}

class MyApp extends StatefulWidget {
  const MyApp({
    super.key,
    this.store = const CointrailStore(),
    this.openImapSession,
    this.androidSync = false,
  });

  final CointrailStore store;
  final ImapConnector? openImapSession;
  final bool androidSync;

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  static final _lightTheme = _theme(Brightness.light);
  static final _darkTheme = _theme(Brightness.dark);

  ThemeMode _themeMode = ThemeMode.system;
  bool _loadingTheme = true;
  bool _savingTheme = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadTheme());
  }

  Future<void> _loadTheme() async {
    var mode = ThemeMode.system;
    try {
      mode = await widget.store.themeMode();
    } catch (error, stack) {
      // Follow the device appearance when the preference cannot be read.
      AppLog.error('appearance.load_failed', error, stack);
    }
    if (!mounted) return;
    setState(() {
      _themeMode = mode;
      _loadingTheme = false;
    });
  }

  Future<void> _setThemeMode(ThemeMode mode) async {
    if (_savingTheme || mode == _themeMode) return;
    setState(() => _savingTheme = true);
    try {
      await widget.store.setThemeMode(mode);
      if (mounted) setState(() => _themeMode = mode);
    } finally {
      if (mounted) setState(() => _savingTheme = false);
    }
  }

  static ThemeData _theme(Brightness brightness) {
    const seed = Color(0xff12655c);
    final isLight = brightness == Brightness.light;
    final colors = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      primary: isLight ? seed : null,
      surface: isLight ? const Color(0xfff7f8f5) : null,
      surfaceContainerLow: isLight ? Colors.white : null,
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      useMaterial3: true,
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surfaceContainerLow,
        elevation: 0,
        height: 68,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Cointrail',
    debugShowCheckedModeBanner: false,
    theme: _lightTheme,
    darkTheme: _darkTheme,
    themeMode: _themeMode,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: [
      const Locale('en'),
      for (final language in kMaterialSupportedLanguages)
        if (language != 'en') Locale(language),
    ],
    home: _Home(
      store: widget.store,
      openImapSession: widget.openImapSession,
      androidSync: widget.androidSync,
      themeMode: _themeMode,
      onThemeModeChanged: _loadingTheme || _savingTheme ? null : _setThemeMode,
    ),
  );
}

class _Home extends StatefulWidget {
  const _Home({
    required this.store,
    this.openImapSession,
    required this.androidSync,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final CointrailStore store;
  final ImapConnector? openImapSession;
  final bool androidSync;
  final ThemeMode themeMode;
  final Future<void> Function(ThemeMode mode)? onThemeModeChanged;

  @override
  State<_Home> createState() => _HomeState();
}

enum _HomeTab { inbox, transactions }

enum _RuleMenu {
  emailRules('Email rules', Icons.rule_outlined),
  categoryRules('Category rules', Icons.category_outlined);

  const _RuleMenu(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _HomeState extends State<_Home> with WidgetsBindingObserver {
  final _contentScaffoldKey = GlobalKey<ScaffoldState>();
  late final MailWorkspace _workspace = MailWorkspace(
    widget.store,
    openSession: widget.openImapSession,
  );
  late final InboxCache _inboxCache = InboxCache(
    widget.store,
    shared: widget.androidSync,
  );
  late final InboxLoader _inbox = InboxLoader(_workspace, _inboxCache);
  static const _androidSync = AndroidMailSync();
  List<MailboxAccount> _accounts = [];
  final _emailRules = ValueNotifier<List<MailRule>>(const []);
  CategoryRuleSettings? _categorySettings;
  MailRule? _ruleAwaitingSample;
  List<SavedTransaction> _transactions = [];
  DateTime? _selectedTransactionMonth;
  List<MailHeader> _headers = [];
  List<int> _uids = [];
  MailboxAccount? _account;
  InboxSearch _search = const InboxSearch();
  int? _uidValidity;
  _HomeTab _tab = _HomeTab.inbox;
  int _page = 0;
  int _request = 0;
  bool _loading = true;
  bool _opening = false;
  bool _writingTransactions = false;
  bool _active = true;
  bool _inboxLoadFailed = false;
  String? _storageError;
  CaptureProgress? _captureProgress;
  bool _syncPending = false;
  bool _rulesSyncPending = false;
  bool _inboxUpdatePending = false;
  bool _transactionUpdatePending = false;
  Future<void>? _sync;
  Timer? _timer;

  static const _pageSize = InboxLoader.pageSize;
  List<MailRule> get _rules => _emailRules.value;
  int get _total => _uids.length;
  int get _pages => _total == 0 ? 1 : (_total + _pageSize - 1) ~/ _pageSize;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.androidSync) {
      _androidSync.listen(_onWorkerCompleted);
    } else {
      _timer = Timer.periodic(const Duration(minutes: 5), (_) {
        if (_active) unawaited(_syncAccounts());
      });
    }
    unawaited(_start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (_active) {
      _scheduleCacheCleanup();
      unawaited(_syncAccounts());
      if (widget.androidSync) {
        _inboxUpdatePending = true;
        unawaited(_updateInboxFromCache(cacheOnly: true));
      } else if (_tab == _HomeTab.inbox &&
          _page == 0 &&
          !_loading &&
          !_opening &&
          _captureProgress == null &&
          _account != null) {
        unawaited(_loadPage(0, reload: true));
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (widget.androidSync) _androidSync.listen(null);
    WidgetsBinding.instance.removeObserver(this);
    _emailRules.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      final (accounts, rules, transactions, categorySettings) = await (
        widget.store.accounts(),
        widget.store.rules(),
        widget.store.transactions(),
        widget.store.categoryRuleSettings(),
      ).wait;
      AppLog.info('workspace.loaded', {
        'mailboxes': accounts.length,
        'rules': rules.length,
        'transactions': transactions.length,
        'categoryRules': categorySettings.rules.length,
      });
      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        _emailRules.value = rules;
        _categorySettings = categorySettings;
        _transactions = transactions;
        _account = accounts.firstOrNull;
        _search = const InboxSearch();
        _headers = [];
        _uids = [];
        _uidValidity = null;
        _page = 0;
        _storageError = null;
      });
      _scheduleCacheCleanup();
    } catch (error, stack) {
      AppLog.error('workspace.load_failed', error, stack);
      if (!mounted) return;
      const message = 'Local storage could not be opened.';
      setState(() => _storageError = message);
      _notice(message, error: true);
    }
    if (widget.androidSync && _storageError == null) {
      unawaited(_scheduleAndroidSync());
    }
    await _loadPage(0, reload: true, cacheOnly: widget.androidSync);
    if (!mounted) return;
    final sync = _syncAccounts();
    if (widget.androidSync && _account != null && _uidValidity == null) {
      await _loadPage(0, reload: true, cacheFirst: true, after: sync);
    } else {
      unawaited(sync);
    }
  }

  Future<void> _scheduleAndroidSync() async {
    try {
      await _androidSync.schedule(enabled: _accounts.isNotEmpty);
    } catch (error, stack) {
      AppLog.error('sync.schedule_failed', error, stack);
    }
  }

  void _scheduleCacheCleanup() {
    if (_accounts.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_inboxCache.maintain(_accounts.map((account) => account.id)));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<T> _withMailbox<T>(String id, Future<T> Function() action) =>
      widget.androidSync ? _androidSync.withMailbox(id, action) : action();

  Future<void> _loadPage(
    int page, {
    bool reload = false,
    bool cacheFirst = false,
    bool cacheOnly = false,
    bool quiet = false,
    Future<void>? after,
  }) async {
    final request = ++_request;
    final account = _account;
    final search = _search;
    bool isCurrent() => mounted && request == _request;
    if (!quiet) {
      setState(() {
        _loading = account != null;
        _inboxLoadFailed = false;
      });
    }
    if (account == null) return;
    try {
      if (after != null) {
        await after;
        if (!isCurrent()) return;
        _inboxUpdatePending = false;
      }
      final useCache = search.isEmpty && (cacheFirst || cacheOnly);
      InboxPage? result;
      if (useCache) result = await _inbox.loadCached(account, page: page);
      if (result == null && !cacheOnly && isCurrent()) {
        result = await _withMailbox(account.id, () async {
          if (!isCurrent()) return null;
          if (useCache) {
            final cached = await _inbox.loadCached(account, page: page);
            if (cached != null || !isCurrent()) return cached;
          }
          return _inbox.load(
            account,
            search,
            page: page,
            uids: _uids,
            validity: _uidValidity,
            refresh: reload,
            isCurrent: isCurrent,
          );
        });
      }
      if (result == null || !isCurrent()) return;
      AppLog.debug('inbox.page_loaded', {
        'page': result.number + 1,
        'headers': result.headers.length,
        'matches': result.uids.length,
      });
      final loaded = result;
      setState(() {
        _headers = loaded.headers;
        _uids = loaded.uids;
        _uidValidity = loaded.validity;
        _page = loaded.number;
        _inboxLoadFailed = false;
      });
    } catch (error, stack) {
      AppLog.error('inbox.load_failed', error, stack, {'page': page + 1});
      if (!isCurrent() || quiet) return;
      setState(() => _inboxLoadFailed = true);
      _notice(_errorMessage(error), error: true);
    } finally {
      if (isCurrent()) {
        if (!quiet) setState(() => _loading = false);
        if (widget.androidSync && !cacheOnly) {
          unawaited(_updateInboxFromCache());
        }
      }
    }
  }

  Future<void> _switchMailbox(MailboxAccount? account) async {
    setState(() {
      _account = account;
      _search = const InboxSearch();
      _headers = [];
      _uids = [];
      _uidValidity = null;
      _page = 0;
    });
    await _loadPage(0, reload: true, cacheFirst: widget.androidSync);
  }

  Future<void> _editInboxSearch() async {
    final account = _account;
    final search = await showInboxSearch(context, _search);
    if (!mounted || search == null || _account != account) return;
    await _applyInboxSearch(search);
  }

  Future<void> _applyInboxSearch(InboxSearch search) async {
    setState(() {
      _search = search;
      _page = 0;
      _headers = [];
      _uids = [];
    });
    await _loadPage(0, reload: true);
  }

  Future<void> _refresh() async {
    if (widget.androidSync) {
      await _loadPage(
        0,
        reload: true,
        cacheFirst: true,
        after: _syncAccounts(force: true),
      );
      return;
    }
    await Future.wait([_loadPage(0, reload: true), _syncAccounts()]);
  }

  Future<void> _syncAccounts({bool force = false, bool rulesChanged = false}) {
    if (_captureProgress != null || _writingTransactions) {
      _syncPending = true;
      _rulesSyncPending |= rulesChanged;
      return Future.value();
    }
    _syncPending = false;
    rulesChanged |= _rulesSyncPending;
    _rulesSyncPending = false;
    final running = _sync;
    if (running != null) {
      if (!rulesChanged) return running;
      return running.then((_) {
        if (mounted) return _syncAccounts(rulesChanged: true);
      });
    }
    final categorySettings = _categorySettings;
    if (_accounts.isEmpty || categorySettings == null) return Future.value();
    if (widget.androidSync) {
      return _sync = _runAndroidSync(
        force: force || rulesChanged,
        rulesChanged: rulesChanged,
      );
    }
    if (_rules.isEmpty) return Future.value();
    final accounts = List.of(_accounts);
    final rules = List.of(_rules);
    final future = _runSync(accounts, rules, categorySettings);
    _sync = future;
    return future;
  }

  Future<void> _runAndroidSync({
    required bool force,
    required bool rulesChanged,
  }) async {
    try {
      final failures = await _androidSync.request(
        force: force,
        rulesChanged: rulesChanged,
      );
      if (mounted && failures.isNotEmpty) {
        _notice(failures.first, error: true);
      }
    } catch (error, stack) {
      AppLog.error('sync.request_failed', error, stack);
      if (mounted) _notice('Mail sync could not start.', error: true);
    } finally {
      _sync = null;
      await _onWorkerCompleted();
    }
  }

  Future<void> _onWorkerCompleted() async {
    if (!mounted || _sync != null) return;
    _transactionUpdatePending = true;
    _inboxUpdatePending = true;
    await (_updateTransactionsFromStorage(), _updateInboxFromCache()).wait;
  }

  Future<void> _updateTransactionsFromStorage() async {
    if (!mounted ||
        !_active ||
        !_transactionUpdatePending ||
        _writingTransactions ||
        _captureProgress != null) {
      return;
    }
    _transactionUpdatePending = false;
    try {
      final transactions = await widget.store.transactions();
      if (!mounted) return;
      if (_writingTransactions || _captureProgress != null) {
        _transactionUpdatePending = true;
      } else {
        setState(() => _transactions = transactions);
      }
    } catch (error, stack) {
      AppLog.error('sync.transactions_reload_failed', error, stack);
    }
  }

  Future<void> _updateInboxFromCache({bool cacheOnly = false}) async {
    if (!mounted ||
        !_active ||
        !_inboxUpdatePending ||
        _tab != _HomeTab.inbox ||
        _page != 0 ||
        _account == null ||
        _loading ||
        _opening ||
        _captureProgress != null) {
      return;
    }
    if (cacheOnly && !_search.isEmpty) return;
    _inboxUpdatePending = false;
    await _loadPage(
      0,
      reload: true,
      cacheFirst: true,
      cacheOnly: cacheOnly,
      quiet: _uidValidity != null,
    );
  }

  Future<void> _runSync(
    List<MailboxAccount> accounts,
    List<MailRule> rules,
    CategoryRuleSettings categorySettings,
  ) async {
    String? failure;
    try {
      for (final account in accounts) {
        if (!mounted) return;
        try {
          await _workspace.syncAccount(
            account,
            rules,
            categorySettings: categorySettings,
          );
        } catch (error, stack) {
          AppLog.error('sync.mailbox_failed', error, stack);
          failure ??= '${account.username}: ${_errorMessage(error)}';
        }
      }
      if (mounted) await _reloadTransactions();
    } catch (error, stack) {
      AppLog.error('sync.transactions_reload_failed', error, stack);
      failure ??= 'Saved transactions could not be loaded.';
    } finally {
      _sync = null;
      if (mounted && failure != null) {
        _notice('Import delayed for $failure', error: true);
      }
    }
  }

  Future<void> _openMessage(MailHeader header) async {
    final account = _account;
    final expectedValidity = _uidValidity;
    final categorySettings = _categorySettings;
    if (_opening ||
        _loading ||
        account == null ||
        expectedValidity == null ||
        categorySettings == null) {
      return;
    }
    final rule = _ruleAwaitingSample;
    setState(() => _opening = true);
    try {
      final (message: opened, :mailboxChanged) = await _withMailbox(
        account.id,
        () => _inbox.openMessage(account, expectedValidity, header.uid),
      );
      if (!mounted) return;
      if (opened == null) {
        _notice(
          mailboxChanged
              ? 'The inbox changed. Open the email again after it refreshes.'
              : 'This email is no longer in the inbox.',
        );
        await _loadPage(0, reload: true);
        return;
      }
      if (rule != null) {
        final marks = rule.recoverMarks(opened);
        if (marks == null) {
          _notice(
            'This email does not match the rule. Select its original email.',
          );
          return;
        }
        if (await _openRuleEditor(rule, RuleSample(opened, marks)) && mounted) {
          _returnToEmailRules();
        }
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => MessagePage(
            message: opened,
            rules: List.of(_rules),
            categorySettings: categorySettings,
            onSaveRule: _saveRule,
            onSaveTransaction: (rule, values, categoryMatch) async {
              final inserted = await _workspace.saveMatch(
                opened,
                rule,
                values,
                categoryMatch: categoryMatch,
              );
              AppLog.info('transaction.manual_save_completed', {
                'ruleId': rule.id,
                'ruleName': rule.name,
                'inserted': inserted,
                'dateCaptured': values.transactionDate != null,
                'timeCaptured': values.transactionTime != null,
                ...categoryMatch.logFields,
              });
              await _reloadTransactions();
              return inserted;
            },
          ),
        ),
      );
    } catch (error, stack) {
      AppLog.error('inbox.message_open_failed', error, stack);
      if (mounted) _notice(_errorMessage(error), error: true);
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        if (widget.androidSync) unawaited(_updateInboxFromCache());
      }
    }
  }

  Future<void> _saveRule(MailRule rule) async {
    await widget.store.saveRule(rule);
    final rules = await widget.store.rules();
    AppLog.info('rule.saved', {
      'ruleId': rule.id,
      'ruleName': rule.name,
      'rules': rules.length,
    });
    if (mounted) {
      setState(() => _emailRules.value = rules);
      if (widget.androidSync) {
        unawaited(_syncAccounts(rulesChanged: true));
        return;
      }
      final running = _sync;
      if (running == null) {
        unawaited(_syncAccounts());
      } else {
        unawaited(running.then((_) => mounted ? _syncAccounts() : null));
      }
    }
  }

  void _selectTab(_HomeTab tab, {MailRule? awaitingSample}) {
    final returningToInbox = _tab != _HomeTab.inbox && tab == _HomeTab.inbox;
    setState(() {
      _tab = tab;
      if (tab != _HomeTab.inbox || awaitingSample != null) {
        _ruleAwaitingSample = awaitingSample;
      }
    });
    if (widget.androidSync && returningToInbox) {
      _inboxUpdatePending = true;
      unawaited(_updateInboxFromCache());
    }
  }

  Future<void> _showEmailRules() async {
    final awaitingSample = await Navigator.of(context).push<MailRule>(
      MaterialPageRoute(
        builder: (pageContext) => Scaffold(
          appBar: AppBar(title: const Text('Email rules')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ValueListenableBuilder(
                valueListenable: _emailRules,
                builder: (_, rules, _) => _emailRulesList(
                  rules,
                  onEdit: (rule) {
                    if (rule.sample case final sample?) {
                      unawaited(_openRuleEditor(rule, sample));
                    } else {
                      Navigator.of(pageContext).pop(rule);
                    }
                  },
                  onDelete: _removeRule,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (mounted && awaitingSample != null) {
      _selectTab(_HomeTab.inbox, awaitingSample: awaitingSample);
    }
  }

  void _returnToEmailRules() {
    setState(() => _ruleAwaitingSample = null);
    unawaited(_showEmailRules());
  }

  Future<void> _showCategoryRules() async {
    final settings = _categorySettings;
    if (settings == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CategoryRulesPage(
          settings: settings,
          onSave: (updated) async {
            await widget.store.saveCategoryRuleSettings(updated);
            if (mounted) setState(() => _categorySettings = updated);
          },
        ),
      ),
    );
  }

  Future<void> _openRulesFromMenu(_RuleMenu item) async {
    final fields = {'page': item.name};
    try {
      Navigator.of(context).pop();
      final route = switch (item) {
        _RuleMenu.emailRules => _showEmailRules(),
        _RuleMenu.categoryRules => _showCategoryRules(),
      };
      AppLog.info('navigation.rules_opened', fields);
      await route;
    } catch (error, stack) {
      AppLog.error('navigation.rules_open_failed', error, stack, fields);
      if (mounted) {
        _notice('Could not open ${item.label.toLowerCase()}.', error: true);
      }
    }
  }

  Future<bool> _openRuleEditor(MailRule rule, RuleSample sample) async {
    final updated = await Navigator.of(context).push<MailRule>(
      MaterialPageRoute(
        builder: (_) => RuleEditorPage(
          message: sample.message,
          initialMarks: sample.marks,
          previous: rule,
          onSave: _saveRule,
        ),
      ),
    );
    if (updated == null || !mounted) return false;
    _notice('Rule updated.');
    return true;
  }

  Future<void> _removeRule(MailRule rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete rule?'),
        content: Text('“${rule.name}” will stop matching new mail.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.store.deleteRule(rule);
      final rules = await widget.store.rules();
      AppLog.info('rule.deleted', {
        'ruleId': rule.id,
        'ruleName': rule.name,
        'rules': rules.length,
      });
      if (mounted) setState(() => _emailRules.value = rules);
    } catch (error, stack) {
      AppLog.error('rule.delete_failed', error, stack, {
        'ruleId': rule.id,
        'ruleName': rule.name,
      });
      if (mounted) _notice(_errorMessage(error));
    }
  }

  Future<void> _reloadTransactions() async {
    final transactions = await widget.store.transactions();
    if (mounted) setState(() => _transactions = transactions);
  }

  void _openTransaction(SavedTransaction transaction) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => TransactionDetailsPage(
          transaction: transaction,
          readEmailBody: () =>
              widget.store.readTransactionEmailBody(transaction.hash),
          onSave: (updated) => _saveTransactionEdits(transaction, updated),
          onDelete: () => _deleteTransactions([transaction]),
        ),
      ),
    );
  }

  Future<bool> _saveTransactionEdits(
    SavedTransaction original,
    SavedTransaction transaction,
  ) => _writeTransactions(
    operation: 'update',
    successEvent: 'transaction.updated',
    write: () {
      AppLog.debug('transaction.update_started', {
        'categoryChanged': transaction.category != original.category,
        'directionChanged': transaction.direction != original.direction,
      });
      return widget.store.updateTransaction(transaction);
    },
    apply: () => _transactions = [
      for (final item in _transactions)
        item.hash == transaction.hash ? transaction : item,
    ],
  );

  Future<bool> _deleteTransactions(List<SavedTransaction> transactions) async {
    final count = transactions.length;
    if (count == 0 || _writingTransactions) return false;
    final transaction = transactions.first;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          count == 1 ? 'Delete transaction?' : 'Delete $count transactions?',
        ),
        content: Text(
          count == 1
              ? 'Remove the ${transaction.values.amount} transaction for '
                    '${transaction.values.merchant}? You can capture it again from the email.'
              : 'Remove the selected transactions? You can capture them again from their emails.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    final hashes = transactions.map((item) => item.hash).toSet();
    return _writeTransactions(
      operation: 'delete',
      successEvent: 'transaction.deleted',
      write: () => widget.store.deleteTransactions(hashes),
      apply: () => _transactions = _transactions
          .where((item) => !hashes.contains(item.hash))
          .toList(),
      errorMessage: count == 1
          ? 'The transaction could not be deleted. Try again.'
          : 'The selected transactions could not be deleted. Try again.',
    );
  }

  Future<bool> _writeTransactions({
    required String operation,
    required String successEvent,
    required Future<void> Function() write,
    required VoidCallback apply,
    String? errorMessage,
  }) async {
    if (_writingTransactions || _captureProgress != null) return false;
    setState(() => _writingTransactions = true);
    try {
      await _sync;
      await write();
      AppLog.info(successEvent);
      if (mounted) setState(apply);
      return true;
    } catch (error, stack) {
      AppLog.error('transaction.${operation}_failed', error, stack);
      if (mounted && errorMessage != null) _notice(errorMessage, error: true);
      return false;
    } finally {
      if (mounted) {
        setState(() => _writingTransactions = false);
        if (_active && _syncPending) unawaited(_syncAccounts());
        if (widget.androidSync) {
          unawaited(_updateTransactionsFromStorage());
          unawaited(_updateInboxFromCache());
        }
      }
    }
  }

  Future<void> _captureTransactions() async {
    final account = _account;
    if (account == null || _rules.isEmpty || _captureProgress != null) return;
    final today = DateUtils.dateOnly(DateTime.now());
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1),
      lastDate: today,
      initialDateRange: DateTimeRange(
        start: DateTime(today.year, today.month),
        end: today,
      ),
      helpText: 'Email sent date range',
      saveText: 'Capture',
    );
    final categorySettings = _categorySettings;
    if (range == null ||
        !mounted ||
        _account != account ||
        categorySettings == null) {
      return;
    }

    final rules = List.of(_rules);
    final elapsed = Stopwatch()..start();
    AppLog.info('capture.started', {'rules': rules.length});
    var progress = const CaptureProgress(stage: 'Waiting for mailbox sync…');
    setState(() => _captureProgress = progress);
    Map<String, Object> captureStats() => {
      'candidates': ?progress.total,
      'processed': progress.processed,
      'saved': progress.saved,
      'duplicates': progress.duplicates,
      'skipped': progress.skipped,
      'elapsedMs': elapsed.elapsedMilliseconds,
    };
    String? failure;
    try {
      await _sync;
      if (!mounted) return;
      await _withMailbox(
        account.id,
        () => _workspace.captureAccount(
          account,
          rules,
          categorySettings: categorySettings,
          start: range.start,
          end: range.end,
          onProgress: (update) {
            progress = update;
            if (mounted) setState(() => _captureProgress = update);
          },
        ),
      );
      AppLog.info('capture.completed', captureStats());
    } catch (error, stack) {
      AppLog.error('capture.failed', error, stack, captureStats());
      failure = _errorMessage(error);
    }
    if (!mounted) return;
    try {
      await _reloadTransactions();
    } catch (error, stack) {
      AppLog.error('capture.transactions_reload_failed', error, stack);
      failure ??= 'Saved transactions could not be loaded.';
    }
    if (!mounted) return;
    setState(() => _captureProgress = null);
    final summary = failure == null && progress.total == 0
        ? 'No emails were sent in this date range.'
        : 'Saved ${progress.saved} · Already saved ${progress.duplicates}'
              ' · Skipped ${progress.skipped}';
    _notice(
      failure == null ? summary : '$failure\n$summary',
      error: failure != null,
    );
    if (_active && _syncPending) unawaited(_syncAccounts());
    if (widget.androidSync) {
      unawaited(_updateTransactionsFromStorage());
      unawaited(_updateInboxFromCache());
    }
  }

  Future<void> _addMailbox() async {
    final account = await showDialog<MailboxAccount>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _AddMailboxDialog(
        existing: _accounts.map((account) => account.id).toSet(),
        onConnect: _workspace.addAccount,
      ),
    );
    if (account == null || !mounted) return;
    AppLog.info('mailbox.connected');
    setState(() => _accounts = [..._accounts, account]);
    _notice('Mailbox connected.');
    if (widget.androidSync) unawaited(_scheduleAndroidSync());
    await _switchMailbox(account);
  }

  Future<void> _disconnectMailbox() async {
    final account = _account;
    if (account == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disconnect mailbox?'),
        content: Text('Remove the saved sign-in for ${account.username}.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      // Remove it from future sync runs before waiting for the current run.
      setState(() {
        _opening = true;
        _request++;
        _accounts = _accounts.where((item) => item.id != account.id).toList();
      });
      if (!widget.androidSync) await _sync;
      await _withMailbox(account.id, () async {
        await widget.store.removeAccount(account);
        await _inboxCache.disconnect(account.id);
      });
      if (widget.androidSync) unawaited(_scheduleAndroidSync());
      AppLog.info('mailbox.disconnected');
      if (mounted) await _switchMailbox(_accounts.firstOrNull);
    } catch (error, stack) {
      AppLog.error('mailbox.disconnect_failed', error, stack);
      if (mounted) {
        _notice(_errorMessage(error), error: true);
        await _start();
      }
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        if (widget.androidSync) unawaited(_updateInboxFromCache());
      }
    }
  }

  void _notice(String text, {bool error = false}) {
    final colors = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        backgroundColor: error ? colors.errorContainer : null,
        content: Text(
          text,
          style: error ? TextStyle(color: colors.onErrorContainer) : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_captureProgress case final progress?) {
      return _captureScreen(progress);
    }
    final menuAvailable =
        _categorySettings != null && !_opening && !_writingTransactions;
    // The header stays outside the drawer and its scrim.
    return ScrollNotificationObserver(
      child: Column(
        children: [
          _homeHeader(menuAvailable),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: _homeContent(menuAvailable),
            ),
          ),
        ],
      ),
    );
  }

  void _toggleAppMenu() {
    final scaffold = _contentScaffoldKey.currentState;
    if (scaffold == null) return;
    if (scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
    } else {
      scaffold.openDrawer();
    }
  }

  Widget _homeContent(bool menuAvailable) => Scaffold(
    key: _contentScaffoldKey,
    drawer: menuAvailable
        ? Drawer(
            semanticLabel: 'App menu',
            child: SafeArea(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 12),
                children: [
                  for (final item in _RuleMenu.values)
                    ListTile(
                      leading: Icon(item.icon),
                      title: Text(item.label),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _openRulesFromMenu(item),
                    ),
                ],
              ),
            ),
          )
        : null,
    onDrawerChanged: (open) {
      AppLog.debug('navigation.app_menu_visibility', {'open': open});
    },
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: switch (_tab) {
          _HomeTab.inbox => _inboxView(),
          _HomeTab.transactions => TransactionsView(
            transactions: _transactions,
            selectedMonth: _selectedTransactionMonth,
            onMonthSelected: (month) =>
                setState(() => _selectedTransactionMonth = month),
            onOpenTransaction: _openTransaction,
            onDeleteTransactions: _deleteTransactions,
            busy: _writingTransactions,
            storageError: _storageError,
          ),
        },
      ),
    ),
    bottomNavigationBar: NavigationBar(
      selectedIndex: _tab.index,
      onDestinationSelected: _opening || _writingTransactions
          ? null
          : (index) => _selectTab(_HomeTab.values[index]),
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.inbox_outlined),
          selectedIcon: Icon(Icons.inbox),
          label: 'Inbox',
        ),
        NavigationDestination(
          icon: Icon(Icons.receipt_long_outlined),
          selectedIcon: Icon(Icons.receipt_long),
          label: 'Transactions',
        ),
      ],
    ),
  );

  AppBar _homeHeader(bool menuAvailable) {
    final scheme = Theme.of(context).colorScheme;
    return AppBar(
      automaticallyImplyLeading: false,
      toolbarHeight: 68,
      titleSpacing: 14,
      title: Row(
        children: [
          IconButton(
            tooltip: 'App menu',
            iconSize: 37,
            padding: const EdgeInsets.all(6),
            onPressed: menuAvailable ? _toggleAppMenu : null,
            icon: Container(
              width: 37,
              height: 37,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Center(
                child: Icon(Icons.route, size: 21, color: scheme.onPrimary),
              ),
            ),
          ),
          const SizedBox(width: 4),
          const Text(
            'Cointrail',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
        ],
      ),
      actions: [
        if (_tab == _HomeTab.inbox)
          IconButton(
            onPressed: _account == null || _loading || _opening
                ? null
                : _refresh,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh inbox',
          ),
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: PopupMenuButton<ThemeMode>(
            icon: const Icon(Icons.brightness_6_outlined),
            tooltip: 'Appearance',
            position: PopupMenuPosition.under,
            enabled: widget.onThemeModeChanged != null,
            onSelected: (mode) async {
              try {
                await widget.onThemeModeChanged?.call(mode);
              } catch (error, stack) {
                AppLog.error('appearance.save_failed', error, stack);
                if (mounted) {
                  _notice('Could not save the appearance setting.');
                }
              }
            },
            itemBuilder: (_) => [
              for (final mode in ThemeMode.values)
                CheckedPopupMenuItem(
                  value: mode,
                  checked: mode == widget.themeMode,
                  child: Text(switch (mode) {
                    ThemeMode.system => 'System default',
                    ThemeMode.light => 'Light',
                    ThemeMode.dark => 'Dark',
                  }),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _captureScreen(CaptureProgress progress) {
    final total = progress.total;
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppBar(title: const Text('Capture transactions')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LinearProgressIndicator(
                      value: total == null
                          ? null
                          : total == 0
                          ? 1
                          : progress.processed / total,
                    ),
                    const SizedBox(height: 16),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        total == null
                            ? progress.stage
                            : 'Processed ${progress.processed} of $total emails',
                        textAlign: TextAlign.center,
                      ),
                    ),
                    if (total != null)
                      Text(
                        'Saved ${progress.saved}',
                        textAlign: TextAlign.center,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _inboxView() {
    final textTheme = Theme.of(context).textTheme;
    final editing = _ruleAwaitingSample;
    final hasMailbox = _account != null;
    final searchDates = _search.dates;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Inbox',
                style: textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: _opening ? null : _addMailbox,
              icon: const Icon(Icons.add, size: 19),
              label: const Text('Add mailbox'),
            ),
          ],
        ),
        if (hasMailbox) ...[
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: DropdownMenu<String>(
                  key: ValueKey(_account?.id),
                  leadingIcon: const Icon(Icons.mail_outline),
                  initialSelection: _account?.id,
                  expandedInsets: EdgeInsets.zero,
                  label: const Text('Mailbox'),
                  enabled: !_opening,
                  onSelected: (id) {
                    final mailbox = _accounts
                        .where((item) => item.id == id)
                        .firstOrNull;
                    if (mailbox != null) unawaited(_switchMailbox(mailbox));
                  },
                  dropdownMenuEntries: [
                    for (final account in _accounts)
                      DropdownMenuEntry(
                        value: account.id,
                        label: '${account.username} · ${account.host}',
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Disconnect mailbox',
                onPressed: _opening ? null : _disconnectMailbox,
                icon: const Icon(Icons.link_off),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _loading || _opening ? null : _editInboxSearch,
                icon: const Icon(Icons.search),
                label: const Text('Search emails'),
              ),
              if (!_search.isEmpty)
                TextButton(
                  onPressed: _loading || _opening
                      ? null
                      : () => _applyInboxSearch(const InboxSearch()),
                  child: const Text('Clear search'),
                ),
            ],
          ),
          if (!_search.isEmpty)
            Text(
              [
                if (_search.sender.isNotEmpty) _search.sender,
                if (_search.subject.isNotEmpty) '“${_search.subject}”',
                if (searchDates != null)
                  formatInboxDateRange(context, searchDates),
              ].join(' · '),
              style: textTheme.bodySmall,
            ),
          if (editing == null) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: _loading || _opening || _rules.isEmpty
                    ? null
                    : _captureTransactions,
                icon: const Icon(Icons.receipt_long_outlined),
                label: const Text('Capture transactions'),
              ),
            ),
            if (_rules.isEmpty)
              const Text(
                'Open an email and select Create rule to start capturing transactions.',
              ),
          ],
        ],
        const SizedBox(height: 18),
        if (editing != null) ...[
          Text(
            'Select the original email from ${editing.sender} to edit this rule.',
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _opening ? null : _returnToEmailRules,
              child: const Text('Cancel email selection'),
            ),
          ),
        ],
        if (_loading && hasMailbox)
          Semantics(
            liveRegion: true,
            child: Text(
              _search.isEmpty ? 'Loading inbox…' : 'Searching emails…',
            ),
          ),
        if (_loading || _opening) const LinearProgressIndicator(),
        if (!_loading && !hasMailbox)
          const _Empty(
            icon: Icons.mail_outline,
            title: 'Connect a mailbox',
            description: 'Use Add mailbox to connect an IMAP inbox.',
          ),
        if (!_loading && hasMailbox && _headers.isEmpty && !_inboxLoadFailed)
          _Empty(
            icon: Icons.inbox_outlined,
            title: _search.isEmpty ? 'This inbox is empty' : 'No emails match',
          ),
        if (_headers.isNotEmpty) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  _search.isEmpty ? 'Messages' : 'Search results',
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '${_page * _pageSize + 1}–${(_page + 1) * _pageSize > _total ? _total : (_page + 1) * _pageSize} of $_total',
              ),
            ],
          ),
          const SizedBox(height: 10),
          _panel([
            for (final header in _headers)
              ListTile(
                leading: const Icon(Icons.mail_outline),
                title: Text(
                  header.subject,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      header.sender.isEmpty ? 'Unknown sender' : header.sender,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(formatInboxDate(context, header)),
                  ],
                ),
                trailing: Icon(
                  Icons.chevron_right,
                  color: Theme.of(context).colorScheme.primary,
                ),
                enabled:
                    !_opening &&
                    !_loading &&
                    (editing == null || editing.sender == header.sender),
                onTap: () => _openMessage(header),
              ),
          ]),
        ],
        if (_pages > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: 'Previous page',
                onPressed: _loading || _opening || _page == 0
                    ? null
                    : () => _loadPage(_page - 1),
                icon: const Icon(Icons.chevron_left),
              ),
              Text('Page ${_page + 1} of $_pages'),
              IconButton(
                tooltip: 'Next page',
                onPressed: _loading || _opening || _page + 1 >= _pages
                    ? null
                    : () => _loadPage(_page + 1),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
      ],
    );
  }

  Widget _emailRulesList(
    List<MailRule> rules, {
    required ValueChanged<MailRule> onEdit,
    required ValueChanged<MailRule> onDelete,
  }) => ListView(
    padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
    children: [
      if (rules.isEmpty)
        const _Empty(
          icon: Icons.rule_folder_outlined,
          title: 'No rules yet',
          description: 'Open an email from the inbox and select Create rule.',
        )
      else
        _panel([
          for (final rule in rules)
            ListTile(
              leading: const Icon(Icons.rule),
              title: Text(rule.name),
              subtitle: Text(rule.sender),
              onTap: () => onEdit(rule),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Edit ${rule.name}',
                    onPressed: () => onEdit(rule),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                  IconButton(
                    tooltip: 'Delete ${rule.name}',
                    onPressed: () => onDelete(rule),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
        ]),
    ],
  );

  Widget _panel(List<Widget> items) => Card(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    margin: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    elevation: 0,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    child: Column(
      children: [
        for (var index = 0; index < items.length; index++) ...[
          if (index > 0) const Divider(height: 1, indent: 52, endIndent: 12),
          items[index],
        ],
      ],
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.title, this.description});

  final IconData icon;
  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 12),
    child: Column(
      children: [
        Icon(icon, color: Theme.of(context).colorScheme.primary, size: 30),
        const SizedBox(height: 12),
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        if (description case final value?) ...[
          const SizedBox(height: 4),
          Text(value, textAlign: TextAlign.center),
        ],
      ],
    ),
  );
}

class _AddMailboxDialog extends StatefulWidget {
  const _AddMailboxDialog({required this.existing, required this.onConnect});

  final Set<String> existing;
  final Future<void> Function(
    MailboxAccount account,
    String password, {
    ImapProgress? onProgress,
  })
  onConnect;

  @override
  State<_AddMailboxDialog> createState() => _AddMailboxDialogState();
}

class _AddMailboxDialogState extends State<_AddMailboxDialog> {
  final _form = GlobalKey<FormState>();
  final _host = TextEditingController();
  final _port = TextEditingController(text: '993');
  final _username = TextEditingController();
  final _password = TextEditingController();
  String? _progress;
  String? _error;
  bool _showFieldErrors = false;

  bool get _connecting => _progress != null;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_connecting) return;
    FocusScope.of(context).unfocus();
    if (!_form.currentState!.validate()) {
      setState(() {
        _showFieldErrors = true;
        _error = 'Check the highlighted fields and try again.';
      });
      return;
    }
    final host = _host.text.trim().toLowerCase();
    final port = int.parse(_port.text.trim());
    final username = _username.text.trim();
    final id = sha256
        .convert(utf8.encode('$host\n$port\n$username'))
        .toString();
    if (widget.existing.contains(id)) {
      setState(() => _error = 'This mailbox is already connected.');
      return;
    }
    setState(() {
      _progress = 'Connecting to the mail server…';
      _error = null;
    });
    try {
      final account = MailboxAccount(
        id: id,
        host: host,
        port: port,
        username: username,
      );
      await widget.onConnect(
        account,
        _password.text,
        onProgress: (status) {
          if (mounted) setState(() => _progress = status);
        },
      );
      if (mounted) Navigator.pop(context, account);
    } catch (error, stack) {
      AppLog.error('mailbox.connect_failed', error, stack);
      if (!mounted) return;
      setState(() {
        _error = _errorMessage(error);
        _progress = null;
      });
    }
  }

  void _onFormChanged() {
    if (!_connecting && _error != null) setState(() => _error = null);
  }

  double _errorHeight(BuildContext context) {
    final media = MediaQuery.of(context);
    final visibleHeight = media.size.height - media.viewInsets.vertical;
    return (visibleHeight * 0.30).clamp(0, 160);
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_connecting,
    child: AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 480),
      titlePadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('Add IMAP mailbox'),
          if (_progress case final status?) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(
                status,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
          if (_error case final error?) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: _errorHeight(context)),
              child: SingleChildScrollView(
                primary: false,
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    style: Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(color: Theme.of(context).colorScheme.error),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
      content: SingleChildScrollView(
        child: Form(
          key: _form,
          autovalidateMode: _showFieldErrors
              ? AutovalidateMode.onUserInteraction
              : AutovalidateMode.disabled,
          onChanged: _onFormChanged,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'For Gmail, use imap.gmail.com, port 993, and a Google app password.',
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _host,
                enabled: !_connecting,
                decoration: const InputDecoration(
                  labelText: 'IMAP server',
                  hintText: 'imap.example.com',
                ),
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                validator: (value) =>
                    value == null ||
                        !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9.-]*$')
                            .hasMatch(value.trim())
                    ? 'Enter a server hostname.'
                    : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _port,
                enabled: !_connecting,
                decoration: const InputDecoration(labelText: 'TLS port'),
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                validator: (value) {
                  final port = int.tryParse(value?.trim() ?? '');
                  return port == null || port < 1 || port > 65535
                      ? 'Enter a valid port.'
                      : null;
                },
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _username,
                enabled: !_connecting,
                decoration: const InputDecoration(
                  labelText: 'Username or email address',
                ),
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Enter a username.'
                    : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _password,
                enabled: !_connecting,
                decoration: const InputDecoration(
                  labelText: 'Password or app password',
                ),
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                onFieldSubmitted: (_) => _submit(),
                validator: (value) => value == null || value.isEmpty
                    ? 'Enter an IMAP password.'
                    : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _connecting ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _connecting ? null : _submit,
          child: Text(_connecting ? 'Connecting…' : 'Connect'),
        ),
      ],
    ),
  );
}

String _errorMessage(Object error) => switch (error) {
  ImapException() => error.message,
  FormatException() => error.message,
  _ => 'Something went wrong. Please try again.',
};
