import Flutter
import MSAL
import OSLog
import UIKit

final class OutlookAuth {
  private enum Failure: Error {
    case unavailable
    case unconfigured
    case alreadyAuthorizing
    case reconnectRequired
    case permissionDeclined
  }

  private let log = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "cointrail", category: "CointrailOutlookAuth")
  private let scopes = ["https://graph.microsoft.com/Mail.Read", "https://graph.microsoft.com/User.Read"]
  private var msal: MSALPublicClientApplication?
  private var authorizing = false

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    Task { @MainActor in
      let operation = call.method
      guard ["authorize", "accessToken", "removeAuthorization"].contains(operation) else {
        result(FlutterMethodNotImplemented)
        return
      }
      let arguments = call.arguments as? [String: Any]
      do {
        let client = try application()
        switch operation {
        case "authorize":
          result(try await authorize(client, email: arguments?["email"] as? String))
        case "accessToken":
          guard let id = arguments?["authorizationId"] as? String,
                let account = try client.allAccounts().first(where: { $0.identifier == id })
          else { throw Failure.reconnectRequired }
          let refresh = arguments?["rejectedToken"] is String
          log.debug("outlook.silent_token_requested refresh=\(refresh, privacy: .public)")
          let parameters = MSALSilentTokenParameters(scopes: scopes, account: account)
          parameters.forceRefresh = refresh
          let token = try await client.acquireTokenSilent(with: parameters)
          try requireMailScopes(token)
          result(token.accessToken)
        default:
          if let id = arguments?["authorizationId"] as? String,
             let account = try client.allAccounts().first(where: { $0.identifier == id }) {
            try client.remove(account)
          }
          log.info("outlook.authorization_removed")
          result(nil)
        }
      } catch Failure.unconfigured where operation == "removeAuthorization" {
        log.info("outlook.authorization_removal_skipped reason=unconfigured")
        result(nil)
      } catch {
        let code = failureCode(error, interactive: operation == "authorize")
        if code == "canceled" {
          log.info("outlook.browser_sign_in_cancelled")
          result(nil)
          return
        }
        let kind = String(describing: type(of: error))
        log.error("outlook.auth_failed operation=\(operation, privacy: .public) code=\(code, privacy: .public) type=\(kind, privacy: .public)")
        result(FlutterError(code: code, message: "Outlook sign-in could not finish.", details: nil))
      }
    }
  }

  func resume(with url: URL, sourceApplication: String?) -> Bool {
    guard let bundleID = Bundle.main.bundleIdentifier,
          url.scheme == "msauth.\(bundleID)", url.host == "auth"
    else { return false }
    return MSALPublicClientApplication.handleMSALResponse(url, sourceApplication: sourceApplication)
  }

  @MainActor private func authorize(
    _ client: MSALPublicClientApplication, email: String?
  ) async throws -> [String: String] {
    guard !authorizing else { throw Failure.alreadyAuthorizing }
    guard var presenter = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive })?
      .keyWindow?.rootViewController
    else { throw Failure.unavailable }
    while let next = presenter.presentedViewController { presenter = next }
    authorizing = true
    defer { authorizing = false }
    log.debug("outlook.browser_sign_in_requested")
    let web = MSALWebviewParameters(authPresentationViewController: presenter)
    web.webviewType = .authenticationSession
    let parameters = MSALInteractiveTokenParameters(scopes: scopes, webviewParameters: web)
    parameters.promptType = .selectAccount
    parameters.loginHint = email
    let token = try await client.acquireToken(with: parameters)
    try requireMailScopes(token)
    guard let authorizationID = token.account.identifier, !authorizationID.isEmpty else {
      throw Failure.unavailable
    }
    log.info("outlook.browser_sign_in_completed")
    return ["accessToken": token.accessToken, "authorizationId": authorizationID]
  }

  @MainActor private func application() throws -> MSALPublicClientApplication {
    if let msal { return msal }
    guard let clientID = Bundle.main.object(forInfoDictionaryKey: "CointrailOutlookClientID") as? String,
          UUID(uuidString: clientID) != nil, let bundleID = Bundle.main.bundleIdentifier
    else { throw Failure.unconfigured }
    MSALGlobalConfig.brokerAvailability = .none
    let authority = try MSALAADAuthority(url: URL(string: "https://login.microsoftonline.com/consumers")!)
    let config = MSALPublicClientApplicationConfig(
      clientId: clientID, redirectUri: "msauth.\(bundleID)://auth", authority: authority)
    config.cacheConfig.keychainSharingGroup = bundleID
    let client = try MSALPublicClientApplication(configuration: config)
    msal = client
    return client
  }

  private func requireMailScopes(_ token: MSALResult) throws {
    let granted = Set(token.scopes.map { $0.split(separator: "/").last?.lowercased() ?? "" })
    guard granted.contains("mail.read"), granted.contains("user.read") else {
      throw Failure.permissionDeclined
    }
  }

  private func failureCode(_ error: Error, interactive: Bool) -> String {
    if let failure = error as? Failure {
      switch failure {
      case .unavailable: return "unavailable"
      case .unconfigured: return "unconfigured"
      case .alreadyAuthorizing: return "auth_failed"
      case .reconnectRequired: return "reauthorization_required"
      case .permissionDeclined: return "permission_declined"
      }
    }
    let native = error as NSError
    guard native.domain == MSALErrorDomain else { return "auth_failed" }
    switch native.code {
    case MSALError.userCanceled.rawValue: return "canceled"
    case MSALError.interactionRequired.rawValue where !interactive: return "reauthorization_required"
    case MSALError.serverDeclinedScopes.rawValue: return "permission_declined"
    default:
      let description = native.userInfo[MSALErrorDescriptionKey] as? String ?? ""
      if interactive && description.contains("AADSTS50020") { return "unsupported_account" }
      if native.userInfo[MSALOAuthErrorKey] as? String == "access_denied" { return "permission_declined" }
      return "auth_failed"
    }
  }
}
