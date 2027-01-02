import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'mail_content.dart';
import 'rules.dart';

extension CategoryMatchLogFields on CategoryMatch {
  Map<String, Object> get logFields => {
    'categoryId': category.id,
    'categoryRuleId': ?ruleId,
    if (rulePosition case final position?)
      'categoryRulePosition': position
    else
      'categoryFallback': true,
  };
}

abstract final class AppLog {
  static const debugEnabled = kDebugMode;

  // Keep credentials, mailbox identifiers, transaction values, and raw errors
  // out of diagnostics. Manual capture debug events can include email headers.
  // Rule test traces can include the expected literal from a saved template.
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

  static void mailParsed(String provider, Iterable<MailMessage> messages) {
    final count = messages.length;
    if (count == 0) return;
    if (debugEnabled) {
      final lines = [
        for (final message in messages) ...LineSplitter.split(message.body),
      ];
      debug('$provider.message_text_parsed', {
        'messages': count,
        'lines': lines.length,
        'blankLines': lines.where((line) => line.trim().isEmpty).length,
      });
    }
    info('$provider.messages_parsed', {'messages': count});
  }

  static void _write(String level, String event, Map<String, Object> fields) =>
      debugPrint('Cointrail $level $event ${jsonEncode(fields)}');
}
