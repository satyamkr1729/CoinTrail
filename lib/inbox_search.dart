import 'package:material_ui/material_ui.dart';

import 'app_log.dart';

const maxEmailDateRangeDays = 31;

@immutable
class InboxSearch {
  const InboxSearch({this.sender = '', this.subject = '', this.dates});

  final String sender;
  final String subject;
  final DateTimeRange? dates;

  bool get isEmpty => sender.isEmpty && subject.isEmpty && dates == null;
}

String formatInboxDate(BuildContext context, DateTime? date, {DateTime? now}) {
  final localDate = date?.toLocal();
  if (localDate == null) return 'Date unavailable';
  final localizations = MaterialLocalizations.of(context);
  final monthDay = localizations.formatShortMonthDay(localDate);
  return localDate.year == (now ?? DateTime.now()).year
      ? monthDay
      : '$monthDay, ${localizations.formatYear(localDate)}';
}

String formatInboxDateRange(BuildContext context, DateTimeRange dates) {
  final localizations = MaterialLocalizations.of(context);
  final start = localizations.formatShortDate(dates.start);
  return DateUtils.isSameDay(dates.start, dates.end)
      ? start
      : '$start – ${localizations.formatShortDate(dates.end)}';
}

/// Limits the end date once a start is picked. Typed dates skip this check so
/// the dialogs can explain the limit with [emailDateRangeError].
bool isEmailDateSelectable(DateTime day, DateTime? start, DateTime? end) =>
    start == null || end != null || _isWithinMaxRange(start, day);

String? emailDateRangeError(DateTimeRange? dates) =>
    dates == null || _isWithinMaxRange(dates.start, dates.end)
    ? null
    : 'Choose a range of $maxEmailDateRangeDays days or less.';

bool _isWithinMaxRange(DateTime start, DateTime end) =>
    end.isBefore(DateUtils.addDaysToDate(start, maxEmailDateRangeDays));

Future<InboxSearch?> showInboxSearch(
  BuildContext context,
  InboxSearch current, {
  bool matchesSubjectWords = false,
}) => showDialog<InboxSearch>(
  context: context,
  builder: (_) => _InboxSearchDialog(
    current: current,
    matchesSubjectWords: matchesSubjectWords,
  ),
);

class _InboxSearchDialog extends StatefulWidget {
  const _InboxSearchDialog({
    required this.current,
    required this.matchesSubjectWords,
  });

  final InboxSearch current;
  final bool matchesSubjectWords;

  @override
  State<_InboxSearchDialog> createState() => _InboxSearchDialogState();
}

class _InboxSearchDialogState extends State<_InboxSearchDialog> {
  static final _controlCharacters = RegExp(r'[\x00-\x1F\x7F]');
  static final _address = RegExp(r'^[^\s@<>]+@[^\s@<>]+$');
  static final _firstDate = DateTime(1);
  // IMAP searches use an exclusive upper bound one day after the last date.
  static final _lastDate = DateTime(9999, 12, 30);

  final _form = GlobalKey<FormState>();
  late final _sender = TextEditingController(text: widget.current.sender);
  late final _subject = TextEditingController(text: widget.current.subject);
  late DateTimeRange? _dates = widget.current.dates;
  bool _showEmptyError = false;

  String? get _error =>
      emailDateRangeError(_dates) ??
      (_showEmptyError ? 'Enter a sender, subject, or email date.' : null);

  @override
  void dispose() {
    _sender.dispose();
    _subject.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate() ||
        emailDateRangeError(_dates) != null) {
      return;
    }
    final search = InboxSearch(
      sender: _sender.text.trim().toLowerCase(),
      subject: _subject.text.trim(),
      dates: _dates,
    );
    if (search.isEmpty) {
      setState(() => _showEmptyError = true);
      return;
    }
    Navigator.pop(context, search);
  }

  Future<void> _pickDate() async {
    FocusScope.of(context).unfocus();
    final date = await showDatePicker(
      context: context,
      firstDate: _firstDate,
      lastDate: _lastDate,
      initialDate: _dates?.start ?? DateTime.now(),
      helpText: 'Select email date',
    );
    if (date == null || !mounted) return;
    _setDates(DateTimeRange(start: date, end: date));
  }

  Future<void> _pickDateRange() async {
    FocusScope.of(context).unfocus();
    final dates = await showDateRangePicker(
      context: context,
      firstDate: _firstDate,
      lastDate: _lastDate,
      initialDateRange: _dates,
      helpText: 'Select email date range',
      selectableDayPredicate: isEmailDateSelectable,
    );
    if (dates == null || !mounted) return;
    AppLog.debug('inbox.search_date_range_selected', {
      'valid': emailDateRangeError(dates) == null,
    });
    _setDates(dates);
  }

  void _setDates(DateTimeRange? dates) {
    setState(() {
      _dates = dates;
      _showEmptyError = false;
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Search emails'),
    scrollable: true,
    content: Form(
      key: _form,
      onChanged: () {
        if (_showEmptyError) setState(() => _showEmptyError = false);
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _sender,
            decoration: const InputDecoration(
              labelText: 'Sender address',
              hintText: 'sender@example.com',
            ),
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autocorrect: false,
            validator: (value) {
              final sender = value ?? '';
              if (_controlCharacters.hasMatch(sender) ||
                  (sender.trim().isNotEmpty &&
                      !_address.hasMatch(sender.trim()))) {
                return 'Enter a full email address.';
              }
              return null;
            },
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _subject,
            decoration: InputDecoration(
              labelText: widget.matchesSubjectWords
                  ? 'Subject words'
                  : 'Subject contains',
            ),
            textInputAction: TextInputAction.search,
            onFieldSubmitted: (_) => _submit(),
            validator: (value) => _controlCharacters.hasMatch(value ?? '')
                ? 'Enter text on one line.'
                : null,
          ),
          const SizedBox(height: 16),
          Text('Email date', style: Theme.of(context).textTheme.labelLarge),
          if (_dates case final dates?)
            Row(
              children: [
                Expanded(child: Text(formatInboxDateRange(context, dates))),
                IconButton(
                  tooltip: 'Clear email date',
                  onPressed: () => _setDates(null),
                  icon: const Icon(Icons.clear),
                ),
              ],
            ),
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: _pickDate,
                child: const Text('Single date'),
              ),
              TextButton(
                onPressed: _pickDateRange,
                child: const Text('Date range'),
              ),
            ],
          ),
          if (_error case final error?)
            Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Search')),
    ],
  );
}
