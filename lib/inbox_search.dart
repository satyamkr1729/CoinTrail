import 'package:material_ui/material_ui.dart';

import 'mail_content.dart';

@immutable
class InboxSearch {
  const InboxSearch({this.sender = '', this.subject = '', this.dates});

  final String sender;
  final String subject;
  final DateTimeRange? dates;

  bool get isEmpty => sender.isEmpty && subject.isEmpty && dates == null;
}

String formatInboxDate(
  BuildContext context,
  MailHeader header, {
  DateTime? now,
}) {
  final date = header.date;
  if (date == null) return 'Date unavailable';
  final sentDate = date.toUtc().add(
    Duration(minutes: header.sentOffsetMinutes ?? 0),
  );
  final localizations = MaterialLocalizations.of(context);
  final monthDay = localizations.formatShortMonthDay(sentDate);
  return sentDate.year == (now ?? DateTime.now()).year
      ? monthDay
      : '$monthDay, ${localizations.formatYear(sentDate)}';
}

String formatInboxDateRange(BuildContext context, DateTimeRange dates) {
  final localizations = MaterialLocalizations.of(context);
  final start = localizations.formatShortDate(dates.start);
  return DateUtils.isSameDay(dates.start, dates.end)
      ? start
      : '$start – ${localizations.formatShortDate(dates.end)}';
}

Future<InboxSearch?> showInboxSearch(
  BuildContext context,
  InboxSearch current,
) => showDialog<InboxSearch>(
  context: context,
  builder: (_) => _InboxSearchDialog(current: current),
);

class _InboxSearchDialog extends StatefulWidget {
  const _InboxSearchDialog({required this.current});

  final InboxSearch current;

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

  @override
  void dispose() {
    _sender.dispose();
    _subject.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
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
      helpText: 'Select sent date',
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
      helpText: 'Select sent date range',
    );
    if (dates == null || !mounted) return;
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
            decoration: const InputDecoration(labelText: 'Subject contains'),
            textInputAction: TextInputAction.search,
            onFieldSubmitted: (_) => _submit(),
            validator: (value) => _controlCharacters.hasMatch(value ?? '')
                ? 'Enter text on one line.'
                : null,
          ),
          const SizedBox(height: 16),
          Text('Sent date', style: Theme.of(context).textTheme.labelLarge),
          if (_dates case final dates?)
            Row(
              children: [
                Expanded(child: Text(formatInboxDateRange(context, dates))),
                IconButton(
                  tooltip: 'Clear sent date',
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
          if (_showEmptyError)
            Semantics(
              liveRegion: true,
              child: Text(
                'Enter a sender, subject, or sent date.',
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
