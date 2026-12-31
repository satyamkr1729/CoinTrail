import 'dart:io';

/// UTC, India, and US Pacific standard time.
const sentOffsets = [0, 330, -480];

/// Writes [instant] as a Date header stamped [offsetMinutes] from UTC.
String sentDate(DateTime instant, int offsetMinutes) {
  final offset = Duration(minutes: offsetMinutes);
  String pad(int value) => value.toString().padLeft(2, '0');
  final zone =
      '${offset.isNegative ? '-' : '+'}'
      '${pad(offset.inHours.abs())}${pad(offset.inMinutes.abs() % 60)}';
  return HttpDate.format(instant.toUtc().add(offset)).replaceFirst('GMT', zone);
}
