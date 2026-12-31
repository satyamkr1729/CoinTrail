import 'package:flutter/services.dart';

import 'mailbox.dart';

typedef OutlookAuthorization = ({String token, String authorizationId});

class OutlookAuth {
  const OutlookAuth();

  static const channel = MethodChannel('cointrail/outlookAuth');

  Future<OutlookAuthorization?> authorize({String? email}) async {
    try {
      final result = await channel.invokeMapMethod<String, String>(
        'authorize',
        {'email': ?email},
      );
      if (result == null) return null;
      final token = result['accessToken'];
      final authorizationId = result['authorizationId'];
      if (token == null ||
          token.isEmpty ||
          authorizationId == null ||
          authorizationId.isEmpty) {
        throw const OutlookAuthException();
      }
      return (token: token, authorizationId: authorizationId);
    } on PlatformException catch (error) {
      if (error.code == 'canceled') return null;
      throw _error(error, interactive: true);
    } on MissingPluginException {
      throw _unavailable;
    }
  }

  Future<String> accessToken(
    String authorizationId, {
    String? rejectedToken,
  }) async {
    try {
      final token = await channel.invokeMethod<String>('accessToken', {
        'authorizationId': authorizationId,
        'rejectedToken': ?rejectedToken,
      });
      if (token == null || token.isEmpty) {
        throw const MailboxReconnectRequired();
      }
      return token;
    } on PlatformException catch (error) {
      throw _error(error);
    } on MissingPluginException {
      throw _unavailable;
    }
  }

  Future<void> remove(String authorizationId) async {
    try {
      await channel.invokeMethod<void>('removeAuthorization', {
        'authorizationId': authorizationId,
      });
    } on PlatformException catch (error) {
      throw _error(error);
    } on MissingPluginException {
      throw _unavailable;
    }
  }

  static const _unavailable = FormatException(
    'Outlook sign-in is unavailable on this device.',
  );

  Exception _error(PlatformException error, {bool interactive = false}) =>
      switch (error.code) {
        'reauthorization_required' || 'permission_declined' when !interactive =>
          const MailboxReconnectRequired(),
        'permission_declined' => const FormatException(
          'Allow Cointrail to read your Outlook mail to connect this mailbox.',
        ),
        'unsupported_account' => const FormatException(
          'Choose a personal Microsoft account with an Outlook.com mailbox.',
        ),
        'unconfigured' => const FormatException(
          'Outlook sign-in is not configured for this build.',
        ),
        'unavailable' => _unavailable,
        _ => const OutlookAuthException(),
      };
}

class OutlookAuthException implements Exception {
  const OutlookAuthException();

  @override
  String toString() => 'Outlook sign-in could not finish. Try again.';
}
