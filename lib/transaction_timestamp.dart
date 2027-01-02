/// Resolves labelled values into the transaction's timestamp.
/// [sentOffsetMinutes] is the original email's signed offset east of UTC.
/// A valid time uses the email's date when there is no valid labelled date.
/// Times without an explicit offset use the device's local zone, including
/// midnight when there is only a valid labelled date. With neither valid
/// value, the email's original instant is returned.
DateTime resolveTransactionTimestamp({
  required DateTime sentAt,
  int? sentOffsetMinutes,
  String? date,
  String? time,
}) {
  final offset = sentOffsetMinutes ?? sentAt.timeZoneOffset.inMinutes;
  final sentWallTime = _emailWallTime(sentAt, offset);
  final selectedDate = _parseDate(date, sentWallTime.year);
  final selectedTime = _parseTime(time);
  if (selectedDate == null && selectedTime == null) return sentAt;

  final timeOffset = selectedTime?.offset;
  final wallTime = (timeOffset == null ? DateTime.new : DateTime.utc)(
    selectedDate?.year ?? sentWallTime.year,
    selectedDate?.month ?? sentWallTime.month,
    selectedDate?.day ?? sentWallTime.day,
    selectedTime?.hour ?? 0,
    selectedTime?.minute ?? 0,
    selectedTime?.second ?? 0,
    selectedTime?.millisecond ?? 0,
    selectedTime?.microsecond ?? 0,
  );
  return timeOffset == null
      ? wallTime.toUtc()
      : wallTime.subtract(Duration(minutes: timeOffset));
}

bool isValidTransactionDate(
  String input, {
  required DateTime sentAt,
  int? sentOffsetMinutes,
}) {
  final offset = sentOffsetMinutes ?? sentAt.timeZoneOffset.inMinutes;
  return _parseDate(input, _emailWallTime(sentAt, offset).year) != null;
}

bool isValidTransactionTime(String input) => _parseTime(input) != null;

DateTime _emailWallTime(DateTime sentAt, int offsetMinutes) =>
    sentAt.toUtc().add(Duration(minutes: offsetMinutes));

final _yearFirstDate = RegExp(r'^(\d{4})([-/.])(\d{1,2})\2(\d{1,2})$');
final _numericDate = RegExp(r'^(\d{1,2})([-/.])(\d{1,2})\2(\d{4}|\d{2})$');
final _namedDate = RegExp(
  r'^(?:(\d{1,2})(?:st|nd|rd|th)?[\s,./-]+([a-z]+)\.?'
  r'|([a-z]+)\.?[\s,./-]+(\d{1,2})(?:st|nd|rd|th)?)'
  r'[\s,./-]+(\d{4}|\d{2})$',
  caseSensitive: false,
);
const _months = {
  'jan': 1,
  'january': 1,
  'feb': 2,
  'february': 2,
  'mar': 3,
  'march': 3,
  'apr': 4,
  'april': 4,
  'may': 5,
  'jun': 6,
  'june': 6,
  'jul': 7,
  'july': 7,
  'aug': 8,
  'august': 8,
  'sep': 9,
  'sept': 9,
  'september': 9,
  'oct': 10,
  'october': 10,
  'nov': 11,
  'november': 11,
  'dec': 12,
  'december': 12,
};

DateTime? _parseDate(String? input, int sentYear) {
  if (input == null) return null;
  final text = input.trim();
  final iso = _yearFirstDate.firstMatch(text);
  if (iso != null) {
    return _checkedDate(
      int.parse(iso[1]!),
      int.parse(iso[3]!),
      int.parse(iso[4]!),
    );
  }
  final numeric = _numericDate.firstMatch(text);
  if (numeric != null) {
    final first = int.parse(numeric[1]!);
    final second = int.parse(numeric[3]!);
    final monthFirst = first <= 12 && second > 12;
    return _checkedDate(
      _expandYear(numeric[4]!, sentYear),
      monthFirst ? first : second,
      monthFirst ? second : first,
    );
  }
  final named = _namedDate.firstMatch(text);
  if (named == null) return null;
  final month = _months[(named[2] ?? named[3])!.toLowerCase()];
  if (month == null) return null;
  return _checkedDate(
    _expandYear(named[5]!, sentYear),
    month,
    int.parse((named[1] ?? named[4])!),
  );
}

int _expandYear(String text, int sentYear) {
  final year = int.parse(text);
  if (text.length == 4) return year;
  final inCentury = sentYear - sentYear % 100 + year;
  if (inCentury - sentYear > 50) return inCentury - 100;
  if (sentYear - inCentury > 50) return inCentury + 100;
  return inCentury;
}

DateTime? _checkedDate(int year, int month, int day) {
  if (year < 1 || year > 9999 || month < 1 || month > 12 || day < 1) {
    return null;
  }
  final date = DateTime.utc(year, month, day);
  return date.month == month ? date : null;
}

final _clock = RegExp(
  r'^(\d{1,2}):(\d{2})(?::(\d{2})(?:[.,](\d{1,6}))?)?'
  r'\s*(?:([ap])\.?m\.?)?\s*(z|(?:(?:utc|gmt)\s*)?(?:[+-]\d{2}(?::?\d{2})?)|utc|gmt)?$',
  caseSensitive: false,
);
final _numericOffset = RegExp(r'([+-])(\d{2})(?::?(\d{2}))?$');

typedef _ParsedTime = ({
  int hour,
  int minute,
  int second,
  int millisecond,
  int microsecond,
  int? offset,
});

_ParsedTime? _parseTime(String? input) {
  if (input == null) return null;
  final match = _clock.firstMatch(input.trim());
  if (match == null) return null;

  var hour = int.parse(match[1]!);
  final minute = int.parse(match[2]!);
  final second = int.parse(match[3] ?? '0');
  if (minute > 59 || second > 59) return null;
  final meridiem = match[5]?.toLowerCase();
  if (meridiem != null) {
    if (hour < 1 || hour > 12) return null;
    hour = hour % 12 + (meridiem == 'p' ? 12 : 0);
  } else if (hour > 23) {
    return null;
  }

  final micros = int.parse((match[4] ?? '').padRight(6, '0'));
  final zone = match[6];
  int? offset;
  if (zone != null) {
    final numeric = _numericOffset.firstMatch(zone);
    if (numeric == null) {
      offset = 0;
    } else {
      final hours = int.parse(numeric[2]!);
      final minutes = int.parse(numeric[3] ?? '0');
      if (hours > 23 || minutes > 59) return null;
      offset = (hours * 60 + minutes) * (numeric[1] == '-' ? -1 : 1);
    }
  }
  return (
    hour: hour,
    minute: minute,
    second: second,
    millisecond: micros ~/ 1000,
    microsecond: micros % 1000,
    offset: offset,
  );
}
