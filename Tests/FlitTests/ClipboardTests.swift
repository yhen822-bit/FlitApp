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
