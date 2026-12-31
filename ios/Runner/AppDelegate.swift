import Flutter
import Foundation
import OSLog
import Security
import SQLite3
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  let gmailAuth = GmailAuth()
  let outlookAuth = OutlookAuth()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    let channel = FlutterMethodChannel(
      name: "cointrail/storage",
      binaryMessenger: messenger
    )
    let storage = CointrailStorage()
    channel.setMethodCallHandler(storage.handle)
    let gmailChannel = FlutterMethodChannel(name: "cointrail/gmailAuth", binaryMessenger: messenger)
    gmailChannel.setMethodCallHandler(gmailAuth.handle)
    let outlookChannel = FlutterMethodChannel(name: "cointrail/outlookAuth", binaryMessenger: messenger)
    outlookChannel.setMethodCallHandler(outlookAuth.handle)
  }

  override func application(
    _ application: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any]
  ) -> Bool {
    if gmailAuth.resume(with: url) { return true }
    if outlookAuth.resume(with: url, sourceApplication: options[.sourceApplication] as? String) {
      return true
    }
    return super.application(application, open: url, options: options)
  }
}

private final class CointrailStorage {
  private enum Failure: Error {
    case invalidArguments
    case database
    case keychain
  }

  private enum Binding {
    case text(String)
    case integer(Int64)
    case null
  }

  private let queue = DispatchQueue(label: "cointrail.storage")
  private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "cointrail", category: "CointrailStorage")
  private let keychainService = "cointrail.imap.credentials"
  private var database: OpaquePointer?

  deinit {
    if let database { sqlite3_close(database) }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    queue.async {
      let response: Any?
      do {
        response = try self.run(call)
      } catch Failure.invalidArguments {
        self.log.error("operation=\(call.method, privacy: .public) code=invalid_arguments")
        response = FlutterError(
          code: "invalid_arguments", message: "Invalid local storage arguments.", details: nil)
      } catch {
        let kind = (error as? Failure).map { String(describing: $0) }
          ?? String(describing: type(of: error))
        self.log.error("operation=\(call.method, privacy: .public) code=storage_error type=\(kind, privacy: .public)")
        response = FlutterError(
          code: "storage_error", message: "Local storage could not complete this operation.", details: nil)
      }
      DispatchQueue.main.async { result(response) }
    }
  }

  private func run(_ call: FlutterMethodCall) throws -> Any? {
    let arguments = call.arguments as? [String: Any]
    func required(_ name: String) throws -> String {
      guard let value = arguments?[name] as? String else { throw Failure.invalidArguments }
      return value
    }
    func optional(_ name: String) throws -> Binding {
      guard let value = arguments?[name], !(value is NSNull) else { return .null }
      guard let string = value as? String else { throw Failure.invalidArguments }
      return .text(string)
    }
    func editableTransactionFields() throws -> [Binding] {
      guard let amount = arguments?["amountMinor"] as? Int64,
        let timestamp = arguments?["occurredAtUtcUs"] as? Int64
      else { throw Failure.invalidArguments }
      return try [
        .integer(amount), .integer(timestamp), .text(required("direction")),
        .text(required("merchant")), optional("paymentInstrument"), .text(required("description")),
        .text(required("category")), .text(required("paymentMode")),
      ]
    }

    switch call.method {
    case "listValues":
      let prefix = try required("prefix")
      return try query(
        "SELECT value FROM app_values WHERE instr(key, ?) = 1 OR ? = '' ORDER BY key",
        bindings: [.text(prefix), .text(prefix)])
    case "writeValue":
      try execute(
        "INSERT OR REPLACE INTO app_values (key, value) VALUES (?, ?)",
        bindings: [.text(required("key")), .text(required("value"))])
      return nil
    case "deleteValue":
      try execute("DELETE FROM app_values WHERE key = ?", bindings: [.text(required("key"))])
      return nil
    case "inboxCacheDirectory":
      let manager = FileManager.default
      var directory = try manager.url(
        for: .applicationSupportDirectory, in: .userDomainMask,
        appropriateFor: nil, create: true
      ).appendingPathComponent("inbox-cache", isDirectory: true)
      try manager.createDirectory(at: directory, withIntermediateDirectories: true)
      var resources = URLResourceValues()
      resources.isExcludedFromBackup = true
      try directory.setResourceValues(resources)
      return directory.path
    case "listTransactions":
      return try listTransactions()
    case "existingTransactionHashes":
      guard let hashes = arguments?["hashes"] as? [String] else { throw Failure.invalidArguments }
      var existing: [String] = []
      for start in stride(from: 0, to: hashes.count, by: 100) {
        let group = hashes[start..<min(start + 100, hashes.count)]
        let placeholders = Array(repeating: "?", count: group.count).joined(separator: ",")
        existing += try query(
          "SELECT hash FROM transactions WHERE hash IN (\(placeholders))",
          bindings: group.map(Binding.text))
      }
      return existing
    case "insertTransaction":
      try execute(
        """
        INSERT INTO transactions (
          hash, amount_minor, occurred_at_utc_us, direction, merchant, payment_instrument,
          description, category, payment_mode, capture_metadata, email_body
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(hash) DO NOTHING
        """,
        bindings: [.text(required("hash"))] + editableTransactionFields()
          + [.text(required("captureMetadata")), optional("emailBody")])
      return sqlite3_changes(try openDatabase()) == 1
    case "updateTransaction":
      try execute(
        """
        UPDATE transactions SET
          amount_minor = ?, occurred_at_utc_us = ?, direction = ?, merchant = ?,
          payment_instrument = ?, description = ?, category = ?, payment_mode = ?
        WHERE hash = ?
        """,
        bindings: editableTransactionFields() + [.text(required("hash"))])
      guard sqlite3_changes(try openDatabase()) == 1 else { throw Failure.database }
      return nil
    case "updateTransactionCategories":
      guard let hashes = arguments?["hashes"] as? [String] else { throw Failure.invalidArguments }
      let category = try required("category")
      let db = try openDatabase()
      try inTransaction {
        for hash in hashes {
          try execute(
            "UPDATE transactions SET category = ? WHERE hash = ?",
            bindings: [.text(category), .text(hash)])
          guard sqlite3_changes(db) == 1 else { throw Failure.database }
        }
      }
      return nil
    case "readTransactionEmailBody":
      return try withStatement(
        "SELECT email_body FROM transactions WHERE hash = ?", bindings: [.text(required("hash"))]
      ) { statement -> String? in
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return readText(statement, 0)
        case SQLITE_DONE: return nil
        default: throw Failure.database
        }
      }
    case "deleteTransactions":
      guard let hashes = arguments?["hashes"] as? [String] else { throw Failure.invalidArguments }
      try inTransaction {
        for hash in hashes {
          try execute("DELETE FROM transactions WHERE hash = ?", bindings: [.text(hash)])
        }
      }
      return nil
    case "readSecret":
      return try readSecret(required("id"))
    case "writeSecret":
      try writeSecret(required("id"), password: required("password"))
      return nil
    case "deleteSecret":
      let status = SecItemDelete(keychainQuery(for: try required("id")) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain }
      return nil
    default:
      return FlutterMethodNotImplemented
    }
  }

  private func openDatabase() throws -> OpaquePointer {
    if let database { return database }

    let fileManager = FileManager.default
    let support = try fileManager.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    var directory = support.appendingPathComponent("Cointrail", isDirectory: true)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    var attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try directory.setResourceValues(attributes)

    let path = directory.appendingPathComponent("cointrail.db").path
    var connection: OpaquePointer?
    let result = sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    guard result == SQLITE_OK, let connection else {
      if let connection { sqlite3_close(connection) }
      throw Failure.database
    }
    database = connection
    do {
      try initializeDatabase()
    } catch {
      database = nil
      sqlite3_close(connection)
      throw error
    }
    return connection
  }

  private func initializeDatabase() throws {
    try inTransaction {
      let currentVersion: Int32 = 4
      let version = try withStatement("PRAGMA user_version") { statement in
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Failure.database }
        return sqlite3_column_int(statement, 0)
      }
      if version == currentVersion { return }
      guard version == 0 else {
        log.error("operation=database_open code=unsupported_schema found=\(version, privacy: .public) expected=\(currentVersion, privacy: .public)")
        throw Failure.database
      }

      log.debug("operation=database_create version=\(currentVersion, privacy: .public)")
      try execute("CREATE TABLE app_values (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL)")
      try execute(
        """
        CREATE TABLE transactions (
          hash TEXT NOT NULL PRIMARY KEY,
          amount_minor INTEGER NOT NULL,
          occurred_at_utc_us INTEGER NOT NULL,
          direction TEXT NOT NULL CHECK (direction IN ('debit', 'credit')),
          merchant TEXT NOT NULL,
          payment_instrument TEXT,
          description TEXT NOT NULL DEFAULT '',
          email_body TEXT,
          capture_metadata TEXT NOT NULL,
          category TEXT NOT NULL DEFAULT 'others',
          payment_mode TEXT NOT NULL DEFAULT 'others'
        )
        """)
      try execute(
        "CREATE INDEX transactions_spending_idx ON transactions (direction, occurred_at_utc_us, amount_minor)")
      try execute("PRAGMA user_version = \(currentVersion)")
      log.info("operation=database_create version=\(currentVersion, privacy: .public) status=schema_created")
    }
  }

  private func listTransactions() throws -> [[String: Any]] {
    try withStatement(
      """
      SELECT hash, amount_minor, occurred_at_utc_us, direction, merchant, payment_instrument,
        description, capture_metadata, category, payment_mode
      FROM transactions ORDER BY rowid DESC
      """
    ) { statement in
      var rows: [[String: Any]] = []
      var status = sqlite3_step(statement)
      while status == SQLITE_ROW {
        guard let hash = readText(statement, 0), let direction = readText(statement, 3),
          let merchant = readText(statement, 4), let description = readText(statement, 6),
          let metadata = readText(statement, 7), let category = readText(statement, 8),
          let paymentMode = readText(statement, 9)
        else { throw Failure.database }
        rows.append([
          "hash": hash,
          "amountMinor": sqlite3_column_int64(statement, 1),
          "occurredAtUtcUs": sqlite3_column_int64(statement, 2),
          "direction": direction,
          "merchant": merchant,
          "paymentInstrument": readText(statement, 5) as Any? ?? NSNull(),
          "description": description,
          "captureMetadata": metadata,
          "category": category,
          "paymentMode": paymentMode,
        ])
        status = sqlite3_step(statement)
      }
      guard status == SQLITE_DONE else { throw Failure.database }
      return rows
    }
  }

  private func inTransaction(_ body: () throws -> Void) throws {
    try execute("BEGIN IMMEDIATE")
    do {
      try body()
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  private func withStatement<T>(
    _ sql: String, bindings: [Binding] = [], body: (OpaquePointer) throws -> T
  ) throws -> T {
    var statement: OpaquePointer?
    let status = sqlite3_prepare_v2(try openDatabase(), sql, -1, &statement, nil)
    guard status == SQLITE_OK, let statement else { throw Failure.database }
    defer { sqlite3_finalize(statement) }
    let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, value) in bindings.enumerated() {
      let position = Int32(index + 1)
      let result: Int32
      switch value {
      case .text(let string):
        result = string.utf8CString.withUnsafeBufferPointer { bytes in
          sqlite3_bind_text(statement, position, bytes.baseAddress, Int32(bytes.count - 1), sqliteTransient)
        }
      case .integer(let number):
        result = sqlite3_bind_int64(statement, position, number)
      case .null:
        result = sqlite3_bind_null(statement, position)
      }
      guard result == SQLITE_OK else { throw Failure.database }
    }
    return try body(statement)
  }

  private func execute(_ sql: String, bindings: [Binding] = []) throws {
    try withStatement(sql, bindings: bindings) { statement in
      guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.database }
    }
  }

  private func query(_ sql: String, bindings: [Binding] = []) throws -> [String] {
    try withStatement(sql, bindings: bindings) { statement in
      var values: [String] = []
      var status = sqlite3_step(statement)
      while status == SQLITE_ROW {
        guard let text = readText(statement, 0) else { throw Failure.database }
        values.append(text)
        status = sqlite3_step(statement)
      }
      guard status == SQLITE_DONE else { throw Failure.database }
      return values
    }
  }

  private func readText(_ statement: OpaquePointer, _ column: Int32) -> String? {
    guard let text = sqlite3_column_text(statement, column) else { return nil }
    let bytes = UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, column)))
    return String(decoding: bytes, as: UTF8.self)
  }

  private func keychainQuery(for id: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: id,
    ]
  }

  private func readSecret(_ id: String) throws -> String? {
    var query = keychainQuery(for: id)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data,
      let password = String(data: data, encoding: .utf8)
    else { throw Failure.keychain }
    return password
  }

  private func writeSecret(_ id: String, password: String) throws {
    var query = keychainQuery(for: id)
    let attributes: [String: Any] = [
      kSecValueData as String: Data(password.utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updated == errSecSuccess { return }
    guard updated == errSecItemNotFound else { throw Failure.keychain }
    query.merge(attributes) { _, new in new }
    guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw Failure.keychain }
  }
}
