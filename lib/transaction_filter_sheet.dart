import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'payment_mode.dart';
import 'transaction_category.dart';
import 'transaction_filter_options.dart';

/// With [requireFilters], at least one filter must be chosen to apply, and
/// clearing only resets the choices in the open sheet.
Future<void> showTransactionFilterSheet(
  BuildContext context, {
  required TransactionFilterOptions initial,
  required Future<bool> Function(TransactionFilterOptions) onApply,
  bool requireFilters = false,
}) {
  AppLog.debug('transactions.filter_sheet_opened', {
    'active': initial.isActive,
  });
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    builder: (_) => _TransactionFilterSheet(
      initial: initial,
      onApply: onApply,
      requireFilters: requireFilters,
    ),
  );
}

class _TransactionFilterSheet extends StatefulWidget {
  const _TransactionFilterSheet({
    required this.initial,
    required this.onApply,
    required this.requireFilters,
  });

  final TransactionFilterOptions initial;
  final Future<bool> Function(TransactionFilterOptions) onApply;
  final bool requireFilters;

  @override
  State<_TransactionFilterSheet> createState() =>
      _TransactionFilterSheetState();
}

class _TransactionFilterSheetState extends State<_TransactionFilterSheet> {
  final _scroll = ScrollController();
  late TransactionDirection? _direction = widget.initial.direction;
  late Set<TransactionCategory>? _categories = widget.initial.categories;
  late Set<PaymentMode>? _paymentModes = widget.initial.paymentModes;
  bool _applying = false;
  String? _error;

  bool get _hasFilters =>
      _direction != null || _categories != null || _paymentModes != null;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _edit(VoidCallback change) {
    setState(() {
      change();
      _error = null;
    });
  }

  void _clear() {
    AppLog.debug('transactions.filter_reset_requested', {
      'hadAppliedFilters': widget.initial.isActive,
    });
    if (widget.requireFilters) {
      _edit(() {
        _direction = null;
        _categories = null;
        _paymentModes = null;
      });
    } else {
      _commit(const TransactionFilterOptions());
    }
  }

  void _togglePaymentMode(PaymentMode mode, bool selected) {
    final modes = {...?_paymentModes};
    if (selected) {
      modes.add(mode);
    } else {
      modes.remove(mode);
    }
    _edit(() {
      _paymentModes = modes.isEmpty ? null : modes;
    });
  }

  Future<void> _pickCategories() async {
    final initial = _categories ?? TransactionCategory.values.toSet();
    AppLog.debug('transactions.filter_category_picker_opened', {
      'selected': initial.length,
    });
    final selected = await showModalBottomSheet<Set<TransactionCategory>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _CategoryPicker(initial: initial),
    );
    if (!mounted || selected == null) return;
    _edit(() => _categories = selected);
  }

  Future<void> _apply() => _commit(
    TransactionFilterOptions.selected(
      direction: _direction,
      categories: _categories,
      paymentModes: _paymentModes,
    ),
  );

  Future<void> _commit(TransactionFilterOptions options) async {
    if (_applying) return;
    setState(() {
      _applying = true;
      _error = null;
    });
    final bool applied;
    try {
      applied = await widget.onApply(options);
    } catch (error, stack) {
      AppLog.error('transactions.filter_sheet_apply_failed', error, stack, {
        'active': options.isActive,
      });
      _showApplyError();
      return;
    }
    if (!mounted) return;
    if (applied) {
      Navigator.of(context).pop();
    } else {
      _showApplyError();
    }
  }

  void _showApplyError() {
    if (!mounted) return;
    setState(() {
      _applying = false;
      _error = 'Couldn’t apply filters. Try again.';
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return PopScope(
      canPop: !_applying,
      child: SafeArea(
        top: false,
        child: Stack(
          alignment: Alignment.bottomCenter,
          children: [
            SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    header: true,
                    child: Text('Filters', style: theme.textTheme.titleLarge),
                  ),
                  if (_error case final error?)
                    Semantics(
                      liveRegion: true,
                      child: Text(error, style: TextStyle(color: colors.error)),
                    ),
                  _section('Direction', [
                    for (final direction in [
                      null,
                      TransactionDirection.credit,
                      TransactionDirection.debit,
                    ])
                      _choice(
                        direction?.label ?? 'All',
                        selected: direction == _direction,
                        onTap: () => _edit(() => _direction = direction),
                      ),
                  ]),
                  _section('Category', [
                    _choice(
                      'All Categories',
                      selected: _categories == null,
                      onTap: () => _edit(() => _categories = null),
                    ),
                    _choice(
                      'Specific Categories',
                      selected: _categories != null,
                      onTap: _pickCategories,
                    ),
                  ]),
                  _section('Payment mode', [
                    _choice(
                      'All',
                      selected: _paymentModes == null,
                      onTap: () => _edit(() => _paymentModes = null),
                    ),
                    for (final mode in PaymentMode.values)
                      FilterChip(
                        label: Text(mode.label),
                        shape: const StadiumBorder(),
                        selected: _paymentModes?.contains(mode) ?? false,
                        selectedColor: colors.primaryContainer,
                        checkmarkColor: colors.onPrimaryContainer,
                        onSelected: _applying
                            ? null
                            : (selected) => _togglePaymentMode(mode, selected),
                      ),
                  ]),
                ],
              ),
            ),
            Positioned(
              bottom: 16,
              child: Material(
                color: colors.surfaceContainerHigh,
                elevation: 6,
                shape: const StadiumBorder(),
                child: Padding(
                  padding: const EdgeInsets.all(6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Clear filters',
                        style: _actionStyle,
                        onPressed: !_applying && _hasFilters ? _clear : null,
                        icon: const Icon(Icons.filter_alt_off_outlined),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filled(
                        tooltip: 'Apply filters',
                        style: _actionStyle,
                        onPressed:
                            _applying || widget.requireFilters && !_hasFilters
                            ? null
                            : _apply,
                        icon: const Icon(Icons.check),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static final _actionStyle = IconButton.styleFrom(
    minimumSize: const Size.square(48),
    visualDensity: VisualDensity.standard,
  );

  Widget _section(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleSmall),
        ),
        const SizedBox(height: 4),
        Wrap(spacing: 8, children: children),
      ],
    ),
  );

  Widget _choice(
    String label, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    final colors = Theme.of(context).colorScheme;
    return ChoiceChip(
      label: Text(label),
      shape: const StadiumBorder(),
      selected: selected,
      selectedColor: colors.primaryContainer,
      checkmarkColor: colors.onPrimaryContainer,
      onSelected: _applying ? null : (_) => onTap(),
    );
  }
}

class _CategoryPicker extends StatefulWidget {
  const _CategoryPicker({required this.initial});

  final Set<TransactionCategory> initial;

  @override
  State<_CategoryPicker> createState() => _CategoryPickerState();
}

class _CategoryPickerState extends State<_CategoryPicker> {
  late final _selected = {...widget.initial};

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    'Specific Categories',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Reset categories',
                onPressed: _selected.isEmpty
                    ? null
                    : () {
                        AppLog.debug(
                          'transactions.filter_category_picker_reset',
                        );
                        setState(_selected.clear);
                      },
                icon: const Icon(Icons.restart_alt),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: TransactionCategory.values.length,
            itemBuilder: (context, index) {
              final category = TransactionCategory.values[index];
              return CheckboxListTile(
                title: Text(category.label),
                value: _selected.contains(category),
                onChanged: (value) => setState(() {
                  if (value == true) {
                    _selected.add(category);
                  } else {
                    _selected.remove(category);
                  }
                }),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: FilledButton(
            onPressed: _selected.isEmpty
                ? null
                : () => Navigator.pop<Set<TransactionCategory>>(
                    context,
                    _selected,
                  ),
            child: const Text('Done'),
          ),
        ),
      ],
    ),
  );
}
