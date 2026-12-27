import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract final class AppLog {
  static const debugEnabled = kDebugMode;

  // Keep credentials, identifiers, transaction values, and raw errors out of
  // diagnostics. Test rules can include the expected literal from its template.
  static void debug(String event, [Map<String, Object> fields = const {}]) {
    if (debugEnabled) _write('DEBUG', event, fields);
  }

  static void info(String event, [Map<String, Object> fields = const {}]) =>
      _write('INFO', event, fields);

  static void error(
    String event,
    Object error,
    StackTrace stack, [
    Map<String, Object> fields = const {},
  ]) {
    final code = error is PlatformException ? error.code : null;
    _write('ERROR', event, {
      ...fields,
      'failureType': error.runtimeType.toString(),
      if (code != null &&
          const {'storage_error', 'invalid_arguments'}.contains(code))
        'code': code,
      if (kDebugMode)
        'stack': stack.toString().trimRight().split('\n').take(4).join('\n'),
    });
  }

  static void _write(String level, String event, Map<String, Object> fields) =>
      debugPrint('Cointrail $level $event ${jsonEncode(fields)}');
}
