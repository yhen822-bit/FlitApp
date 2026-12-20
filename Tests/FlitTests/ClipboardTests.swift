import AppKit
import Foundation
import Testing

@testable import Flit

@Test func historyLifetime() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let config = ClipConfig()
  let payload = ClipPayload(items: [["public.utf8-plain-text": Data("abc".utf8)]], text: "abc")
  let now = Date()
  let items = try await store.insert(payload, config: config, now: now)
  let item = try #require(items.first)
  try await store.change(item.id, name: "renamed", pin: true)
  let duplicate = try await store.insert(payload, config: config, now: now.addingTimeInterval(10))
  #expect(duplicate.count == 1)
  #expect(duplicate[0].name == "renamed" && duplicate[0].pinned)
  let later = now.addingTimeInterval(10 * 86400)
  let kept = try await store.prune(config, now: later)
  #expect(kept.count == 1)
  let restored = try await store.payload(item.id)
  #expect(restored.items == payload.items)
  try await store.change(item.id, pin: false)
  let expired = try await store.prune(config, now: later)
  #expect(expired.isEmpty)
  await #expect(throws: (any Error).self) { _ = try await store.payload(item.id) }
  await #expect(throws: HistoryError.self) { try await store.change(item.id, pin: true) }
}

@Test func quotaAndPrivacy() {
  var config = ClipConfig()
  config.capacityMB = 1
  let now = Date()
  var a = Clip(id: "a", date: now, text: "x", kind: .text, bytes: 1_000_000)
  let b = Clip(id: "b", date: now.addingTimeInterval(5), text: "y", kind: .text, bytes: 500000)
  #expect(config.trimmed([a, b], now: now) == [b])
  a.pinned = true
  #expect(config.trimmed([a, b], now: now) == [a])
  #expect(config.excludes("com.apple.Passwords"))
  #expect(config.excludes("com.1password.1password"))
  #expect(Clip.classify("example@example.org") == .email)
  #expect(Clip.classify("https://example.org") == .link)
  let target = PasteCheck(expected: 1234, change: 7)
  #expect(target.allows(front: 1234, current: 7, sameWindow: true))
  #expect(!target.allows(front: 9876, current: 7, sameWindow: true))
  #expect(!target.allows(front: 1234, current: 8, sameWindow: true))
  #expect(!target.allows(front: 1234, current: 7, sameWindow: false))
}

@Test @MainActor func clipboardFilters() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  for blocked in Board.blocked {
    board.clearContents()
    let safe = NSPasteboardItem()
    safe.setString("fixture", forType: .string)
    let hidden = NSPasteboardItem()
    hidden.setString("placeholder", forType: .string)
    hidden.setData(Data(), forType: .init(blocked))
    board.writeObjects([safe, hidden])
    #expect(Board.snapshot(board) == nil)
  }
  board.clearContents()
  board.setString("fixture", forType: .string)
  let payload = try #require(Board.snapshot(board))
  #expect(payload.text == "fixture")
  #expect(Board.snapshot(board, limit: 2)?.truncated == true)
  let count = Board.write(payload, board: board)
  #expect(count == board.changeCount)
  #expect(board.string(forType: .string) == "fixture")
}

@Test @MainActor func oversizedClipboardPreview() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let text = "a" + String(repeating: "\u{301}", count: 20000)
  board.setString(text, forType: .string)
  let preview = try #require(Board.snapshot(board, limit: 16))
  #expect(preview.truncated)
  #expect(preview.text.utf8.count <= 16384)
  let complete = ClipPayload(items: preview.items, text: preview.text)
  #expect(complete.fingerprint() != preview.fingerprint())
}

@Test func legacyHistoryRecency() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let now = Date()
  let a = Clip(id: "a", date: now, text: "fixture a", kind: .text, bytes: 600000)
  let b = Clip(id: "b", date: now, text: "fixture b", kind: .text, bytes: 600000)
  let c = Clip(id: "c", date: now.addingTimeInterval(-86400), text: "fixture c",
               kind: .text, bytes: 600000)
  // Nil optional keys are omitted, as in pre-recency databases.
  try await store.save(["a": a, "b": b, "c": c], scope: "clips")
  #expect(try await store.history() == [a, b, c])
  try await store.change(a.id, pin: true)
  try await store.change(c.id, name: "renamed")
  let promoted = try await store.promote(c)
  #expect(promoted.map(\.id) == ["a", "c", "b"])
  #expect(promoted[1].name == "renamed" && promoted[1].date == c.date)
  #expect(HistoryFilter.text.rows(promoted, query: "fixture", recognize: false).map(\.id)
    == ["a", "c", "b"])
  let reopened = try await Storage.open(at: root)
  #expect(try await reopened.history() == promoted)
  var quota = ClipConfig()
  quota.capacityMB = 1
  #expect(quota.trimmed(Array(promoted.dropFirst()), now: now) == [b])
  quota.days = 1
  #expect(quota.trimmed([promoted[1]], now: now.addingTimeInterval(3600)).isEmpty)
}

@Test(.privateBoard) @MainActor func historyCopyAndCancellation() async throws {
  try #require(Preferences.testSuite != nil && Board.current !== NSPasteboard.general)
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let model = Clipboard()
  model.store = store
  let now = Date()
  func value(_ text: String) -> ClipPayload {
    ClipPayload(items: [["public.utf8-plain-text": Data(text.utf8)]], text: text)
  }
  for text in ["one", "two", "three"] {
    model.entries = try await store.insert(value(text), config: ClipConfig(), now: now)
  }
  let original = model.entries
  #expect(original.map(\.text) == ["three", "two", "one"])
  let front = Frontmost()
  await model.send(original[2], action: .copy, front: front, dismiss: { Issue.record("dismiss") },
                   active: { false })
  #expect(try await store.history() == original)
  for index in [2, 1, 2] {
    await model.send(original[index], action: .copy, front: front, dismiss: {}, active: { true })
    #expect(Board.current.string(forType: .string) == original[index].text)
    #expect(model.entries.first?.id == original[index].id)
  }
  #expect(model.entries.map(\.text) == ["one", "two", "three"])
  let duplicate = try await store.insert(value("three"), config: ClipConfig(), now: now)
  #expect(duplicate.map(\.text) == ["three", "one", "two"])
  try await store.erase([original[2].id])
  #expect(try await store.promote(original[2]).map(\.text) == ["three", "two"])
}

@Test(.privateBoard) @MainActor func compatibilityCopyFinishesAfterFocusChange() async throws {
  let model = Clipboard()
  let board = Board.current
  func poll() -> Bool {
    model.consumeChange(board.changeCount, excluded: false, secure: false)
  }
  model.pauseForSelection(true)
  let first = try #require(model.pauseForSelection(false))
  Board.copy("pending")
  #expect(!poll())
  model.pauseForSelection(true)
  await first.value
  Board.copy("second session")
  #expect(!poll())
  let second = try #require(model.pauseForSelection(false))
  Board.copy("late write between polls")
  await second.value
  #expect(!poll())
  Board.copy("ordinary copy")
  #expect(poll())
}

@Test func manualCopyEvidence() {
  var session = ManualCopySession(start: 20, accountedKeys: 8)
  #expect(!session.mayHavePendingWrite(keys: 8, count: 20))
  session.accountedKeys &+= 1
  #expect(!session.mayHavePendingWrite(keys: 9, count: 20))
  #expect(session.mayHavePendingWrite(keys: 10, count: 20))
  #expect(session.mayHavePendingWrite(keys: 10, count: 21))
  session.consumed = 21
  #expect(!session.mayHavePendingWrite(keys: 10, count: 21))
  #expect(session.mayHavePendingWrite(keys: 10, count: 22))
  #expect(session.mayHavePendingWrite(keys: 11, count: 21))
}

@Test(.privateBoard) @MainActor func compatibilityResumePreservesEarlierGuard() async throws {
  let model = Clipboard()
  func poll() -> Bool {
    model.consumeChange(Board.current.changeCount, excluded: false, secure: false)
  }
  model.pauseForSelection(true)
  Board.copy("consumed")
  #expect(model.pauseForSelection(false, pendingCopy: false) == nil)
  #expect(!poll())
  Board.copy("next ordinary copy")
  #expect(poll())
  model.pauseForSelection(true)
  let pending = try #require(model.pauseForSelection(false, pendingCopy: true))
  model.pauseForSelection(true)
  model.pauseForSelection(false, pendingCopy: false)
  Board.copy("previous session")
  #expect(!poll())
  await pending.value
  Board.copy("resumed")
  #expect(poll())
}

@Test(.privateBoard) @MainActor func overlappingPromptRejectsLateCopy() async throws {
  let model = Clipboard()
  let board = Board.current
  model.pauseForSelection(true)
  let pending = try #require(model.pauseForSelection(false, pendingCopy: true))
  model.pauseForSelection(true)
  Board.copy("late previous value")
  #expect(!model.canReadSelection(changeCount: board.changeCount))
  await pending.value
  #expect(!model.canReadSelection(changeCount: board.changeCount))
  Board.copy("fresh second value")
  #expect(model.canReadSelection(changeCount: board.changeCount))
  model.pauseForSelection(false, pendingCopy: false)
  #expect(!model.canReadSelection(changeCount: board.changeCount))
}
