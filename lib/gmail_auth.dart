import 'package:flutter/services.dart';

import 'mailbox.dart';

typedef GmailAuthorization = ({String token, String? authorizationId});

class GmailAuth {
  const GmailAuth();

  static const channel = MethodChannel('cointrail/gmailAuth');

  Future<GmailAuthorization?> authorize({String? email}) async {
    final result = await _invoke<Map<Object?, Object?>>('authorize', {
      'email': ?email,
    });
    if (result == null) return null;
    return (
      token: result['accessToken'] as String,
      authorizationId: result['authorizationId'] as String?,
    );
  }

  Future<String> accessToken(
    MailboxAccount account, {
    String? rejectedToken,
  }) async {
    final token = await _invoke<String>('accessToken', {
      'accountId': account.id,
      'email': account.username,
      'rejectedToken': ?rejectedToken,
    });
    if (token == null) throw const MailboxReconnectRequired();
    return token;
  }

  Future<void> save(String accountId, String? authorizationId) => _invoke<void>(
    'saveAuthorization',
    {'accountId': accountId, 'authorizationId': authorizationId},
  );

  Future<void> discard(String? authorizationId, {String? rejectedToken}) async {
    if (authorizationId != null || rejectedToken != null) {
      await _invoke<void>('discardAuthorization', {
        'authorizationId': ?authorizationId,
        'rejectedToken': ?rejectedToken,
      });
    }
  }

  Future<void> remove(String accountId) =>
      _invoke<void>('removeAuthorization', {'accountId': accountId});

  Future<T?> _invoke<T>(String method, Map<String, Object?> arguments) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      switch (error.code) {
        case 'canceled':
          return null;
        case 'reauthorization_required':
          throw const MailboxReconnectRequired();
        case 'permission_declined':
          throw const FormatException(
            'Gmail access was not allowed. Try again and allow Cointrail to read your email.',
          );
        case 'unconfigured':
          throw const FormatException(
            'Gmail sign-in is not configured for this build.',
          );
        case 'unavailable':
          throw const FormatException(
            'Gmail sign-in is unavailable on this device.',
          );
        default:
          throw const GmailAuthException();
      }
    } on MissingPluginException {
      throw const FormatException(
        'Gmail sign-in is unavailable on this device.',
      );
    }
  }
}

class GmailAuthException implements Exception {
  const GmailAuthException();

  @override
  String toString() => 'Gmail sign-in could not finish. Try again.';
}
