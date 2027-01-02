import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import 'analytics_view.dart';
import 'app_log.dart';
import 'category_rule_pages.dart';
import 'floating_actions.dart';
import 'gmail.dart';
import 'gmail_auth.dart';
import 'imap.dart';
import 'inbox.dart';
import 'inbox_cache.dart';
import 'inbox_search.dart';
import 'mail_content.dart';
import 'mail_sync.dart';
import 'mailbox.dart';
import 'outlook.dart';
import 'outlook_auth.dart';
import 'rule_editor.dart';
import 'rules.dart';
import 'saved_filters.dart';
import 'saved_filters_page.dart';
import 'search_field.dart';
import 'transaction_category.dart';
import 'transaction_details_page.dart';
import 'transaction_view_page.dart';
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
    this.outlookTransport,
    this.androidSync = false,
  });

  final CointrailStore store;
  final ImapConnector? openImapSession;
  final OutlookHttpTransport? outlookTransport;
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
      AppLog.debug('appearance.loaded', _appearanceLogFields(mode));
    } catch (error, stack) {
      // Follow the device appearance when the preference cannot be read.
      AppLog.error(
        'appearance.load_failed',
        error,
        stack,
        _appearanceLogFields(mode),
      );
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
      AppLog.info('appearance.changed', _appearanceLogFields(mode));
      if (mounted) setState(() => _themeMode = mode);
    } finally {
      if (mounted) setState(() => _savingTheme = false);
    }
  }

  static Map<String, Object> _appearanceLogFields(ThemeMode mode) {
    final brightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final dark =
        mode == ThemeMode.dark ||
        (mode == ThemeMode.system && brightness == Brightness.dark);
    final colors = (dark ? _darkTheme : _lightTheme).colorScheme;
    return {
      'mode': mode.name,
      'systemBrightness': brightness.name,
      'primaryColorArgb': colors.primary.toARGB32(),
    };
  }

  static ThemeData _theme(Brightness brightness) {
    const seed = Color(0xff1565c0);
    final isLight = brightness == Brightness.light;
    final colors = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.vibrant,
      primary: isLight ? seed : null,
      surface: isLight ? const Color(0xfff7f9fd) : const Color(0xff1a1a1a),
      surfaceContainerLowest: isLight ? null : const Color(0xff2c2c2c),
      surfaceContainerLow: isLight ? Colors.white : const Color(0xff2c2c2c),
      surfaceContainer: isLight ? null : const Color(0xff323232),
      surfaceContainerHigh: isLight ? null : const Color(0xff383838),
      surfaceContainerHighest: isLight ? null : const Color(0xff424242),
      outlineVariant: isLight ? null : const Color(0xff505050),
      surfaceTint: isLight ? null : Colors.transparent,
    );
    return ThemeData(
      colorScheme: colors,
      scaffoldBackgroundColor: colors.surface,
      useMaterial3: true,
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colors.primary,
        foregroundColor: colors.onPrimary,
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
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
      outlookTransport: widget.outlookTransport,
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
    this.outlookTransport,
    required this.androidSync,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final CointrailStore store;
  final ImapConnector? openImapSession;
  final OutlookHttpTransport? outlookTransport;
  final bool androidSync;
  final ThemeMode themeMode;
  final Future<void> Function(ThemeMode mode)? onThemeModeChanged;

  @override
  State<_Home> createState() => _HomeState();
}

typedef _MailboxScan = ({MailboxAccount account, DateTimeRange range});

enum _SyncOutcome { completed, failed, skipped }

enum _HomeDestination {
  transactions('Transactions', Icons.list_alt_outlined, Icons.list_alt),
  analytics('Analytics', Icons.insert_chart_outlined, Icons.insert_chart);

  const _HomeDestination(this.label, this.icon, this.selectedIcon);

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

class _HomeFabLocation extends FloatingActionButtonLocation {
  const _HomeFabLocation(this.maxContentWidth);

  final double maxContentWidth;

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry geometry) {
    final offset = FloatingActionButtonLocation.endFloat.getOffset(geometry);
    final safeWidth =
        geometry.scaffoldSize.width - geometry.minInsets.horizontal;
    final inset = (safeWidth - maxContentWidth).clamp(0.0, double.infinity) / 2;
    return offset.translate(
      geometry.textDirection == TextDirection.rtl ? inset : -inset,
      0,
    );
  }
}

enum _AppMenu {
  emailRules('Email rules', Icons.rule_outlined),
  categoryRules('Category rules', Icons.category_outlined),
  savedFilters('Saved Filters', Icons.bookmark_outline),
  mailboxes('Mailboxes', Icons.mail_outline);

  const _AppMenu(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _HomeState extends State<_Home> with WidgetsBindingObserver {
  static const _homeContentMaxWidth = 760.0;

  final _contentScaffoldKey = GlobalKey<ScaffoldState>();
  final _analyticsScrollController = ScrollController();
  final _transactionAddState = ValueNotifier(TransactionAddState.enabled);
  final _inboxChanges = ValueNotifier(0);
  late final MailWorkspace _workspace = MailWorkspace(
    widget.store,
    openSession: widget.openImapSession,
    outlookTransport: widget.outlookTransport,
  );
  late final InboxCache _inboxCache = InboxCache(
    widget.store,
    shared: widget.androidSync,
  );
  late final InboxLoader _inbox = InboxLoader(_workspace, _inboxCache);
  static const _androidSync = AndroidMailSync();
  final _mailboxOperations = <String, Future<void>>{};
  List<MailboxAccount> _accounts = [];
  Set<String> _reconnectIds = {};
  int _authRequest = 0;
  bool _editingMailbox = false;
  String? _connectProgress;
  final _emailRules = ValueNotifier<List<MailRule>>(const []);
  final _emailRuleSearch = TextEditingController();
  CategoryRuleSettings? _categorySettings;
  SavedFilterSettings _savedFilters = SavedFilterSettings();
  List<SavedTransaction> _transactions = [];
  TransactionFilter _transactionFilter = const TransactionFilter();
  _HomeDestination _homeDestination = _HomeDestination.transactions;
  bool _hasOpenedAnalytics = false;
  bool _returnToAnalyticsOnBack = false;
  List<MailHeader> _headers = [];
  List<String> _messageIds = [];
  MailboxAccount? _account;
  InboxSearch _search = const InboxSearch();
  String? _generation;
  MaterialPageRoute<void>? _inboxRoute;
  int _page = 0;
  int _request = 0;
  bool _workspaceLoading = true;
  bool _loading = false;
  bool _opening = false;
  Completer<void>? _transactionWrite;
  bool _active = true;
  bool _inboxLoadFailed = false;
  String? _storageError;
  CaptureProgress? _captureProgress;
  CaptureCancellation? _captureCancellation;
  bool _syncPending = false;
  bool _rulesSyncPending = false;
  bool _inboxUpdatePending = false;
  bool _transactionUpdatePending = false;
  Future<_SyncOutcome>? _sync;
  ({String mailboxId, Future<void> completion})? _mailboxReload;
  bool _reloadingAll = false;
  Timer? _timer;

  static const _pageSize = InboxLoader.pageSize;
  List<MailRule> get _rules => _emailRules.value;
  String get _emailRuleQuery => _emailRuleSearch.text.trim().toLowerCase();
  List<MailRule> get _listedEmailRules {
    final query = _emailRuleQuery;
    return [
      for (final rule in _rules)
        if (rule.name.toLowerCase().contains(query)) rule,
    ];
  }

  bool get _writingTransactions => _transactionWrite != null;
  bool get _mailboxesBusy => _opening || _captureProgress != null;

  int get _total => _messageIds.length;
  int get _pages => _total == 0 ? 1 : (_total + _pageSize - 1) ~/ _pageSize;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.androidSync) {
      _androidSync.listen(() async {
        await _mailboxReload?.completion;
        await _onWorkerCompleted();
      });
    } else {
      _timer = Timer.periodic(const Duration(minutes: 5), (_) {
        if (_active) unawaited(_syncAccounts());
      });
    }
    unawaited(_start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_homeDestination == _HomeDestination.analytics && _active != active) {
      setState(() => _active = active);
    } else {
      _active = active;
    }
    if (_active) {
      unawaited(_reloadReconnectStatus());
      _scheduleCacheCleanup();
      unawaited(_syncAccounts());
      if (widget.androidSync) {
        _inboxUpdatePending = true;
        unawaited(_updateInboxFromCache(cacheOnly: true));
      } else if (_inboxRoute?.isActive == true &&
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
    _analyticsScrollController.dispose();
    _transactionAddState.dispose();
    _inboxChanges.dispose();
    _emailRules.dispose();
    _emailRuleSearch.dispose();
    super.dispose();
  }

  void _setInboxState(VoidCallback update) {
    setState(update);
    _inboxChanges.value++;
  }

  Future<void> _start() async {
    try {
      final (
        accounts,
        rules,
        transactions,
        categorySettings,
        savedFilters,
      ) = await (
        widget.store.accounts(),
        widget.store.rules(),
        widget.store.transactions(),
        widget.store.categoryRuleSettings(),
        widget.store.savedFilterSettings(),
      ).wait;
      AppLog.info('workspace.loaded', {
        'mailboxes': accounts.length,
        'rules': rules.length,
        'transactions': transactions.length,
        'categoryRules': categorySettings.rules.length,
        'savedFilters': savedFilters.filters.length,
        'hasDefaultFilter': savedFilters.defaultId != null,
      });
      if (!mounted) return;
      _setInboxState(() {
        // Later reloads keep the filters chosen since launch.
        if (_categorySettings == null) {
          _transactionFilter = _transactionFilter.withSavedFilter(
            savedFilters.defaultFilter,
          );
        }
        _savedFilters = savedFilters;
        _accounts = accounts;
        _emailRules.value = rules;
        _categorySettings = categorySettings;
        _transactions = transactions;
        _account = accounts.firstOrNull;
        _search = const InboxSearch();
        _headers = [];
        _messageIds = [];
        _generation = null;
        _page = 0;
        _storageError = null;
        _workspaceLoading = false;
      });
      _scheduleCacheCleanup();
    } catch (error, stack) {
      AppLog.error('workspace.load_failed', error, stack);
      if (!mounted) return;
      const message = 'Local storage could not be opened.';
      setState(() {
        _storageError = message;
        _workspaceLoading = false;
      });
      _notice(message, error: true);
      return;
    }
    await _reloadReconnectStatus();
    if (!mounted) return;
    if (widget.androidSync) unawaited(_scheduleAndroidSync());
    unawaited(_syncAccounts());
    if (_inboxRoute?.isActive == true) {
      await _loadPage(0, reload: true, cacheFirst: true);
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

  Future<T> _withMailbox<T>(String id, Future<T> Function() action) async {
    if (widget.androidSync) return _androidSync.withMailbox(id, action);
    final previous = _mailboxOperations[id];
    final done = Completer<void>();
    _mailboxOperations[id] = done.future;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      if (identical(_mailboxOperations[id], done.future)) {
        _mailboxOperations.remove(id);
      }
      done.complete();
    }
  }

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
    final elapsed = Stopwatch()..start();
    bool isCurrent() => mounted && request == _request;
    if (!quiet) {
      _setInboxState(() {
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
      if (useCache) {
        if (page == 0) _inboxUpdatePending = false;
        result = await _inbox.loadCached(account, page: page);
      }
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
            ids: _messageIds,
            generation: _generation,
            refresh: reload,
            isCurrent: isCurrent,
          );
        });
      }
      if (result == null || !isCurrent()) return;
      AppLog.debug('inbox.page_loaded', {
        'page': result.number + 1,
        'headers': result.headers.length,
        'matches': result.ids.length,
        'searchActive': !search.isEmpty,
        'elapsedMs': elapsed.elapsedMilliseconds,
      });
      final loaded = result;
      _setInboxState(() {
        _headers = loaded.headers;
        _messageIds = loaded.ids;
        _generation = loaded.generation;
        _page = loaded.number;
        _inboxLoadFailed = false;
      });
    } catch (error, stack) {
      AppLog.error('inbox.load_failed', error, stack, {
        'page': page + 1,
        'searchActive': !search.isEmpty,
        'elapsedMs': elapsed.elapsedMilliseconds,
      });
      if (error is MailboxReconnectRequired) await _reloadReconnectStatus();
      if (!isCurrent() || quiet) return;
      _setInboxState(() => _inboxLoadFailed = true);
      if (_inboxRoute?.isActive == true) {
        _notice(_errorMessage(error), error: true);
      }
    } finally {
      if (isCurrent()) {
        if (!quiet) _setInboxState(() => _loading = false);
        if (widget.androidSync && !cacheOnly) {
          unawaited(_updateInboxFromCache());
        }
      }
    }
  }

  void _selectInboxMailbox(MailboxAccount? account) {
    _setInboxState(() {
      _request++;
      _account = account;
      _search = const InboxSearch();
      _headers = [];
      _messageIds = [];
      _generation = null;
      _page = 0;
      _loading = false;
      _inboxLoadFailed = false;
    });
  }

  Future<void> _switchMailbox(MailboxAccount? account) async {
    _selectInboxMailbox(account);
    if (_inboxRoute?.isActive == true) {
      await _loadPage(0, reload: true, cacheFirst: true);
    }
  }

  Future<void> _editInboxSearch() async {
    final account = _account;
    final search = await showInboxSearch(
      context,
      _search,
      matchesSubjectWords: account?.provider == MailboxProvider.gmail,
    );
    if (!mounted || search == null || _account != account) return;
    await _applyInboxSearch(search);
  }

  Future<void> _applyInboxSearch(InboxSearch search) async {
    _setInboxState(() {
      _search = search;
      _page = 0;
      _headers = [];
      _messageIds = [];
      _generation = null;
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

  Future<_SyncOutcome> _syncAccounts({
    bool force = false,
    bool rulesChanged = false,
  }) {
    if (_captureProgress != null || _writingTransactions) {
      _syncPending = true;
      _rulesSyncPending |= rulesChanged;
      return Future.value(_SyncOutcome.skipped);
    }
    final reload = _mailboxReload?.completion;
    if (reload != null) {
      return reload.then((_) {
        if (mounted) {
          return _syncAccounts(force: force, rulesChanged: rulesChanged);
        }
        return _SyncOutcome.skipped;
      });
    }
    _syncPending = false;
    rulesChanged |= _rulesSyncPending;
    _rulesSyncPending = false;
    final running = _sync;
    if (running != null) {
      if (!rulesChanged) return running;
      return running.then((_) {
        if (mounted) return _syncAccounts(rulesChanged: true);
        return _SyncOutcome.skipped;
      });
    }
    final categorySettings = _categorySettings;
    if (_accounts.isEmpty || categorySettings == null) {
      return Future.value(_SyncOutcome.skipped);
    }
    if (widget.androidSync) {
      return _sync = _runAndroidSync(
        force: force || rulesChanged,
        rulesChanged: rulesChanged,
      );
    }
    if (_rules.isEmpty &&
        !_accounts.any(
          (account) => _syncsInboxInForeground(account.provider),
        )) {
      return Future.value(_SyncOutcome.skipped);
    }
    final accounts = List.of(_accounts);
    final rules = List.of(_rules);
    final future = _runSync(accounts, rules, categorySettings);
    _sync = future;
    return future;
  }

  Future<_SyncOutcome> _runAndroidSync({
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
      return failures.isEmpty ? _SyncOutcome.completed : _SyncOutcome.failed;
    } catch (error, stack) {
      AppLog.error('sync.request_failed', error, stack);
      if (mounted) _notice('Mail sync could not start.', error: true);
      return _SyncOutcome.failed;
    } finally {
      _sync = null;
      await _onWorkerCompleted();
    }
  }

  Future<void> _onWorkerCompleted() async {
    if (!mounted) return;
    await _reloadReconnectStatus();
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
        _inboxRoute?.isActive != true ||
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
      quiet: _generation != null,
    );
  }

  Future<_SyncOutcome> _runSync(
    List<MailboxAccount> accounts,
    List<MailRule> rules,
    CategoryRuleSettings categorySettings,
  ) async {
    String? failure;
    try {
      for (final account in accounts) {
        if (!mounted) return _SyncOutcome.skipped;
        try {
          if (await widget.store.reconnectRequired(account.id)) continue;
          await _workspace.syncAccount(
            account,
            rules,
            categorySettings: categorySettings,
            cache: _syncsInboxInForeground(account.provider)
                ? _inboxCache
                : null,
          );
        } catch (error, stack) {
          AppLog.error('sync.mailbox_failed', error, stack);
          if (error is! MailboxReconnectRequired) {
            failure ??= '${account.username}: ${_errorMessage(error)}';
          }
        }
      }
      if (mounted) await _reloadTransactions();
    } catch (error, stack) {
      AppLog.error('sync.transactions_reload_failed', error, stack);
      failure ??= 'Saved transactions could not be loaded.';
    } finally {
      _sync = null;
      await _reloadReconnectStatus();
      if (_syncsInboxInForeground(_account?.provider)) {
        _inboxUpdatePending = true;
        unawaited(_updateInboxFromCache(cacheOnly: true));
      }
      if (mounted && failure != null) {
        _notice('Import delayed for $failure', error: true);
      }
    }
    return failure == null ? _SyncOutcome.completed : _SyncOutcome.failed;
  }

  Future<void> _reloadAllMailboxes() async {
    if (_captureProgress != null) return;
    final elapsed = Stopwatch()..start();
    final waiting = _mailboxReload != null;
    AppLog.debug('sync.reload_requested', {
      'waitingForMailboxReload': waiting,
      'joiningSync': !waiting && _sync != null,
    });
    setState(() => _reloadingAll = true);
    try {
      final outcome = await _syncAccounts(force: true);
      if (!mounted) return;
      final fields = {'elapsedMs': elapsed.elapsedMilliseconds};
      switch (outcome) {
        case _SyncOutcome.completed:
          AppLog.info('sync.reload_completed', {
            ...fields,
            'reconnectRequired': _reconnectIds.length,
          });
        case _SyncOutcome.failed:
          // The sync has already shown a notice for this failure.
          AppLog.error(
            'sync.reload_failed',
            StateError('A mailbox could not be synced.'),
            StackTrace.current,
            fields,
          );
          return;
        case _SyncOutcome.skipped:
          AppLog.debug('sync.reload_skipped', fields);
      }
      if (_reconnectIds.isNotEmpty) {
        _notice(
          'Sync incomplete. Reconnect the mailbox and try again.',
          error: true,
        );
      } else if (!widget.androidSync &&
          _rules.isEmpty &&
          _accounts.any(
            (account) => !_syncsInboxInForeground(account.provider),
          )) {
        _notice('Add an email rule to sync IMAP mailboxes.');
      } else if (outcome == _SyncOutcome.completed &&
          _captureProgress == null) {
        _notice('Sync completed');
      }
    } finally {
      if (mounted) setState(() => _reloadingAll = false);
    }
  }

  Future<void> _reloadMailbox(MailboxAccount account) async {
    if (_mailboxReload != null ||
        _mailboxesBusy ||
        _editingMailbox ||
        _writingTransactions ||
        !_accounts.contains(account)) {
      return;
    }
    final reload = _runMailboxReload(account, after: _sync);
    _setInboxState(() {
      _mailboxReload = (mailboxId: account.id, completion: reload);
    });
    await reload;
  }

  Future<void> _runMailboxReload(
    MailboxAccount account, {
    required Future<void>? after,
  }) async {
    final elapsed = Stopwatch()..start();
    final fields = {'provider': account.provider.name};
    AppLog.debug('mailbox.reload_requested', {
      ...fields,
      'waitingForSync': after != null,
    });
    String? failure;
    try {
      try {
        await after;
        if (!mounted) return;
        if (widget.androidSync) {
          final failures = await _androidSync.request(
            force: true,
            mailboxId: account.id,
          );
          failure = failures.firstOrNull;
        } else {
          final rules = List.of(_rules);
          final categorySettings = _categorySettings!;
          await _withMailbox(account.id, () async {
            if (!await widget.store.hasMailbox(account.id)) {
              throw const FormatException(
                'This mailbox is no longer connected.',
              );
            }
            if (await widget.store.reconnectRequired(account.id)) {
              throw const MailboxReconnectRequired();
            }
            await _workspace.syncAccount(
              account,
              rules,
              categorySettings: categorySettings,
              cache: _inboxCache,
            );
          });
        }
      } catch (error, stack) {
        AppLog.error('mailbox.reload_failed', error, stack, fields);
        failure = _errorMessage(error);
      }
      if (!mounted) return;
      await _reloadReconnectStatus();
      if (!mounted) return;
      if (_reconnectIds.contains(account.id)) {
        failure = 'Reconnect this mailbox in the Inbox and try again.';
      }
      try {
        await _reloadTransactions();
      } catch (error, stack) {
        AppLog.error(
          'mailbox.reload_transactions_failed',
          error,
          stack,
          fields,
        );
        failure ??= 'Saved transactions could not be loaded.';
      }
      if (!mounted) return;
      if (_account?.id == account.id) {
        _inboxUpdatePending = true;
        if (_inboxRoute?.isActive == true) {
          await _updateInboxFromCache(cacheOnly: true);
        } else {
          _selectInboxMailbox(account);
        }
      }
      if (failure == null) {
        AppLog.info('mailbox.reload_completed', {
          ...fields,
          'elapsedMs': elapsed.elapsedMilliseconds,
        });
      }
      if (mounted && (failure != null || _captureProgress == null)) {
        _notice(failure ?? 'Sync completed', error: failure != null);
      }
    } finally {
      if (mounted) _setInboxState(() => _mailboxReload = null);
    }
  }

  Future<void> _openMessage(MailHeader header) async {
    final route = _inboxRoute;
    final account = _account;
    final expectedGeneration = _generation;
    final categorySettings = _categorySettings;
    if (_mailboxesBusy ||
        _loading ||
        account == null ||
        expectedGeneration == null ||
        categorySettings == null) {
      return;
    }
    _setInboxState(() => _opening = true);
    try {
      final (message: opened, :mailboxChanged) = await _withMailbox(
        account.id,
        () => _inbox.openMessage(account, expectedGeneration, header.id!),
      );
      if (!mounted || route?.isCurrent != true) return;
      if (opened == null) {
        _notice(
          mailboxChanged
              ? 'The inbox changed. Open the email again after it refreshes.'
              : 'This email is no longer in the inbox.',
        );
        await _loadPage(0, reload: true);
        return;
      }
      final saved = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (messageContext) => MessagePage(
            message: opened,
            rules: List.of(_rules),
            categorySettings: categorySettings,
            onSaveRule: _saveRule,
            onRuleCreated: () => Navigator.of(messageContext).pop(true),
            onSaveTransaction: (rule, values, categoryMatch) async {
              await _mailboxReload?.completion;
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
                'hasDescription': values.description != null,
                ...categoryMatch.logFields,
              });
              await _reloadTransactions();
              return inserted;
            },
          ),
        ),
      );
      if (saved == true && mounted && route?.isCurrent == true) {
        Navigator.of(context).pop();
        _notice('Rule saved.');
      }
    } catch (error, stack) {
      AppLog.error('inbox.message_open_failed', error, stack);
      if (error is MailboxReconnectRequired) await _reloadReconnectStatus();
      if (mounted && route?.isCurrent == true) {
        _notice(_errorMessage(error), error: true);
      }
    } finally {
      if (mounted) {
        _setInboxState(() => _opening = false);
        if (widget.androidSync) unawaited(_updateInboxFromCache());
      }
    }
  }

  Future<void> _saveRule(MailRule rule) async {
    final previous = _rules.where((saved) => saved.id == rule.id).firstOrNull;
    await widget.store.saveRule(rule);
    final rules = await widget.store.rules();
    AppLog.info('rule.saved', {
      'ruleId': rule.id,
      'ruleName': rule.name,
      'markedSources': [for (final source in rule.markedSources) source.name],
      'merchantSource': rule.merchantSource,
      'paymentMode': rule.paymentMode.id,
      if (previous != null) 'previousPaymentMode': previous.paymentMode.id,
      'rules': rules.length,
      if (rule.configuredValues.isNotEmpty)
        'configuredFields': [
          for (final field in rule.configuredValues.keys) field.name,
        ],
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

  Future<void> _showInbox({MailboxAccount? mailbox}) async {
    if (_inboxRoute != null || _mailboxesBusy) return;
    if (mailbox != null && !_accounts.contains(mailbox)) return;
    if (mailbox != null &&
        (mailbox.id != _account?.id ||
            _inboxUpdatePending && _generation != null && !_loading)) {
      _selectInboxMailbox(mailbox);
    }
    final route = MaterialPageRoute<void>(
      builder: (_) => ListenableBuilder(
        listenable: _inboxChanges,
        builder: (_, _) => Scaffold(
          appBar: AppBar(
            title: const Text('Inbox'),
            actions: [
              IconButton(
                onPressed: _account == null || _loading || _opening
                    ? null
                    : _refresh,
                icon: const Icon(Icons.refresh),
                tooltip: 'Refresh inbox',
              ),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: _inboxView(),
            ),
          ),
        ),
      ),
    );
    _inboxRoute = route;
    final closing = Navigator.of(context).push(route);
    final reusePage = _generation != null && !_inboxLoadFailed;
    AppLog.info(
      mailbox == null
          ? 'navigation.rule_sample_inbox_opened'
          : 'navigation.mailbox_inbox_opened',
      {
        'mailboxes': _accounts.length,
        'reusedPage': reusePage,
        'loadInProgress': _loading,
        'searchActive': !_search.isEmpty,
      },
    );
    if (!_loading && !reusePage) {
      unawaited(_loadPage(_page, reload: true, cacheFirst: true));
    } else if (widget.androidSync) {
      unawaited(_updateInboxFromCache(cacheOnly: true));
    }
    await closing;
    if (identical(_inboxRoute, route)) _inboxRoute = null;
  }

  Future<void> _showMailboxes() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('Mailboxes')),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListenableBuilder(
                listenable: _inboxChanges,
                builder: (_, _) => FloatingActions(
                  action: FloatingActionButton(
                    heroTag: null,
                    tooltip: 'Add mailbox',
                    onPressed: _mailboxesBusy || _editingMailbox
                        ? null
                        : _addMailbox,
                    child: const Icon(Icons.add),
                  ),
                  child: Column(
                    children: [
                      if (_connectProgress case final status?)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                          child: _ConnectionProgress(status),
                        ),
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(20, 10, 20, 80),
                          children: [
                            if (_accounts.isEmpty)
                              const _Empty(
                                icon: Icons.mail_outline,
                                title: 'No mailboxes connected',
                                description: 'Connect Gmail, Outlook, or an IMAP mailbox.',
                              ),
                            for (final account in _accounts)
                              _mailboxCard(account),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _mailboxCard(MailboxAccount account) {
    final reloading = _mailboxReload?.mailboxId == account.id;
    final reconnectRequired = _reconnectIds.contains(account.id);
    return Card(
      key: ValueKey(account.id),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: _mailboxIcon(account.provider, 24),
        title: Text(account.username),
        subtitle: reconnectRequired ? const Text('Reconnect required') : null,
        onTap: _mailboxesBusy ? null : () => _showInbox(mailbox: account),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (reloading)
              _reloadProgress('Reloading mailbox')
            else
              IconButton(
                tooltip: 'Reload mailbox',
                onPressed:
                    _mailboxReload == null &&
                        !_mailboxesBusy &&
                        !_editingMailbox &&
                        !reconnectRequired
                    ? () => _reloadMailbox(account)
                    : null,
                icon: const Icon(Icons.refresh),
              ),
            IconButton(
              tooltip: 'Disconnect mailbox',
              onPressed: _canEditMailbox(account)
                  ? () => _disconnectMailbox(account)
                  : null,
              icon: const Icon(Icons.link_off),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reloadProgress(String label) => SizedBox.square(
    dimension: 48,
    child: Center(
      child: SizedBox.square(
        dimension: 22,
        child: CircularProgressIndicator(strokeWidth: 2, semanticsLabel: label),
      ),
    ),
  );

  Future<void> _showEmailRules() async {
    if (!widget.androidSync &&
        _captureProgress == null &&
        _account != null &&
        _generation == null &&
        !_loading &&
        !_inboxLoadFailed) {
      AppLog.debug('inbox.preload_started');
      unawaited(_loadPage(0, reload: true));
    }
    _emailRuleSearch.clear();
    final changes = Listenable.merge([
      _emailRules,
      _emailRuleSearch,
      _inboxChanges,
    ]);
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (pageContext) => Scaffold(
          appBar: AppBar(title: const Text('Email rules')),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListenableBuilder(
                listenable: changes,
                builder: (_, _) => _emailRulesView(
                  onScan: () => _requestMailboxScan(pageContext),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _requestMailboxScan(BuildContext pageContext) async {
    final initialAccount =
        _accounts.where((account) => account.id == _account?.id).firstOrNull ??
        _accounts.firstOrNull;
    if (initialAccount == null || _rules.isEmpty) return;
    final scan = await showDialog<_MailboxScan>(
      context: pageContext,
      builder: (_) => _ScanMailboxDialog(
        accounts: _accounts,
        initialAccount: initialAccount,
      ),
    );
    if (scan != null && mounted) await _captureTransactions(scan);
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

  Future<void> _showSavedFilters() => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) =>
          SavedFiltersPage(settings: _savedFilters, onSave: _saveSavedFilters),
    ),
  );

  Future<void> _saveSavedFilters(SavedFilterSettings updated) async {
    await widget.store.saveSavedFilterSettings(updated);
    if (!mounted) return;
    setState(() {
      _savedFilters = updated;
      final activeId = _transactionFilter.savedFilterId;
      if (activeId == null) return;
      final active = updated.byId(activeId);
      if (active?.options != _transactionFilter.options) {
        _transactionFilter = _transactionFilter.withSavedFilter(active);
      }
    });
  }

  Future<void> _openAppMenuItem(_AppMenu item) async {
    final fields = {'page': item.name};
    final event = switch (item) {
      _AppMenu.emailRules || _AppMenu.categoryRules => 'rules',
      _AppMenu.savedFilters => 'saved_filters',
      _AppMenu.mailboxes => 'mailboxes',
    };
    AppLog.debug('navigation.app_menu_selected', fields);
    try {
      Navigator.of(context).pop();
      final route = switch (item) {
        _AppMenu.emailRules => _showEmailRules(),
        _AppMenu.categoryRules => _showCategoryRules(),
        _AppMenu.savedFilters => _showSavedFilters(),
        _AppMenu.mailboxes => _showMailboxes(),
      };
      AppLog.info('navigation.${event}_opened', fields);
      await route;
    } catch (error, stack) {
      AppLog.error('navigation.${event}_open_failed', error, stack, fields);
      if (mounted) {
        _notice('Could not open ${item.label.toLowerCase()}.', error: true);
      }
    }
  }

  Future<void> _openRuleEditor(MailRule rule) async {
    if (_emailRuleQuery.isNotEmpty) {
      AppLog.info('email_rules.search_result_opened', {'ruleId': rule.id});
    }
    final sample = rule.sample;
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
    if (updated != null && mounted) _notice('Rule updated.');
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
        'searchActive': _emailRuleQuery.isNotEmpty,
      });
      if (mounted) _notice(_errorMessage(error));
    }
  }

  Future<void> _reloadTransactions() async {
    final transactions = await widget.store.transactions();
    if (mounted) setState(() => _transactions = transactions);
  }

  /// Reads again when a transaction write overlaps the read.
  Future<void> _reloadCapturedTransactions() async {
    while (true) {
      await _transactionWrite?.future;
      final current = _transactions;
      final transactions = await widget.store.transactions();
      if (!mounted) return;
      if (!_writingTransactions && identical(_transactions, current)) {
        setState(() => _transactions = transactions);
        return;
      }
      AppLog.debug('capture.transactions_reload_retried');
    }
  }

  Future<void> _openAddTransaction() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final draft = SavedTransaction.manualDraft(DateTime.now());
    final saved = await Navigator.of(context).push<SavedTransaction>(
      MaterialPageRoute(
        builder: (_) => TransactionDetailsPage.add(
          transaction: draft,
          onSave: _createTransaction,
        ),
      ),
    );
    if (!mounted || saved == null) return;
    if (!_transactionFilter.includesDate(saved.date, DateTime.now()) ||
        !_transactionFilter.matches(saved)) {
      _notice('Transaction saved outside the current view.');
    }
  }

  Future<bool> _createTransaction(SavedTransaction transaction) {
    const fields = {'entryPoint': 'floating_action_button'};
    return _writeTransactions(
      operation: 'create',
      successEvent: 'transaction.created',
      write: () async {
        AppLog.debug('transaction.create_started', fields);
        if (!await widget.store.saveTransaction(transaction)) {
          throw StateError('The transaction was not inserted.');
        }
      },
      apply: () => _transactions = [transaction, ..._transactions],
      fields: fields,
    );
  }

  void _openTransaction(SavedTransaction transaction) {
    AppLog.debug('transaction.view_opened', {'manual': transaction.isManual});
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => TransactionViewPage(
          transaction: transaction,
          readEmailBody: transaction.isManual
              ? null
              : () => widget.store.readTransactionEmailBody(transaction.hash),
          onChangeCategory: (transaction, category) =>
              _changeTransactionCategories([transaction], category),
          onSave: _saveTransactionEdits,
          onDelete: (transaction) => _deleteTransactions([transaction]),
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
        'paymentModeChanged': transaction.paymentMode != original.paymentMode,
      });
      return widget.store.updateTransaction(transaction);
    },
    apply: () => _transactions = [
      for (final item in _transactions)
        item.hash == transaction.hash ? transaction : item,
    ],
  );

  Future<bool> _changeTransactionCategories(
    List<SavedTransaction> transactions,
    TransactionCategory category,
  ) async {
    final hashes = transactions.map((transaction) => transaction.hash).toSet();
    if (hashes.isEmpty) return false;
    final fields = {'count': hashes.length, 'categoryId': category.id};
    return _writeTransactions(
      operation: 'change_category',
      successEvent: 'transaction.category_changed',
      write: () {
        AppLog.debug('transaction.change_category_started', fields);
        return widget.store.updateTransactionCategories(hashes, category);
      },
      apply: () => _transactions = [
        for (final item in _transactions)
          hashes.contains(item.hash) ? item.copyWith(category: category) : item,
      ],
      errorMessage: hashes.length == 1
          ? 'The transaction’s category could not be changed. Try again.'
          : 'The selected transactions’ category could not be changed. Try again.',
      fields: fields,
    );
  }

  Future<bool> _deleteTransactions(List<SavedTransaction> transactions) async {
    final count = transactions.length;
    if (count == 0 || _writingTransactions) return false;
    final transaction = transactions.first;
    final removal = count == 1
        ? 'Remove the ${transaction.values.amount} transaction for '
              '${transaction.values.merchantDisplayName}?'
        : 'Remove the selected transactions?';
    final recapture = count == 1
        ? 'You can capture it again from the email.'
        : 'You can capture them again from their emails.';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          count == 1 ? 'Delete transaction?' : 'Delete $count transactions?',
        ),
        content: Text(
          transactions.any((item) => item.isManual)
              ? removal
              : '$removal $recapture',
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
    Map<String, Object> fields = const {},
  }) async {
    if (_writingTransactions) {
      AppLog.error(
        'transaction.${operation}_rejected',
        StateError('Another write is running.'),
        StackTrace.current,
        fields,
      );
      return false;
    }
    final running = Completer<void>();
    setState(() => _transactionWrite = running);
    try {
      await (_mailboxReload?.completion ?? _sync);
      await write();
      AppLog.info(successEvent, fields);
      if (mounted) setState(apply);
      return true;
    } catch (error, stack) {
      AppLog.error('transaction.${operation}_failed', error, stack, fields);
      if (mounted && errorMessage != null) _notice(errorMessage, error: true);
      return false;
    } finally {
      running.complete();
      if (mounted) {
        setState(() => _transactionWrite = null);
        if (_active && _syncPending) unawaited(_syncAccounts());
        if (widget.androidSync) {
          unawaited(_updateTransactionsFromStorage());
          unawaited(_updateInboxFromCache());
        }
      }
    }
  }

  Future<void> _captureTransactions(_MailboxScan scan) async {
    final (account: account, range: range) = scan;
    final categorySettings = _categorySettings;
    if (_mailboxesBusy ||
        _editingMailbox ||
        _rules.isEmpty ||
        categorySettings == null ||
        !_accounts.contains(account)) {
      return;
    }

    final rules = List.of(_rules);
    final elapsed = Stopwatch()..start();
    AppLog.debug('capture.requested', {'mailboxes': _accounts.length});
    AppLog.info('capture.started', {'rules': rules.length});
    var progress = const CaptureProgress(stage: 'Waiting for mailbox sync…');
    final cancellation = CaptureCancellation();
    _setInboxState(() {
      _captureProgress = progress;
      _captureCancellation = cancellation;
    });
    Map<String, Object> captureStats() => {
      'candidates': ?progress.total,
      'processed': progress.processed,
      'saved': progress.saved,
      'duplicates': progress.duplicates,
      'skipped': progress.skipped,
      'elapsedMs': elapsed.elapsedMilliseconds,
    };
    String? failure;
    var cancelled = false;
    var capturing = false;
    Future<void> capture() async {
      await (_mailboxReload?.completion ?? _sync);
      await _withMailbox(account.id, () async {
        if (!mounted) return;
        cancellation.check();
        capturing = true;
        await _workspace.captureAccount(
          account,
          rules,
          categorySettings: categorySettings,
          start: range.start,
          end: range.end,
          onProgress: (update) {
            progress = update;
            if (mounted) _setInboxState(() => _captureProgress = update);
          },
          cancellation: cancellation,
        );
      });
    }

    try {
      final running = capture();
      // A scan that is still waiting for the mailbox can stop immediately.
      await Future.any([
        running,
        cancellation.whenCancelled.then(
          (_) => capturing ? running : throw const CaptureCancelled(),
        ),
      ]);
      if (!mounted) return;
      AppLog.info('capture.completed', captureStats());
    } on CaptureCancelled {
      AppLog.info('capture.cancelled', captureStats());
      cancelled = true;
    } catch (error, stack) {
      AppLog.error('capture.failed', error, stack, captureStats());
      if (error is MailboxReconnectRequired) await _reloadReconnectStatus();
      failure = _errorMessage(error);
    }
    if (!mounted) return;
    try {
      // Nothing was saved unless the emails were listed.
      if (progress.total != null) await _reloadCapturedTransactions();
    } catch (error, stack) {
      AppLog.error('capture.transactions_reload_failed', error, stack);
      failure ??= 'Saved transactions could not be loaded.';
    }
    if (!mounted) return;
    _setInboxState(() {
      _captureProgress = null;
      _captureCancellation = null;
    });
    _notice(
      [
        if (cancelled) 'Scan cancelled.',
        ?failure,
        progress.saved == 1
            ? '1 transaction added'
            : '${progress.saved} transactions added',
      ].join('\n'),
      error: failure != null,
    );
    if (_active && _syncPending) unawaited(_syncAccounts());
    if (widget.androidSync) {
      unawaited(_updateTransactionsFromStorage());
      unawaited(_updateInboxFromCache());
    }
  }

  void _cancelCapture() {
    final cancellation = _captureCancellation;
    if (cancellation == null || cancellation.isCancelled) return;
    AppLog.debug('capture.cancel_requested', {
      'processed': _captureProgress?.processed ?? 0,
    });
    _setInboxState(cancellation.cancel);
  }

  Future<void> _addMailbox() async {
    if (_mailboxesBusy || _editingMailbox) return;
    AppLog.debug('mailbox.add_opened', {'mailboxes': _accounts.length});
    _setInboxState(() => _editingMailbox = true);
    try {
      final provider = await showDialog<MailboxProvider>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Add mailbox'),
          children: [
            for (final (provider, label) in const [
              (MailboxProvider.gmail, 'Gmail'),
              (MailboxProvider.outlook, 'Outlook'),
              (MailboxProvider.imap, 'Other'),
            ])
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 4,
                ),
                leading: _mailboxIcon(provider, 32),
                title: Text(label),
                subtitle: provider == MailboxProvider.outlook
                    ? const Text('Personal Microsoft account')
                    : null,
                titleTextStyle: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(fontSize: 18),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, provider),
              ),
          ],
        ),
      );
      if (provider == null || !mounted) return;
      AppLog.debug('mailbox.provider_selected', {'provider': provider.name});
      final MailboxAccount? account;
      switch (provider) {
        case MailboxProvider.gmail:
          account = await _workspace.authorizeGmail();
        case MailboxProvider.outlook:
          try {
            account = await _workspace.authorizeOutlook(
              onProgress: (status) {
                if (mounted) _setInboxState(() => _connectProgress = status);
              },
            );
          } finally {
            if (mounted) _setInboxState(() => _connectProgress = null);
          }
        case MailboxProvider.imap:
          account = await showDialog<MailboxAccount>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _AddMailboxDialog(
              existing: _accounts.map((account) => account.id).toSet(),
              onConnect: _workspace.addAccount,
            ),
          );
      }
      if (account == null || !mounted) return;
      AppLog.info('mailbox.connected', {'provider': account.provider.name});
      _inboxCache.allowAccount(account.id);
      final accounts = [..._accounts, account];
      _setInboxState(() => _accounts = accounts);
      _notice('Mailbox connected.');
      if (widget.androidSync) unawaited(_scheduleAndroidSync());
      await _switchMailbox(account);
    } catch (error, stack) {
      AppLog.error('mailbox.connect_failed', error, stack);
      if (mounted) _notice(_errorMessage(error), error: true);
    } finally {
      if (mounted) _setInboxState(() => _editingMailbox = false);
    }
  }

  Future<void> _reconnectMailbox(MailboxAccount account) async {
    if (!_canEditMailbox(account)) return;
    AppLog.debug('mailbox.reconnect_requested', {
      'provider': account.provider.name,
    });
    _setInboxState(() => _editingMailbox = true);
    try {
      await _sync;
      if (!mounted) return;
      final MailboxAccount? connected;
      switch (account.provider) {
        case MailboxProvider.gmail || MailboxProvider.outlook:
          connected = await _withMailbox(account.id, () async {
            final authorized = account.provider == MailboxProvider.gmail
                ? await _workspace.authorizeGmail(reconnect: account)
                : await _workspace.authorizeOutlook(reconnect: account);
            if (authorized != null && widget.androidSync) {
              await _androidSync.cancelReconnectNotification(account.id);
            }
            return authorized;
          });
        case MailboxProvider.imap:
          connected = await showDialog<MailboxAccount>(
            context: context,
            barrierDismissible: false,
            builder: (_) => _AddMailboxDialog(
              existing: const {},
              reconnect: account,
              onConnect: (mailbox, password, {onProgress}) => _withMailbox(
                mailbox.id,
                () async {
                  await _workspace.reconnectImap(
                    mailbox,
                    password,
                    onProgress: onProgress,
                  );
                  if (widget.androidSync) {
                    await _androidSync.cancelReconnectNotification(mailbox.id);
                  }
                },
              ),
            ),
          );
      }
      if (connected == null || !mounted) return;
      if (account.provider == MailboxProvider.outlook) {
        _setInboxState(() {
          _accounts = [
            for (final item in _accounts)
              item.id == account.id ? connected! : item,
          ];
          if (_account?.id == account.id) _account = connected;
        });
      }
      await _reloadReconnectStatus();
      if (!mounted) return;
      AppLog.info('mailbox.reconnected', {'provider': account.provider.name});
      _notice('Mailbox reconnected.');
      if (!widget.androidSync &&
          _account?.id == account.id &&
          _inboxRoute?.isActive == true) {
        unawaited(_loadPage(0, reload: true));
      }
      if (_sync case final running?) await running;
      if (mounted) unawaited(_syncAccounts(force: true));
    } catch (error, stack) {
      AppLog.error('mailbox.reconnect_failed', error, stack, {
        'provider': account.provider.name,
      });
      if (mounted) _notice(_errorMessage(error), error: true);
    } finally {
      if (mounted) _setInboxState(() => _editingMailbox = false);
    }
  }

  Future<void> _reloadReconnectStatus() async {
    final request = ++_authRequest;
    final accounts = List.of(_accounts);
    try {
      final flags = await Future.wait(
        accounts.map((account) => widget.store.reconnectRequired(account.id)),
      );
      if (!mounted || request != _authRequest) return;
      final next = {
        for (final (index, account) in accounts.indexed)
          if (flags[index]) account.id,
      };
      if (_reconnectIds.length == next.length &&
          _reconnectIds.containsAll(next)) {
        return;
      }
      _setInboxState(() => _reconnectIds = next);
    } catch (error, stack) {
      AppLog.error('mailbox.reconnect_status_failed', error, stack);
    }
  }

  Widget _reconnectBanner(MailboxAccount account) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: Theme.of(context).colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(12),
      child: ListTile(
        leading: const Icon(Icons.link_off),
        title: const Text('Mailbox needs reconnecting'),
        subtitle: Text(
          account.username,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: TextButton(
          onPressed: _canEditMailbox(account)
              ? () => _reconnectMailbox(account)
              : null,
          child: const Text('Reconnect'),
        ),
      ),
    ),
  );

  bool _canEditMailbox(MailboxAccount account) =>
      !_mailboxesBusy &&
      !_editingMailbox &&
      _mailboxReload?.mailboxId != account.id;

  Future<void> _disconnectMailbox(MailboxAccount account) async {
    if (!_canEditMailbox(account)) return;
    AppLog.debug('mailbox.disconnect_requested', {
      'provider': account.provider.name,
    });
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
    if (confirmed != true || !mounted || !_canEditMailbox(account)) {
      return;
    }
    try {
      // Remove it from future sync runs before waiting for the current run.
      _setInboxState(() {
        _opening = true;
        if (_account?.id == account.id) _request++;
        _accounts = _accounts.where((item) => item.id != account.id).toList();
      });
      if (!widget.androidSync) await _sync;
      await _withMailbox(account.id, () async {
        await _workspace.removeAccount(account);
        await _inboxCache.disconnect(account.id);
        if (widget.androidSync) {
          await _androidSync.cancelReconnectNotification(account.id);
        }
      });
      if (widget.androidSync) unawaited(_scheduleAndroidSync());
      if (mounted) _setInboxState(() => _reconnectIds.remove(account.id));
      AppLog.info('mailbox.disconnected', {'provider': account.provider.name});
      if (mounted && _account?.id == account.id) {
        await _switchMailbox(_accounts.firstOrNull);
      }
    } catch (error, stack) {
      AppLog.error('mailbox.disconnect_failed', error, stack);
      if (mounted) {
        _notice(_errorMessage(error), error: true);
        await _start();
      }
    } finally {
      if (mounted) {
        _setInboxState(() => _opening = false);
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
    final menuAvailable = _categorySettings != null && !_writingTransactions;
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

  void _scrollToTop() {
    AppLog.debug('${_homeDestination.name}.scroll_to_top');
    final controller = _homeDestination == _HomeDestination.analytics
        ? _analyticsScrollController
        : PrimaryScrollController.maybeOf(context);
    if (controller == null || !controller.hasClients) return;
    unawaited(
      controller.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      ),
    );
  }

  void _selectHomeDestination(
    int index, {
    required String source,
    TransactionFilter? transactionFilter,
  }) {
    final destination = _HomeDestination.values[index];
    if (destination == _homeDestination && transactionFilter == null) return;
    final fields = {'destination': destination.name, 'source': source};
    AppLog.debug('navigation.home_destination_requested', {
      'previous': _homeDestination.name,
      ...fields,
    });
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _returnToAnalyticsOnBack =
          destination == _HomeDestination.transactions &&
          transactionFilter != null;
      _homeDestination = destination;
      if (transactionFilter != null) _transactionFilter = transactionFilter;
      if (destination == _HomeDestination.analytics) _hasOpenedAnalytics = true;
    });
    AppLog.info('navigation.home_destination_changed', fields);
  }

  void _onHomeDestinationSelected(int index) {
    const source = 'bottom_navigation';
    try {
      _selectHomeDestination(index, source: source);
    } catch (error, stack) {
      AppLog.error('navigation.home_destination_failed', error, stack, {
        'destinationIndex': index,
        'source': source,
      });
      _notice('Couldn’t switch tabs. Try again.', error: true);
    }
  }

  void _returnToAnalytics() {
    final defaultFilter = _savedFilters.defaultFilter;
    final fields = {'hasDefaultFilter': defaultFilter != null};
    AppLog.debug('analytics.drilldown_back_requested', fields);
    try {
      _selectHomeDestination(
        _HomeDestination.analytics.index,
        source: 'analytics_drilldown_back',
        transactionFilter: const TransactionFilter().withSavedFilter(
          defaultFilter,
        ),
      );
      AppLog.info('analytics.drilldown_returned', fields);
    } catch (error, stack) {
      AppLog.error('analytics.drilldown_back_failed', error, stack, fields);
      _notice('Couldn’t return to Analytics. Try again.', error: true);
    }
  }

  Widget _homeFooter() {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _homeContentMaxWidth),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Material(
              color: scheme.surfaceContainerHigh,
              elevation: 6,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: NavigationBar(
                height: 48,
                backgroundColor: Colors.transparent,
                indicatorColor: scheme.primary,
                elevation: 0,
                selectedIndex: _homeDestination.index,
                onDestinationSelected: _onHomeDestinationSelected,
                labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
                destinations: [
                  for (final destination in _HomeDestination.values)
                    NavigationDestination(
                      label: destination.label,
                      icon: Icon(destination.icon),
                      selectedIcon: Icon(
                        destination.selectedIcon,
                        color: scheme.onPrimary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _homeContent(bool menuAvailable) {
    final showAnalytics = _homeDestination == _HomeDestination.analytics;
    final reconnect = _accounts
        .where((account) => _reconnectIds.contains(account.id))
        .firstOrNull;
    return ValueListenableBuilder(
      valueListenable: _transactionAddState,
      builder: (context, addState, body) => Scaffold(
        key: _contentScaffoldKey,
        extendBody: true,
        drawer: menuAvailable
            ? Drawer(
                semanticLabel: 'App menu',
                child: SafeArea(
                  child: ListView(
                    // Keeps the header title from scrolling the menu.
                    primary: false,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    children: [
                      for (final item in _AppMenu.values)
                        ListTile(
                          leading: Icon(item.icon),
                          title: Text(item.label),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _openAppMenuItem(item),
                        ),
                    ],
                  ),
                ),
              )
            : null,
        onDrawerChanged: (open) {
          AppLog.debug('navigation.app_menu_visibility', {'open': open});
        },
        bottomNavigationBar: _homeFooter(),
        floatingActionButtonLocation: const _HomeFabLocation(
          _homeContentMaxWidth,
        ),
        floatingActionButton:
            showAnalytics ||
                _workspaceLoading ||
                addState == TransactionAddState.hidden
            ? null
            : AddTransactionButton(
                onPressed:
                    _writingTransactions ||
                        _storageError != null ||
                        addState == TransactionAddState.disabled
                    ? null
                    : _openAddTransaction,
              ),
        body: body,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _homeContentMaxWidth),
          child: _workspaceLoading
              ? CircularProgressIndicator(
                  semanticsLabel: showAnalytics
                      ? 'Loading analytics'
                      : 'Loading transactions',
                )
              : Column(
                  children: [
                    if (reconnect != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: _reconnectBanner(reconnect),
                      ),
                    if (_connectProgress case final status?)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: _ConnectionProgress(status),
                      ),
                    Expanded(
                      child: IndexedStack(
                        index: _homeDestination.index,
                        sizing: StackFit.expand,
                        children: [
                          TransactionsView(
                            transactions: _transactions,
                            filter: _transactionFilter,
                            savedFilters: _savedFilters.filters,
                            onFilterChanged: (filter) =>
                                setState(() => _transactionFilter = filter),
                            onOpenTransaction: _openTransaction,
                            onBackFromDrilldown: _returnToAnalyticsOnBack
                                ? _returnToAnalytics
                                : null,
                            onChangeTransactionCategories:
                                _changeTransactionCategories,
                            onDeleteTransactions: _deleteTransactions,
                            onConnectMailbox:
                                _accounts.isEmpty &&
                                    _storageError == null &&
                                    !_mailboxesBusy
                                ? _addMailbox
                                : null,
                            addState: _transactionAddState,
                            active: !showAnalytics,
                            busy: _writingTransactions,
                            storageError: _storageError,
                          ),
                          if (_hasOpenedAnalytics)
                            AnalyticsView(
                              transactions: _transactions,
                              scrollController: _analyticsScrollController,
                              active: showAnalytics && _active,
                              storageError: _storageError,
                              onOpenTransactions: (filter) =>
                                  _selectHomeDestination(
                                    _HomeDestination.transactions.index,
                                    source: 'analytics_drilldown',
                                    transactionFilter: filter,
                                  ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  AppBar _homeHeader(bool menuAvailable) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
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
          Flexible(
            child: TextButton(
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurface,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size.square(48),
                textStyle: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              onPressed: _scrollToTop,
              child: Tooltip(
                message: 'Scroll to top',
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(_homeDestination.label),
                ),
              ),
            ),
          ),
        ],
      ),
      actions: [
        if (_reloadingAll)
          _reloadProgress('Reloading all mailboxes')
        else
          IconButton(
            tooltip: 'Reload all mailboxes',
            onPressed:
                _workspaceLoading ||
                    _writingTransactions ||
                    _captureProgress != null ||
                    _accounts.isEmpty
                ? null
                : _reloadAllMailboxes,
            icon: const Icon(Icons.refresh),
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

  Widget _captureStatus(CaptureProgress progress) {
    final total = progress.total;
    final cancelling = _captureCancellation?.isCancelled ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(
          value: total == null
              ? null
              : total == 0
              ? 1
              : progress.processed / total,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    // Announces each stage and the total, not every count.
                    liveRegion: total == null || progress.processed == 0,
                    child: Text(
                      total == null
                          ? progress.stage
                          : 'Processed ${progress.processed} of $total emails',
                    ),
                  ),
                  if (total != null) Text('Saved ${progress.saved}'),
                ],
              ),
            ),
            TextButton(
              onPressed: cancelling ? null : _cancelCapture,
              child: Text(cancelling ? 'Cancelling…' : 'Cancel'),
            ),
          ],
        ),
        Text(
          'Mailbox actions are unavailable until the scan finishes.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  Widget _inboxView() => SafeArea(
    top: false,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _inboxHeader(),
        Expanded(child: _inboxMessages()),
      ],
    ),
  );

  Widget _addMailboxButton() => FilledButton.tonalIcon(
    onPressed: _mailboxesBusy || _editingMailbox ? null : _addMailbox,
    icon: const Icon(Icons.add, size: 19),
    label: const Text('Add mailbox'),
  );

  Widget _inboxHeader() {
    final textTheme = Theme.of(context).textTheme;
    final account = _account;
    final hasMailbox = account != null;
    final searchDates = _search.dates;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasMailbox) ...[
            if (_reconnectIds.contains(_account!.id))
              _reconnectBanner(_account!),
            Row(
              children: [
                Expanded(
                  child: DropdownMenu<String>(
                    key: ValueKey(_account?.id),
                    leadingIcon: const Icon(Icons.mail_outline),
                    initialSelection: _account?.id,
                    expandedInsets: EdgeInsets.zero,
                    inputDecorationTheme: const InputDecorationThemeData(
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(999)),
                      ),
                    ),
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
                          label: account.label,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Disconnect mailbox',
                  onPressed: _canEditMailbox(account)
                      ? () => _disconnectMailbox(account)
                      : null,
                  icon: const Icon(Icons.link_off),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          Row(
            children: [
              if (hasMailbox) ...[
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      onPressed: _loading || _opening ? null : _editInboxSearch,
                      icon: const Icon(Icons.search),
                      label: const Text('Search emails'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: _addMailboxButton(),
                ),
              ),
            ],
          ),
          if (hasMailbox && !_search.isEmpty)
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    [
                      if (_search.sender.isNotEmpty) _search.sender,
                      if (_search.subject.isNotEmpty) '“${_search.subject}”',
                      if (searchDates != null)
                        formatInboxDateRange(context, searchDates),
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      onPressed: _loading || _opening
                          ? null
                          : () => _applyInboxSearch(const InboxSearch()),
                      child: const Text('Clear search'),
                    ),
                  ),
                ),
              ],
            ),
          if (_loading && hasMailbox)
            Semantics(
              liveRegion: true,
              child: Text(
                _search.isEmpty ? 'Loading inbox…' : 'Searching emails…',
              ),
            ),
          if (_connectProgress case final status?)
            _ConnectionProgress(status)
          else if (_loading || _opening)
            const LinearProgressIndicator(),
        ],
      ),
    );
  }

  Widget _inboxMessages() {
    final textTheme = Theme.of(context).textTheme;
    final hasMailbox = _account != null;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      children: [
        if (!_loading && !hasMailbox)
          const _Empty(
            icon: Icons.mail_outline,
            title: 'Connect a mailbox',
            description: 'Connect Gmail, Outlook, or an IMAP mailbox.',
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
                    Text(
                      formatInboxDate(
                        context,
                        _account?.provider == MailboxProvider.gmail
                            ? header.receivedAt ?? header.date
                            : header.date,
                      ),
                    ),
                  ],
                ),
                trailing: Icon(
                  Icons.chevron_right,
                  color: Theme.of(context).colorScheme.primary,
                ),
                enabled: !_opening && !_loading,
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

  void _logEmailRuleSearch(String _) =>
      AppLog.debug('email_rules.search_changed', {
        'searchActive': _emailRuleQuery.isNotEmpty,
        'results': _listedEmailRules.length,
      });

  Widget _emailRulesView({required VoidCallback onScan}) => LayoutBuilder(
    builder: (context, constraints) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Lets the header scroll when a keyboard leaves too little height.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: constraints.maxHeight),
          child: SingleChildScrollView(
            primary: false,
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
            child: _emailRulesHeader(onScan: onScan),
          ),
        ),
        Expanded(child: _emailRulesList(_listedEmailRules)),
      ],
    ),
  );

  Widget _emailRulesHeader({required VoidCallback onScan}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SearchField(
        controller: _emailRuleSearch,
        hintText: 'Search by name',
        clearTooltip: 'Clear email rule search',
        onChanged: _logEmailRuleSearch,
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            onPressed: _mailboxesBusy ? null : _showInbox,
            icon: const Icon(Icons.add),
            label: const Text('Create & test rules'),
          ),
          FilledButton.tonalIcon(
            onPressed:
                _mailboxesBusy ||
                    _editingMailbox ||
                    _accounts.isEmpty ||
                    _rules.isEmpty
                ? null
                : onScan,
            icon: const Icon(Icons.manage_search),
            label: const Text('Scan mailbox'),
          ),
        ],
      ),
      if (_captureProgress case final progress?)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _captureStatus(progress),
        ),
      if (_accounts.isEmpty && _rules.isNotEmpty)
        const Padding(
          padding: EdgeInsets.only(top: 12),
          child: Text('Connect a mailbox to scan it.'),
        ),
    ],
  );

  Widget _emailRulesList(List<MailRule> listed) => ListView(
    // Start at the top whenever the search changes.
    key: ValueKey(_emailRuleQuery),
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
    children: [
      if (_rules.isEmpty)
        const _Empty(
          icon: Icons.rule_folder_outlined,
          title: 'No rules yet',
          description: 'Choose a sample email to create your first rule.',
        )
      else if (listed.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 36),
          child: Semantics(
            liveRegion: true,
            child: const Text(
              'No email rules match your search.',
              textAlign: TextAlign.center,
            ),
          ),
        )
      else
        _panel([
          for (final rule in listed)
            ListTile(
              leading: const Icon(Icons.rule),
              title: Text(rule.name),
              subtitle: Text(rule.sender),
              onTap: () => _openRuleEditor(rule),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Edit ${rule.name}',
                    onPressed: () => _openRuleEditor(rule),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                  IconButton(
                    tooltip: 'Delete ${rule.name}',
                    onPressed: () => _removeRule(rule),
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

class _ScanMailboxDialog extends StatefulWidget {
  const _ScanMailboxDialog({
    required this.accounts,
    required this.initialAccount,
  });

  final List<MailboxAccount> accounts;
  final MailboxAccount initialAccount;

  @override
  State<_ScanMailboxDialog> createState() => _ScanMailboxDialogState();
}

class _ScanMailboxDialogState extends State<_ScanMailboxDialog> {
  late MailboxAccount _account = widget.initialAccount;
  late final _today = DateUtils.dateOnly(DateTime.now());
  late var _range = DateTimeRange(
    start: DateTime(_today.year, _today.month),
    end: _today,
  );

  Future<void> _chooseDates() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(1),
      lastDate: _today,
      initialDateRange: _range,
      helpText: 'Email date range',
      saveText: 'Apply',
      confirmText: 'Apply',
      selectableDayPredicate: isEmailDateSelectable,
    );
    if (range == null || !mounted) return;
    AppLog.debug('capture.date_range_selected', {
      'valid': emailDateRangeError(range) == null,
    });
    setState(() => _range = range);
  }

  @override
  Widget build(BuildContext context) {
    final dates = MaterialLocalizations.of(context);
    final rangeError = emailDateRangeError(_range);
    return AlertDialog(
      title: const Text('Scan mailbox'),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownMenu<MailboxAccount>(
              leadingIcon: const Icon(Icons.mail_outline),
              initialSelection: widget.initialAccount,
              expandedInsets: EdgeInsets.zero,
              label: const Text('Mailbox'),
              selectOnly: true,
              onSelected: (account) {
                if (account != null) _account = account;
              },
              dropdownMenuEntries: [
                for (final account in widget.accounts)
                  DropdownMenuEntry(value: account, label: account.label),
              ],
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _chooseDates,
              icon: const Icon(Icons.date_range_outlined),
              label: const Text('Email date range'),
            ),
            Text(
              '${dates.formatMediumDate(_range.start)} – '
              '${dates.formatMediumDate(_range.end)}',
            ),
            if (rangeError != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  rangeError,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: rangeError == null
              ? () =>
                    Navigator.of(context)
                        .pop((account: _account, range: _range))
              : null,
          child: const Text('Scan'),
        ),
      ],
    );
  }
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

class _ConnectionProgress extends StatelessWidget {
  const _ConnectionProgress(this.status);

  final String status;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const LinearProgressIndicator(),
      const SizedBox(height: 8),
      Semantics(
        liveRegion: true,
        child: Text(status, style: Theme.of(context).textTheme.bodyMedium),
      ),
    ],
  );
}

class _AddMailboxDialog extends StatefulWidget {
  const _AddMailboxDialog({
    required this.existing,
    required this.onConnect,
    this.reconnect,
  });

  final MailboxAccount? reconnect;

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
  // Work accounts use outlook.office365.com and can still connect with IMAP.
  static final _outlookHost = RegExp(r'(^|\.)(outlook|hotmail|live)\.com$');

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
    final host = widget.reconnect?.host ?? _host.text.trim().toLowerCase();
    final port = widget.reconnect?.port ?? int.parse(_port.text.trim());
    final username = widget.reconnect?.username ?? _username.text.trim();
    final id = sha256
        .convert(utf8.encode('imap\n$host\n$port\n$username'))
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
      final account =
          widget.reconnect ??
          MailboxAccount.imap(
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
          Text(
            widget.reconnect == null ? 'Add IMAP mailbox' : 'Reconnect mailbox',
          ),
          if (_progress case final status?) ...[
            const SizedBox(height: 12),
            _ConnectionProgress(status),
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
              if (widget.reconnect case final account?) Text(account.label),
              if (widget.reconnect == null) ...[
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
                  validator: (value) {
                    final host = value?.trim().toLowerCase() ?? '';
                    if ({
                      'imap.gmail.com',
                      'imap.googlemail.com',
                    }.contains(host)) {
                      return 'Choose Gmail to connect a Google mailbox.';
                    }
                    if (_outlookHost.hasMatch(host)) {
                      return 'Choose Outlook to connect a personal Microsoft mailbox.';
                    }
                    return RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9.-]*$').hasMatch(host)
                        ? null
                        : 'Enter a server hostname.';
                  },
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
              ],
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
          child: Text(
            _connecting
                ? 'Connecting…'
                : widget.reconnect == null
                ? 'Connect'
                : 'Reconnect',
          ),
        ),
      ],
    ),
  );
}

Widget _mailboxIcon(MailboxProvider provider, double size) =>
    switch (provider) {
      MailboxProvider.gmail => Image.asset(
        'assets/gmail.png',
        width: size,
        height: size,
      ),
      MailboxProvider.outlook => Icon(Icons.mail, size: size),
      MailboxProvider.imap => Icon(Icons.mail_outline, size: size),
    };

bool _syncsInboxInForeground(MailboxProvider? provider) =>
    provider == MailboxProvider.gmail || provider == MailboxProvider.outlook;

String _errorMessage(Object error) => switch (error) {
  ImapException() => error.message,
  GmailException() => error.message,
  OutlookException() => error.message,
  GmailAuthException() ||
  OutlookAuthException() ||
  MailboxMessageTooLarge() => error.toString(),
  MailboxReconnectRequired() => error.message,
  FormatException() => error.message,
  _ => 'Something went wrong. Please try again.',
};
