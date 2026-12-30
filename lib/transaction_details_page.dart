import 'package:material_ui/material_ui.dart';

import 'app_log.dart';
import 'category_icon.dart';
import 'payment_mode.dart';
import 'payment_mode_field.dart';
import 'rules.dart';
import 'transaction_category.dart';
import 'workspace.dart';

class TransactionDetailsPage extends StatefulWidget {
  const TransactionDetailsPage({
    super.key,
    required this.transaction,
    required this.readEmailBody,
    required this.onSave,
    required Future<bool> Function() this.onDelete,
  });

  const TransactionDetailsPage.add({
    super.key,
    required this.transaction,
    required this.onSave,
  }) : readEmailBody = null,
       onDelete = null;

  final SavedTransaction transaction;
  final Future<String?> Function()? readEmailBody;
  final Future<bool> Function(SavedTransaction) onSave;
  final Future<bool> Function()? onDelete;

  @override
  State<TransactionDetailsPage> createState() => _TransactionDetailsPageState();
}

class _TransactionDetailsPageState extends State<TransactionDetailsPage> {
  static const _merchantRequired = 'Enter a merchant.';
  static const _amountInvalid = 'Enter an amount such as 1,250.50.';
  static const _categoryRequired = 'Choose a category.';

  final _form = GlobalKey<FormState>();
  late final TextEditingController _description;
  late final TextEditingController _merchant;
  late final TextEditingController _amount;
  late final TextEditingController _instrument;
  Future<String?>? _emailBody;
  late DateTime _date;
  late PaymentMode _paymentMode;
  late TransactionDirection _direction;
  TransactionCategory? _category;
  bool _working = false;
  bool _confirmingDiscard = false;
  bool _saveFailed = false;
  bool _showOriginalEmail = false;

  SavedTransaction get _original => widget.transaction;
  bool get _adding => widget.onDelete == null;
  bool get _hasUnavailableMerchant =>
      !_adding && _original.values.merchant == RuleValues.unavailableMerchant;

  String _merchantValue(String input) {
    final merchant = input.trim();
    return merchant.isEmpty && _hasUnavailableMerchant
        ? RuleValues.unavailableMerchant
        : merchant;
  }

  bool get _dirty =>
      _description.text.trim() != _original.description ||
      _merchantValue(_merchant.text) != _original.values.merchant ||
      (_adding
          ? _amount.text.trim().isNotEmpty
          : parseAmountMinor(_amount.text) != _original.values.amountMinor) ||
      _instrument.text.trim() != (_original.values.instrument ?? '') ||
      !_date.isAtSameMomentAs(_original.date) ||
      _paymentMode != _original.paymentMode ||
      _direction != _original.direction ||
      _category != (_adding ? null : _original.category);

  @override
  void initState() {
    super.initState();
    _description = TextEditingController(text: _original.description);
    _merchant = TextEditingController(
      text: _hasUnavailableMerchant ? '' : _original.values.merchant,
    );
    _amount = TextEditingController(
      text: _adding ? '' : _original.values.amount,
    );
    _instrument = TextEditingController(text: _original.values.instrument);
    _date = _original.date;
    _paymentMode = _original.paymentMode;
    _direction = _original.direction;
    _category = _adding ? null : _original.category;
  }

  @override
  void dispose() {
    _description.dispose();
    _merchant.dispose();
    _amount.dispose();
    _instrument.dispose();
    super.dispose();
  }

  Future<void> _requestClose() async {
    if (_working || _confirmingDiscard) return;
    if (_dirty) {
      _confirmingDiscard = true;
      final discard = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Discard changes?'),
          content: Text(
            _adding
                ? 'Your new transaction will be lost.'
                : 'Your transaction edits will be lost.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Keep editing'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Discard'),
            ),
          ],
        ),
      );
      _confirmingDiscard = false;
      if (discard != true || !mounted) return;
      AppLog.info(
        _adding ? 'transaction.add_discarded' : 'transaction.edit_discarded',
      );
    }
    Navigator.pop(context);
  }

  Future<void> _pickDate() async {
    FocusScope.of(context).unfocus();
    final current = _date.toLocal();
    final initial = DateUtils.dateOnly(current);
    final first = DateTime(1);
    final last = DateTime(9999, 12, 31);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: initial.isBefore(first) ? initial : first,
      lastDate: initial.isAfter(last) ? initial : last,
    );
    if (picked == null || picked == initial || !mounted) return;
    setState(() {
      _date = DateTime(
        picked.year,
        picked.month,
        picked.day,
        current.hour,
        current.minute,
        current.second,
        current.millisecond,
        current.microsecond,
      );
    });
  }

  Future<void> _pickTime() async {
    FocusScope.of(context).unfocus();
    final current = _date.toLocal();
    final initial = TimeOfDay.fromDateTime(current);
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null || picked == initial || !mounted) return;
    setState(() {
      _date = DateTime(
        current.year,
        current.month,
        current.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  Future<void> _save() async {
    if (_working) return;
    final formValid = _form.currentState!.validate();
    final merchant = _merchantValue(_merchant.text);
    final amountMinor = parseAmountMinor(_amount.text);
    final category = _category;
    if (!formValid ||
        merchant.isEmpty ||
        amountMinor == null ||
        category == null) {
      AppLog.debug(
        _adding
            ? 'transaction.add_validation_failed'
            : 'transaction.edit_validation_failed',
        {
          'categoryMissing': category == null,
          'merchantMissing': merchant.isEmpty,
          'merchantUnavailable': merchant == RuleValues.unavailableMerchant,
        },
      );
      // Fields outside the list's viewport may not have been validated by the form.
      if (formValid) {
        final message = merchant.isEmpty
            ? _merchantRequired
            : amountMinor == null
            ? _amountInvalid
            : _categoryRequired;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
      return;
    }
    FocusScope.of(context).unfocus();
    final instrument = _instrument.text.trim();
    final updated = _original.copyWith(
      description: _description.text.trim(),
      values: RuleValues(
        amountMinor: amountMinor,
        merchant: merchant,
        instrument: instrument.isEmpty ? null : instrument,
      ),
      date: _date,
      paymentMode: _paymentMode,
      direction: _direction,
      category: category,
    );
    setState(() {
      _working = true;
      _saveFailed = false;
    });
    final saved = await widget.onSave(updated);
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, _adding ? updated : null);
    } else {
      setState(() {
        _working = false;
        _saveFailed = true;
      });
    }
  }

  Future<void> _delete(Future<bool> Function() onDelete) async {
    if (_working) return;
    FocusScope.of(context).unfocus();
    setState(() => _working = true);
    final deleted = await onDelete();
    if (!mounted) return;
    if (deleted) {
      Navigator.pop(context);
    } else {
      setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const emailLabelStyle = TextStyle(fontWeight: FontWeight.w600);
    final emailValueStyle = TextStyle(
      color: theme.colorScheme.onSurfaceVariant,
    );
    const emailShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(14)),
    );
    final emailSurface = theme.colorScheme.surfaceContainer;
    final categories = TransactionCategory.forDirection(_direction);
    final localizations = MaterialLocalizations.of(context);
    final date = _date.toLocal();
    final time = localizations.formatTimeOfDay(
      TimeOfDay.fromDateTime(date),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );

    return PopScope(
      canPop: !_working && !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestClose();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: _requestClose),
          title: Text(_adding ? 'Add transaction' : 'Transaction details'),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Form(
              key: _form,
              onChanged: () => setState(() => _saveFailed = false),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                children: [
                  TextFormField(
                    controller: _merchant,
                    enabled: !_working,
                    decoration: InputDecoration(
                      labelText: 'Merchant',
                      hintText: _hasUnavailableMerchant
                          ? RuleValues.unavailableMerchantDisplayName
                          : null,
                      floatingLabelBehavior: _hasUnavailableMerchant
                          ? FloatingLabelBehavior.always
                          : null,
                      prefixIcon: const Icon(Icons.storefront_outlined),
                    ),
                    validator: (value) => _merchantValue(value ?? '').isEmpty
                        ? _merchantRequired
                        : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _amount,
                    enabled: !_working,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Amount',
                      prefixIcon: Icon(Icons.payments_outlined),
                    ),
                    validator: (value) => parseAmountMinor(value ?? '') == null
                        ? _amountInvalid
                        : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _instrument,
                    enabled: !_working,
                    decoration: const InputDecoration(
                      labelText: 'Payment instrument (optional)',
                      prefixIcon: Icon(Icons.credit_card_outlined),
                    ),
                  ),
                  const SizedBox(height: 16),
                  PaymentModeField(
                    mode: _paymentMode,
                    onChanged: _working
                        ? null
                        : (mode) {
                            if (mode != null) {
                              setState(() => _paymentMode = mode);
                            }
                          },
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<TransactionDirection>(
                    initialValue: _direction,
                    decoration: const InputDecoration(
                      labelText: 'Direction',
                      prefixIcon: Icon(Icons.swap_vert_rounded),
                    ),
                    items: [
                      for (final direction in TransactionDirection.values)
                        DropdownMenuItem(
                          value: direction,
                          child: Text(direction.label),
                        ),
                    ],
                    onChanged: _working
                        ? null
                        : (direction) {
                            if (direction == null || direction == _direction) {
                              return;
                            }
                            setState(() {
                              _direction = direction;
                              _category = null;
                            });
                          },
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<TransactionCategory>(
                    key: ValueKey(_direction),
                    initialValue: _category,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: 'Category',
                      prefixIcon: switch (_category) {
                        final category? => CategoryIcon(category, size: 24),
                        null => const Icon(Icons.category_outlined),
                      },
                    ),
                    items: [
                      for (final category in categories)
                        DropdownMenuItem(
                          value: category,
                          child: CategoryLabel(category),
                        ),
                    ],
                    selectedItemBuilder: (_) => [
                      for (final category in categories)
                        Text(category.label, overflow: TextOverflow.ellipsis),
                    ],
                    autovalidateMode: AutovalidateMode.onUserInteraction,
                    validator: (category) =>
                        category == null ? _categoryRequired : null,
                    onChanged: _working
                        ? null
                        : (category) {
                            setState(() => _category = category);
                          },
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _description,
                    enabled: !_working,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(
                      labelText: 'Description (optional)',
                      prefixIcon: Icon(Icons.notes_rounded),
                    ),
                  ),
                  const SizedBox(height: 16),
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    leading: const Icon(Icons.calendar_today_outlined),
                    title: const Text('Transaction date'),
                    subtitle: Text(localizations.formatFullDate(date)),
                    onTap: _working ? null : _pickDate,
                  ),
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    leading: const Icon(Icons.schedule_outlined),
                    title: const Text('Transaction time'),
                    subtitle: Text(time),
                    onTap: _working ? null : _pickTime,
                  ),
                  if (widget.readEmailBody case final readEmailBody?) ...[
                    const SizedBox(height: 20),
                    ExpansionTile(
                      title: const Text('Original Email'),
                      backgroundColor: emailSurface,
                      collapsedBackgroundColor: emailSurface,
                      shape: emailShape,
                      collapsedShape: emailShape,
                      clipBehavior: Clip.antiAlias,
                      tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                      initiallyExpanded: _showOriginalEmail,
                      onExpansionChanged: (expanded) =>
                          _showOriginalEmail = expanded,
                      children: [
                        SelectableText.rich(
                          TextSpan(
                            children: [
                              const TextSpan(
                                text: 'Sender: ',
                                style: emailLabelStyle,
                              ),
                              TextSpan(
                                text: _original.sender.isEmpty
                                    ? 'Unknown sender'
                                    : _original.sender,
                                style: emailValueStyle,
                              ),
                            ],
                          ),
                        ),
                        SelectableText.rich(
                          TextSpan(
                            children: [
                              const TextSpan(
                                text: 'Subject: ',
                                style: emailLabelStyle,
                              ),
                              TextSpan(
                                text: _original.subject.isEmpty
                                    ? '(No subject)'
                                    : _original.subject,
                                style: emailValueStyle,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        const SelectableText(
                          'Message Body:',
                          style: emailLabelStyle,
                        ),
                        const SizedBox(height: 16),
                        _OriginalEmailBody(
                          load: () => _emailBody ??= Future<String?>.sync(
                            readEmailBody,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_saveFailed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        'The transaction could not be saved. Try again.',
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ),
                Wrap(
                  alignment: _adding
                      ? WrapAlignment.end
                      : WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (widget.onDelete case final onDelete?)
                      TextButton.icon(
                        onPressed: _working ? null : () => _delete(onDelete),
                        style: TextButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Delete transaction'),
                      ),
                    FilledButton(
                      onPressed: _working ? null : _save,
                      child: const Text('Save'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OriginalEmailBody extends StatefulWidget {
  const _OriginalEmailBody({required this.load});

  final Future<String?> Function() load;

  @override
  State<_OriginalEmailBody> createState() => _OriginalEmailBodyState();
}

class _OriginalEmailBodyState extends State<_OriginalEmailBody> {
  late final Future<String?> _body;

  @override
  void initState() {
    super.initState();
    _body = widget.load();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _body,
    builder: (context, state) {
      if (state.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator(
          semanticsLabel: 'Loading email body',
        );
      }
      if (state.hasError) {
        return const Text('Email body could not be loaded.');
      }
      final body = state.data;
      if (body == null) {
        return const Text('Email body unavailable.');
      }
      if (body.trim().isEmpty) {
        return const Text('This message has no readable text.');
      }
      return SelectableText(
        body,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    },
  );
}
