import Foundation
import Testing

@testable import Flit

@Test func migrationRollback() async throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let original = try await Storage.open(at: url)
  let values = ["key'": "中文\u{0}test"]
  try await original.save(values, scope: "settings")
  await #expect(throws: DatabaseError.self) {
    _ = try await Storage.open(
      at: url, migrations: Storage.schema + [["DROP TABLE records", "INVALID"]])
  }
  let updated = try await Storage.open(
    at: url, migrations: Storage.schema + [["CREATE TABLE extra (id TEXT)"]])
  let actual = try await updated.load(String.self, scope: "settings")
  #expect(actual == values)
  await #expect(throws: DatabaseError.self) { _ = try await Storage.open(at: url) }
  try await updated.save([String: String](), scope: "settings", deleting: Array(values.keys))
  let empty = try await updated.load(String.self, scope: "settings")
  #expect(empty.isEmpty)
}

@Test func preferenceRoundTrip() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let prefs = Preferences(defaults)
  #expect(prefs.read("setting", fallback: 3) == 3)
  try prefs.write(42, key: "setting")
  #expect(prefs.read("setting", fallback: 3) == 42)
}
