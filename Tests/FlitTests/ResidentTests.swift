import AppKit
import Darwin
import Testing

@testable import Flit

// Frozen reference for the 0.4.0 date-based eviction and usage-based display order.
private func referenceTrim(_ input: [Clip], config: ClipConfig, now: Date) -> [Clip] {
  let cutoff = Calendar.current.date(byAdding: .day, value: -config.days, to: now) ?? now
  var rows = Clip.sorted(input.filter {
    $0.pinned || config.days == 0 || $0.date >= cutoff
  }, byUsage: false)
  var bytes = rows.reduce(0) { $0 + $1.bytes }
  while bytes > config.capacityMB * 1024 * 1024, let last = rows.last, !last.pinned {
    bytes -= rows.removeLast().bytes
  }
  return Clip.sorted(rows)
}

@Test func residentRetention() {
  let now = Date(timeIntervalSince1970: 1_700_000_000)
  var config = ClipConfig()
  for seed in 0..<8 {
    var input = [Clip]()
    for index in 0..<48 {
      let age = (index + seed) % 9
      let date = Calendar.current.date(byAdding: .day, value: -age, to: now)!
      let usage = [nil, 1, 5, seed, 20][index % 5]
      input.append(Clip(id: String(index), date: date, recency: usage, text: "fixture",
                        kind: .text, bytes: 131072, pinned: index % 13 == seed))
    }
    for days in [0, 1, 7] {
      config.days = days
      for capacity in [0, 1, 6, 1024] {
        config.capacityMB = capacity
        #expect(config.trimmed(input, now: now) == referenceTrim(input, config: config, now: now))
      }
    }
  }
}

@Test @MainActor func residentPoll() throws {
  try #require(Preferences.testSuite != nil)
  let model = Clipboard()
  var calls = 0
  func secure(_ value: Bool) -> Bool {
    calls += 1
    return value
  }
  var last = 0
  var skip = false
  var accepted = 0
  var baselineCalls = 0
  var expectedCalls = 0
  for tick in 0..<600 {
    let count = tick / 6
    let excluded = tick % 17 == 0
    let blocked = tick % 11 == 0
    if !skip && !excluded {
      baselineCalls += 1
      if count != last { expectedCalls += 1 }
    }
    let expected = count != last && !skip && !excluded && !blocked
    if expected { accepted += 1 }
    skip = excluded
    last = count
    let actual = model.consumeChange(count, excluded: excluded, secure: secure(blocked))
    #expect(actual == expected)
  }
  print("synthetic ticks=600 accepted=\(accepted) baselineCalls=\(baselineCalls) secureCalls=\(calls)")
  #expect(calls == expectedCalls && calls < baselineCalls)
  // Nothing pauses recording between ticks: the next ordinary copy is accepted once.
  #expect(model.consumeChange(100, excluded: false, secure: false))
  #expect(!model.consumeChange(100, excluded: false, secure: false))
}

@Test func mixedPrivacyOrder() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let config = ClipConfig()
  var seeded = [Clip]()
  for i in 0..<12 {
    let text = "safe-\(i)"
    let payload = ClipPayload(items: [["public.utf8-plain-text": Data(text.utf8)]], text: text)
    seeded = try await store.insert(payload, config: config, now: now)
  }
  try await store.change(seeded[7].id, pin: true)
  let expected = try await store.promote(seeded[9])
  #expect(expected[0].id == seeded[7].id && expected[1].id == seeded[9].id)
  for html in ["github_pat_test", "github_<b>pat_</b>test"] {
    let protected = ClipPayload(items: [["public.html": Data(html.utf8)]], text: "")
    #expect(try await store.insert(protected, config: config, now: now) == expected)
    #expect(try await store.history() == expected)
    let folder = try await store.folder(protected.fingerprint())
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }
}

@Test func mixedQuota() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  var config = ClipConfig()
  config.capacityMB = 1
  func value(_ n: UInt8) -> ClipPayload {
    ClipPayload(items: [["org.example.fixture": Data(repeating: n, count: 300000)]], text: "fixture-\(n)")
  }
  for i: UInt8 in 1...3 {
    _ = try await store.insert(value(i), config: config, now: now.addingTimeInterval(Double(i)))
  }
  try await store.change(value(1).fingerprint(), pin: true)
  let old = try await store.history()
  _ = try await store.promote(try #require(old.first(where: { $0.id == value(2).fingerprint() })))
  let rows = try await store.insert(value(4), config: config, now: now.addingTimeInterval(4))
  #expect(rows.map(\.text) == ["fixture-1", "fixture-4", "fixture-3"])
  let evicted = try await store.folder(value(2).fingerprint())
  #expect(!FileManager.default.fileExists(atPath: evicted.path))
  let reopened = try await Storage.open(at: root)
  #expect(try await reopened.history() == rows)
  config.capacityMB = 0
  let zero = config
  await #expect(throws: HistoryError.self) { _ = try await reopened.insert(value(5), config: zero, now: now) }
  #expect(try await reopened.history() == rows)
  #expect(try await reopened.prune(zero, now: now).map(\.text) == ["fixture-1"])
}

@Test func residentHistoryReadsFreshValuesAndRejectsMalformedRows() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let other = try await Storage.open(at: root)
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  var rows = [String: Clip]()
  for i in 1...64 {
    let id = String(format: "%064x", i)
    rows[id] = Clip(id: id, date: now, recency: i % 3 == 0 ? nil : i % 7 + 1,
                    text: "fixture-\(i)", kind: .text, bytes: i, pinned: i % 5 == 0)
  }
  try await store.save(["ignored": "not a clip"], scope: "other")
  try await store.save(rows, scope: "clips")
  #expect(try await store.history() == Clip.sorted(Array(rows.values)))
  let removed = try #require(rows.keys.sorted().first)
  rows.removeValue(forKey: removed)
  try await other.save([String: Clip](), scope: "clips", deleting: [removed])
  #expect(try await store.history() == Clip.sorted(Array(rows.values)))
  try await other.save(["bad": "not a clip"], scope: "clips")
  await #expect(throws: DecodingError.self) { _ = try await store.history() }
  try await other.save([String: Clip](), scope: "clips", deleting: ["bad"])
  #expect(try await store.history() == Clip.sorted(Array(rows.values)))
}
