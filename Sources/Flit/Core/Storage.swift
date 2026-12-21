import Foundation
import SQLite3

enum DatabaseError: Error {
  case failed(Int32)
  case newerSchema
}

// The connection never leaves the actor that opened it.
final class Connection {
  let handle: OpaquePointer

  init(_ path: String) throws {
    var db: OpaquePointer?
    let code = sqlite3_open(path, &db)
    guard code == SQLITE_OK, let db else {
      sqlite3_close(db)
      throw DatabaseError.failed(code)
    }
    handle = db
    sqlite3_busy_timeout(db, 2000)
  }

  /// Opens an existing database with explicit flags, for reading one that belongs to
  /// another program (`SQLITE_OPEN_READONLY`). Nothing is created or written, not even a
  /// journal, and a writer is given up on quickly instead of waited for.
  init(_ path: String, flags: Int32, waiting milliseconds: Int32) throws {
    var db: OpaquePointer?
    let code = sqlite3_open_v2(path, &db, flags, nil)
    guard code == SQLITE_OK, let db else {
      sqlite3_close(db)
      throw DatabaseError.failed(code)
    }
    handle = db
    sqlite3_busy_timeout(db, milliseconds)
  }

  deinit { sqlite3_close(handle) }

  @discardableResult
  func execute(_ sql: String, _ args: [String] = []) throws -> [[String]] {
    var statement: OpaquePointer?
    let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
    guard result == SQLITE_OK, let statement else { throw DatabaseError.failed(result) }
    defer { sqlite3_finalize(statement) }
    for (index, value) in args.enumerated() {
      let status = sqlite3_bind_text(
        statement, Int32(index + 1), value,
        Int32(value.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      guard status == SQLITE_OK else { throw DatabaseError.failed(status) }
    }
    var rows: [[String]] = []
    while true {
      let status = sqlite3_step(statement)
      if status == SQLITE_DONE { return rows }
      guard status == SQLITE_ROW else { throw DatabaseError.failed(status) }
      rows.append(
        (0..<sqlite3_column_count(statement)).map { i in
          let bytes = sqlite3_column_text(statement, i)
          return String(
            decoding: UnsafeBufferPointer(
              start: bytes,
              count: Int(sqlite3_column_bytes(statement, i))), as: UTF8.self)
        })
    }
  }
}

actor Storage {
  static let directory = URL.applicationSupportDirectory.appending(path: "Flit")
  static let schema = [
    ["CREATE TABLE records (scope TEXT, id TEXT, json TEXT NOT NULL, PRIMARY KEY(scope,id))"]
  ]
  private let db: Connection
  let root: URL

  static func open(at root: URL = directory, migrations: [[String]] = schema) async throws
    -> Storage
  {
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let store = try Storage(root: root)
    try await store.migrate(migrations)
    return store
  }

  private init(root: URL) throws {
    self.root = root
    db = try Connection(root.appending(path: "Flit.sqlite").path)
    // FAST can leave deleted text on overflow pages. Only change our own database.
    try db.execute("PRAGMA secure_delete=ON")
  }

  private func transaction(_ body: () throws -> Void) throws {
    try db.execute("BEGIN IMMEDIATE")
    do {
      try body()
      try db.execute("COMMIT")
    } catch {
      _ = try? db.execute("ROLLBACK")
      throw error
    }
  }

  private func migrate(_ migrations: [[String]]) throws {
    try transaction {
      let rows = try db.execute("PRAGMA user_version")
      guard let version = Int(rows[0][0]), version >= 0, version <= migrations.count else {
        throw DatabaseError.newerSchema
      }
      for step in migrations.dropFirst(version) {
        for sql in step { try db.execute(sql) }
      }
      try db.execute("PRAGMA user_version = \(migrations.count)")
    }
  }

  // Callers that only consume values need neither the record keys nor an intermediate dictionary.
  func loadValues<T: Decodable & Sendable>(_ type: T.Type, scope: String) throws -> [T] {
    let decoder = JSONDecoder()
    return try db.execute("SELECT json FROM records WHERE scope=?", [scope]).map {
      try decoder.decode(type, from: Data($0[0].utf8))
    }
  }

  func load<T: Decodable & Sendable>(_ type: T.Type, scope: String) throws -> [String: T] {
    let rows = try db.execute("SELECT id,json FROM records WHERE scope=?", [scope])
    return try Dictionary(
      uniqueKeysWithValues: rows.map {
        ($0[0], try JSONDecoder().decode(T.self, from: Data($0[1].utf8)))
      })
  }

  func save<T: Encodable & Sendable>(
    _ items: [String: T], scope: String,
    deleting: [String] = []
  ) throws {
    try transaction {
      for id in deleting {
        try db.execute("DELETE FROM records WHERE scope=? AND id=?", [scope, id])
      }
      for (id, item) in items {
        let json = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        try db.execute("INSERT OR REPLACE INTO records VALUES(?,?,?)", [scope, id, json])
      }
    }
  }
}

struct Preferences {
  let defaults: UserDefaults
  // Only a UUID can identify a reusable, isolated UI-test session.
  static let inspectionID: String? = {
    guard CommandLine.arguments.contains("--inspect-ui"),
      let value = ProcessInfo.processInfo.environment["FLIT_INSPECTION_ID"]
    else { return nil }
    return UUID(uuidString: value)?.uuidString
  }()
  // The package's test runner, as opposed to a smoke run or an inspection session.
  static let unitTesting = ProcessInfo.processInfo.processName.hasSuffix("PackageTests")
    || ProcessInfo.processInfo.processName == "swiftpm-testing-helper"
  static let testSuite: String? =
    CommandLine.arguments.contains("--smoke-test") || CommandLine.arguments.contains("--inspect-ui")
    || unitTesting
    ? "Flit.Test." + (inspectionID ?? UUID().uuidString) : nil
  static var current: UserDefaults {
    guard let testSuite else { return .standard }
    return UserDefaults(suiteName: testSuite)!
  }
  init(_ defaults: UserDefaults = Preferences.current) { self.defaults = defaults }

  func read<T: Decodable>(_ key: String, fallback: T) -> T {
    guard let data = defaults.data(forKey: key) else { return fallback }
    return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
  }

  func write<T: Encodable>(_ value: T, key: String) throws {
    defaults.set(try JSONEncoder().encode(value), forKey: key)
  }
}

// Track user-initiated saves from submission through completion, including follow-up
// writes scheduled by import. Database and file work stays on its original executor.
@MainActor
final class PendingWrites {
  private var tail: Task<Void, Never>?
  private var revision = 0
  var isEmpty: Bool { tail == nil }

  func submit(_ operation: @escaping @MainActor () async -> Void) {
    revision += 1
    let current = revision
    let previous = tail
    tail = Task {
      await previous?.value
      await operation()
      if revision == current { tail = nil }
    }
  }

  func finish() async {
    while let tail { await tail.value }
  }
}
