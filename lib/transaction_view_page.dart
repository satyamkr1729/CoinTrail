import 'package:material_ui/material_ui.dart';

import 'category_icon.dart';
import 'original_email.dart';
import 'payment_mode_field.dart';
import 'transaction_category.dart';
import 'transaction_details_page.dart';
import 'transactions_view.dart';
import 'workspace.dart';

class TransactionViewPage extends StatefulWidget {
  const TransactionViewPage({
    required this.transaction,
    required this.readEmailBody,
    required this.onChangeCategory,
    required this.onSave,
    required this.onDelete,
    super.key,
  });

  final SavedTransaction transaction;
  final Future<String?> Function()? readEmailBody;
  final Future<bool> Function(
    SavedTransaction transaction,
    TransactionCategory category,
  )
  onChangeCategory;
  final Future<bool> Function(
    SavedTransaction original,
    SavedTransaction updated,
  )
  onSave;
  final Future<bool> Function(SavedTransaction transaction) onDelete;

  @override
  State<TransactionViewPage> createState() => _TransactionViewPageState();
}

class _TransactionViewPageState extends State<TransactionViewPage> {
  late var _transaction = widget.transaction;
  bool _savingCategory = false;

  Future<void> _changeCategory(TransactionCategory? category) async {
    if (category == null || category == _transaction.category) return;
    setState(() => _savingCategory = true);
    final saved = await widget.onChangeCategory(_transaction, category);
    if (!mounted) return;
    setState(() {
      _savingCategory = false;
      if (saved) _transaction = _transaction.copyWith(category: category);
    });
  }

  Future<void> _edit() async {
    var deleted = false;
    final original = _transaction;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => TransactionDetailsPage(
          transaction: original,
          readEmailBody: widget.readEmailBody,
          onSave: (updated) async {
            final saved = await widget.onSave(original, updated);
            if (saved && mounted) setState(() => _transaction = updated);
            return saved;
          },
          onDelete: () async => deleted = await widget.onDelete(original),
        ),
      ),
    );
    if (deleted && mounted) Navigator.pop(context);
  }

  Widget _card({
    required Widget icon,
    required String label,
    required Widget value,
  }) => Card(
    color: Theme.of(context).colorScheme.surfaceContainer,
    margin: const EdgeInsets.only(bottom: 8),
    elevation: 0,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    child: ListTile(
      leading: icon,
      title: Text(label, style: Theme.of(context).textTheme.labelMedium),
      subtitle: DefaultTextStyle.merge(
        style: Theme.of(context).textTheme.bodyLarge,
        child: value,
      ),
    ),
  );

  Widget _categoryDropdown() {
    final categories = TransactionCategory.forDirection(_transaction.direction);
    return DropdownButtonHideUnderline(
      child: DropdownButton<TransactionCategory>(
        value: _transaction.category,
        isExpanded: true,
        itemHeight: null,
        icon: _savingCategory
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: 'Saving category',
                ),
              )
            : null,
        items: [
          for (final category in categories)
            DropdownMenuItem(value: category, child: CategoryLabel(category)),
        ],
        selectedItemBuilder: (_) => [
          for (final category in categories)
            Container(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              alignment: AlignmentDirectional.centerStart,
              child: Text(category.label),
            ),
        ],
        onChanged: _savingCategory ? null : _changeCategory,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final transaction = _transaction;
    final values = transaction.values;
    final instrument = values.instrument?.trim() ?? '';
    final description = transaction.description.trim();
    final date = transaction.date.toLocal();
    final time = TimeOfDay.fromDateTime(date);

    return Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(
            tooltip: 'Edit transaction',
            onPressed: _savingCategory ? null : _edit,
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              children: [
                Center(
                  child: CircleAvatar(
                    radius: 40,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                    child: CategoryIcon(transaction.category, size: 40),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  values.merchantDisplayName,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      values.amount,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        color: directionColor(context, transaction.direction),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                _card(
                  icon: CategoryIcon(transaction.category, size: 24),
                  label: 'Category',
                  value: _categoryDropdown(),
                ),
                _card(
                  icon: const Icon(Icons.swap_vert_rounded),
                  label: 'Direction',
                  value: Text(transaction.direction.label),
                ),
                _card(
                  icon: Icon(paymentModeIcon(transaction.paymentMode)),
                  label: 'Payment mode',
                  value: Text(transaction.paymentMode.label),
                ),
                if (instrument.isNotEmpty)
                  _card(
                    icon: const Icon(Icons.credit_card_outlined),
                    label: 'Payment instrument',
                    value: Text(instrument),
                  ),
                _card(
                  icon: const Icon(Icons.notes_rounded),
                  label: 'Description',
                  value: description.isEmpty
                      ? Text(
                          'No description',
                          style: TextStyle(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      : Text(description),
                ),
                _card(
                  icon: const Icon(Icons.calendar_today_outlined),
                  label: 'Date and time',
                  value: SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 12,
                      children: [
                        Text(localizations.formatShortDate(date)),
                        Text(
                          '${time.hourOfPeriod}:'
                          '${time.minute.toString().padLeft(2, '0')} '
                          '${time.period == DayPeriod.am ? 'AM' : 'PM'}',
                        ),
                      ],
                    ),
                  ),
                ),
                if (widget.readEmailBody case final readEmailBody?) ...[
                  const SizedBox(height: 20),
                  OriginalEmail(
                    transaction: transaction,
                    readBody: readEmailBody,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
