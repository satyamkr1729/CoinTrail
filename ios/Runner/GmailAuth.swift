import AppAuth
import Flutter
import Foundation
import OSLog
import Security
import UIKit

final class GmailAuth {
  private static let scope = "https://www.googleapis.com/auth/gmail.readonly"
  private static let service = "cointrail.gmail.authorization"
  private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "cointrail", category: "CointrailGmailAuth")
  private var flow: OIDExternalUserAgentSession?
  private var authorizing = false
  private var staged: (id: String, state: OIDAuthState)?
  private var states: [String: OIDAuthState] = [:]

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    let accountId = arguments?["accountId"] as? String
    let authorizationId = arguments?["authorizationId"] as? String
    do {
      switch call.method {
      case "authorize":
        authorize(email: arguments?["email"] as? String, result: result)
      case "saveAuthorization":
        guard let accountId, let staged, staged.id == authorizationId else {
          return fail(result, operation: call.method, code: "auth_failed", message: "Start Gmail sign-in again.")
        }
        try saveState(staged.state, accountId: accountId)
        states[accountId] = staged.state
        self.staged = nil
        log.info("gmail.authorization_saved")
        result(nil)
      case "discardAuthorization":
        if staged?.id == authorizationId { staged = nil }
        result(nil)
      case "accessToken":
        guard let accountId else {
          return fail(result, operation: call.method, code: "auth_failed", message: "Mailbox identity is missing.")
        }
        try accessToken(accountId: accountId, rejected: arguments?["rejectedToken"] as? String, result: result)
      case "removeAuthorization":
        guard let accountId else {
          return fail(result, operation: call.method, code: "auth_failed", message: "Mailbox identity is missing.")
        }
        let status = SecItemDelete(keychainQuery(accountId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw keychainFailure(status) }
        states.removeValue(forKey: accountId)
        log.info("gmail.authorization_removed")
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      fail(result, operation: call.method, code: "transient", message: "Could not access the saved Gmail sign-in.", error: error)
    }
  }

  func resume(with url: URL) -> Bool {
    guard let flow, url.scheme == redirect()?.url.scheme else { return false }
    do {
      try flow.resumeExternalUserAgentFlow(url)
      self.flow = nil
      return true
    } catch {
      let cause = error as NSError
      log.error("gmail.callback_rejected domain=\(cause.domain, privacy: .public) status=\(cause.code, privacy: .public)")
      return true
    }
  }

  private func authorize(email: String?, result: @escaping FlutterResult) {
    guard let (clientId, redirectURL) = redirect() else {
      return fail(result, operation: "authorize", code: "unconfigured", message: "Gmail sign-in is not configured for this build.")
    }
    guard !authorizing, let presenter = presenter() else {
      return fail(result, operation: "authorize", code: "unavailable", message: "Open Cointrail to sign in to Gmail.")
    }
    var parameters = ["access_type": "offline", "prompt": "consent select_account"]
    if let email {
      parameters["login_hint"] = email
      parameters["prompt"] = "consent"
    }
    let configuration = OIDServiceConfiguration(
      authorizationEndpoint: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
      tokenEndpoint: URL(string: "https://oauth2.googleapis.com/token")!
    )
    let request = OIDAuthorizationRequest(
      configuration: configuration, clientId: clientId, clientSecret: nil, scopes: [Self.scope],
      redirectURL: redirectURL, responseType: OIDResponseTypeCode, additionalParameters: parameters
    )
    log.debug("gmail.auth_requested interactive=true")
    authorizing = true
    staged = nil
    flow = OIDAuthState.authState(byPresenting: request, presenting: presenter) { state, error in
      self.flow = nil
      self.authorizing = false
      if let error { return self.providerFailure(result, operation: "authorize", error: error) }
      guard let state, let token = state.lastTokenResponse?.accessToken, state.refreshToken != nil else {
        return self.fail(result, operation: "authorize", code: "auth_failed", message: "Google could not authorize this Gmail mailbox.")
      }
      guard state.scope?.split(separator: " ").contains(Substring(Self.scope)) != false else {
        return self.fail(result, operation: "authorize", code: "permission_declined", message: "Allow Cointrail to read Gmail to connect this mailbox.")
      }
      let id = UUID().uuidString
      self.staged = (id, state)
      result(["accessToken": token, "authorizationId": id])
    }
  }

  private func accessToken(accountId: String, rejected: String?, result: @escaping FlutterResult) throws {
    guard let (clientId, _) = redirect() else {
      return fail(result, operation: "access_token", code: "unconfigured", message: "Gmail sign-in is not configured for this build.")
    }
    guard let state = try loadState(accountId), state.isAuthorized,
      state.lastAuthorizationResponse.request.clientID == clientId
    else {
      return fail(result, operation: "access_token", code: "reauthorization_required", message: "Reconnect this Gmail mailbox.")
    }
    let previous = state.lastTokenResponse
    let force = rejected != nil && rejected == previous?.accessToken
    if force { state.setNeedsTokenRefresh() }
    log.debug("gmail.auth_requested interactive=false refresh=\(force, privacy: .public)")
    state.performAction { token, _, error in
      // Reconnecting, disconnecting or a failed save makes this request's outcome obsolete.
      guard self.states[accountId] === state else {
        return self.fail(result, operation: "access_token", code: "transient", message: "The saved Gmail sign-in changed. Try again.")
      }
      if let error { return self.providerFailure(result, operation: "access_token", error: error) }
      guard let token else {
        return self.fail(result, operation: "access_token", code: "transient", message: "Google did not return Gmail access.")
      }
      do {
        if previous !== state.lastTokenResponse {
          try self.saveState(state, accountId: accountId)
          self.log.info("gmail.authorization_refreshed")
        }
        result(token)
      } catch {
        self.states.removeValue(forKey: accountId)
        self.fail(result, operation: "access_token", code: "transient", message: "Could not save the refreshed Gmail sign-in.", error: error)
      }
    }
  }

  private func redirect() -> (clientId: String, url: URL)? {
    let bundle = Bundle.main
    guard let clientId = bundle.object(forInfoDictionaryKey: "CointrailGoogleClientID") as? String,
      clientId.hasSuffix(".apps.googleusercontent.com"),
      let urlTypes = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
    else { return nil }
    let scheme = clientId.split(separator: ".").reversed().joined(separator: ".")
    guard urlTypes.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme) == true }),
      let url = URL(string: "\(scheme):/oauth2redirect/google")
    else { return nil }
    return (clientId, url)
  }

  private func presenter() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .flatMap(\.windows)
      .first(where: \.isKeyWindow)
    guard var controller = window?.rootViewController else { return nil }
    while let presented = controller.presentedViewController { controller = presented }
    return controller
  }

  private func keychainQuery(_ id: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: id,
    ]
  }

  private func loadState(_ id: String) throws -> OIDAuthState? {
    // AppAuth invalidates a state after any OAuth token error; only invalid_grant is final.
    if let state = states[id], state.isAuthorized || isInvalidGrant(state.authorizationError) { return state }
    var query = keychainQuery(id)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw keychainFailure(status) }
    do {
      guard let data = item as? Data,
        let state = try NSKeyedUnarchiver.unarchivedObject(ofClass: OIDAuthState.self, from: data)
      else { throw CocoaError(.coderReadCorrupt) }
      states[id] = state
      return state
    } catch {
      let cause = error as NSError
      log.error("gmail.authorization_unreadable domain=\(cause.domain, privacy: .public) status=\(cause.code, privacy: .public)")
      return nil
    }
  }

  private func saveState(_ state: OIDAuthState, accountId: String) throws {
    let data = try NSKeyedArchiver.archivedData(withRootObject: state, requiringSecureCoding: true)
    let query = keychainQuery(accountId)
    let values: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(values) { _, value in value } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw keychainFailure(status) }
  }

  private func keychainFailure(_ status: OSStatus) -> NSError {
    NSError(domain: NSOSStatusErrorDomain, code: Int(status))
  }

  private func isInvalidGrant(_ error: Error?) -> Bool {
    guard let error = error as NSError? else { return false }
    return error.domain == OIDOAuthTokenErrorDomain && error.code == OIDErrorCodeOAuth.invalidGrant.rawValue
  }

  private func providerFailure(_ result: FlutterResult, operation: String, error: Error) {
    let error = error as NSError
    let kind: (String, String)
    switch (error.domain, error.code) {
    case (OIDGeneralErrorDomain, OIDErrorCode.userCanceledAuthorizationFlow.rawValue),
      (OIDOAuthAuthorizationErrorDomain, OIDErrorCodeOAuth.accessDenied.rawValue):
      kind = ("canceled", "Gmail sign-in was canceled.")
    case (OIDOAuthTokenErrorDomain, OIDErrorCodeOAuth.invalidGrant.rawValue),
      (OIDGeneralErrorDomain, OIDErrorCode.tokenRefreshError.rawValue):
      kind = ("reauthorization_required", "Reconnect this Gmail mailbox.")
    case (OIDOAuthTokenErrorDomain, OIDErrorCodeOAuth.invalidClient.rawValue),
      (OIDOAuthAuthorizationErrorDomain, OIDErrorCodeOAuth.unauthorizedClient.rawValue):
      kind = ("unconfigured", "Gmail sign-in is not configured for this build.")
    case (OIDGeneralErrorDomain, OIDErrorCode.networkError.rawValue),
      (OIDGeneralErrorDomain, OIDErrorCode.serverError.rawValue), (NSURLErrorDomain, _),
      (OIDOAuthTokenErrorDomain, OIDErrorCodeOAuth.temporarilyUnavailable.rawValue),
      (OIDOAuthAuthorizationErrorDomain, OIDErrorCodeOAuth.temporarilyUnavailable.rawValue):
      kind = ("transient", "Could not reach Google right now.")
    default:
      kind = ("auth_failed", "Google could not authorize this Gmail mailbox.")
    }
    fail(result, operation: operation, code: kind.0, message: kind.1, error: error)
  }

  private func fail(_ result: FlutterResult, operation: String, code: String, message: String, error: Error? = nil) {
    if code == "canceled" {
      log.debug("gmail.auth_canceled")
    } else {
      let cause = error as NSError?
      let domain = cause?.domain ?? "none"
      let status = cause.map { String($0.code) } ?? "unknown"
      log.error("gmail.auth_failed operation=\(operation, privacy: .public) code=\(code, privacy: .public) domain=\(domain, privacy: .public) status=\(status, privacy: .public)")
    }
    result(FlutterError(code: code, message: message, details: nil))
  }
}
