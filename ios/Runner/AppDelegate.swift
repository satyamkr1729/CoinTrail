import Flutter
import OSLog
import Security
import SQLite3
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "cointrail/storage",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    let storage = CointrailStorage()
    channel.setMethodCallHandler(storage.handle)
  }
}

private final class CointrailStorage {
  private enum Failure: Error {
    case invalidArguments
    case database
    case keychain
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

    switch call.method {
    case "listValues":
      let prefix = try required("prefix")
      return try query(
        "SELECT value FROM app_values WHERE instr(key, ?) = 1 OR ? = '' ORDER BY key",
        bindings: [prefix, prefix])
    case "writeValue":
      try execute(
        "INSERT OR REPLACE INTO app_values (key, value) VALUES (?, ?)",
        bindings: [required("key"), required("value")])
      return nil
    case "deleteValue":
      try execute("DELETE FROM app_values WHERE key = ?", bindings: [required("key")])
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
      return try query("SELECT value FROM transactions ORDER BY rowid DESC")
    case "insertTransaction":
      try execute(
        "INSERT OR IGNORE INTO transactions (hash, value) VALUES (?, ?)",
        bindings: [required("hash"), required("value")])
      return sqlite3_changes(try openDatabase()) == 1
    case "deleteTransaction":
      try execute("DELETE FROM transactions WHERE hash = ?", bindings: [required("hash")])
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
    let schema = """
      CREATE TABLE IF NOT EXISTS app_values (key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS transactions (hash TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL);
      """
    guard sqlite3_exec(connection, schema, nil, nil, nil) == SQLITE_OK else {
      sqlite3_close(connection)
      throw Failure.database
    }
    database = connection
    return connection
  }

  private func withStatement<T>(
    _ sql: String, bindings: [String], body: (OpaquePointer) throws -> T
  ) throws -> T {
    var statement: OpaquePointer?
    let status = sqlite3_prepare_v2(try openDatabase(), sql, -1, &statement, nil)
    guard status == SQLITE_OK, let statement else { throw Failure.database }
    defer { sqlite3_finalize(statement) }
    let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (index, value) in bindings.enumerated() {
      guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, sqliteTransient) == SQLITE_OK else {
        throw Failure.database
      }
    }
    return try body(statement)
  }

  private func execute(_ sql: String, bindings: [String]) throws {
    try withStatement(sql, bindings: bindings) { statement in
      guard sqlite3_step(statement) == SQLITE_DONE else { throw Failure.database }
    }
  }

  private func query(_ sql: String, bindings: [String] = []) throws -> [String] {
    try withStatement(sql, bindings: bindings) { statement in
      var values: [String] = []
      var status = sqlite3_step(statement)
      while status == SQLITE_ROW {
        guard let text = sqlite3_column_text(statement, 0) else { throw Failure.database }
        let bytes = UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, 0)))
        values.append(String(decoding: bytes, as: UTF8.self))
        status = sqlite3_step(statement)
      }
      guard status == SQLITE_DONE else { throw Failure.database }
      return values
    }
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
