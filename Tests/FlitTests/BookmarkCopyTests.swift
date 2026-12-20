import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

@Test(.privateBoard) @MainActor func bookmarkCopyRoutes() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try await search.enable()
  let board = Board.current
  try #require(board !== NSPasteboard.general)
  let count = ProcessInfo.processInfo.environment["FLIT_COPY_TIMING"] == "1" ? 40 : 2
  var samples = [[Double](), [Double]()]
  for round in -2..<count {
    for route in [0, 1] {
      let direct = route == 1
      try search.showWithoutTakingFocus()
      search.results.actionMode = false
      search.replace("zeta")
      try await search.settle { search.results.rows.count == 4 }
      try #require(search.key(kVK_DownArrow) && search.key(kVK_DownArrow))
      let docs = round.isMultiple(of: 2)
      if docs { try #require(search.key(kVK_DownArrow)) }
      let url = docs ? "https://docs.example.invalid/guide" : "https://api.example.invalid/v2/reference?lang=zh"
      try #require(search.results.current?.title == (docs ? "Zeta Docs" : "Zeta API"))
      board.clearContents()
      let start = DispatchTime.now().uptimeNanoseconds
      let handled: Bool
      if direct {
        handled = search.key(kVK_Return, flags: .command)
      } else {
        handled = search.key(kVK_ANSI_K, flags: .command) && search.key(kVK_DownArrow)
          && search.key(kVK_DownArrow) && search.key(kVK_Return)
      }
      let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
      try #require(handled && !search.launcher.visible && search.opened.addresses.isEmpty)
      try #require(board.string(forType: .string) == url && Board.ownCount == board.changeCount)
      if round >= 0 { samples[route].append(elapsed) }
    }
  }
  if count > 2 { print("Bookmark copy ms, menu then direct", samples) }
}

@Test(.privateBoard) @MainActor func bookmarkCopyGuards() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try await search.enable()
  try search.showWithoutTakingFocus()
  let board = Board.current
  try #require(board !== NSPasteboard.general)
  let count = board.changeCount
  search.replace("zeta api")
  try #require(search.key(kVK_Return, flags: .command))
  try await search.settle { search.results.current?.title == "Zeta API" }
  try #require(search.key(kVK_ANSI_K, flags: .command))
  #expect(search.results.rows.map(\.alias) == [nil, nil, "⌘↵", nil])
  search.replace("copyURL")
  #expect(search.results.rows.map(\.title) == [Strings.bookmarkCopyLink])
  try #require(search.key(kVK_Escape) && search.key(kVK_Escape))
  try await search.settle { search.results.current?.title == "Zeta API" }
  search.replace("zeta docs")
  try #require(search.key(kVK_Return, flags: .command))
  try await search.settle { search.results.current?.title == "Zeta Docs" }
  let entries = search.bookmarks.index.entries
  search.bookmarks.adopt(entries.filter { $0.bookmark.title != "Zeta Docs" })
  try #require(search.key(kVK_Return, flags: .command))
  try await search.settle { search.results.rows.isEmpty }
  search.replace("zeta api")
  try await search.settle { search.results.current?.title == "Zeta API" }
  search.editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
    replacementRange: search.editor.selectedRange())
  try #require(search.editor.hasMarkedText())
  #expect(!search.key(kVK_Return, flags: .command))
  search.editor.unmarkText()
  search.replace("zeta api")
  try await search.settle { search.results.current?.title == "Zeta API" }
  let panel = try #require(search.launcher.search.window)
  let event = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
    windowNumber: panel.windowNumber, context: nil, characters: "\r",
    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
  try #require(panel.makeFirstResponder(nil))
  #expect(!search.launcher.handle(event))
  #expect(search.launcher.visible && search.opened.addresses.isEmpty && board.changeCount == count)
}

@Test(.privateBoard) @MainActor func bookmarkCopyFromMenuAndModifiedReturn() async throws {
  let search = try BookmarkSearch(chrome: true)
  defer { search.clean() }
  try await search.enable()
  try search.showWithoutTakingFocus()
  let board = Board.current
  try #require(board !== NSPasteboard.general)
  search.replace("zeta api")
  try await search.settle { search.results.current?.title == "Zeta API" }
  try #require(search.key(kVK_ANSI_K, flags: .command))
  try #require(search.key(kVK_Return, flags: .command))
  #expect(!search.launcher.visible && search.opened.addresses.isEmpty)
  #expect(board.string(forType: .string) == "https://api.example.invalid/v2/reference?lang=zh")
  let count = board.changeCount
  try search.showWithoutTakingFocus()
  search.results.actionMode = false
  search.replace("zeta docs")
  try await search.settle { search.results.current?.title == "Zeta Docs" }
  try #require(search.key(kVK_Return, flags: [.command, .shift]))
  #expect(search.opened.addresses.first?.0.absoluteString == "https://docs.example.invalid/guide")
  #expect(board.changeCount == count)
}

@Test(.privateBoard, arguments: [true, false]) @MainActor func bookmarkCopyRepeatAndResignedPanel(repeatKey: Bool) async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try await search.enable()
  try search.showWithoutTakingFocus()
  search.replace("zeta api")
  try await search.settle { search.results.current?.title == "Zeta API" }
  let panel = try #require(search.launcher.search.window)
  let board = Board.current
  try #require(board !== NSPasteboard.general)
  let count = board.changeCount
  let repeated = try #require(NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
    windowNumber: panel.windowNumber, context: nil, characters: "\r",
    charactersIgnoringModifiers: "\r", isARepeat: true, keyCode: UInt16(kVK_Return)))
  if repeatKey {
    _ = search.launcher.handle(repeated)
  } else {
    search.launcher.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    _ = search.key(kVK_Return, flags: .command)
  }
  #expect(search.launcher.visible)
  #expect(board.changeCount == count && search.opened.addresses.isEmpty)
}

@Test(.privateBoard) @MainActor func bookmarkCopyRefreshAndKeypad() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try await search.enable()
  try search.showWithoutTakingFocus()
  let board = Board.current
  try #require(board !== NSPasteboard.general)
  let count = board.changeCount
  search.replace("zeta api")
  let mirror = BookmarkFixture.entry("Zeta API", "https://mirror.example.invalid/")
  search.bookmarks.adopt([mirror])
  try #require(search.key(kVK_Return, flags: .command))
  try await search.settle { search.results.current?.subtitle == "mirror.example.invalid" }
  #expect(board.changeCount == count && search.opened.addresses.isEmpty)
  try #require(search.key(kVK_ANSI_KeypadEnter, flags: [.numericPad, .command]))
  #expect(search.opened.addresses.map { $0.0 } == [mirror.bookmark.url])
  #expect(board.changeCount == count && !search.launcher.visible)
}

@Test(.privateBoard) @MainActor func bookmarkCopyDoesNotOverrideLinkParameters() async throws {
  let search = try BookmarkSearch()
  defer { search.clean() }
  try await search.enable()
  try search.showWithoutTakingFocus()
  let board = Board.current
  try #require(board !== NSPasteboard.general)
  let count = board.changeCount
  var item = search.state.links.items[0]
  item.link = #"https://example.invalid/?q={argument name="term"}"#
  search.state.links.items = [item]
  search.replace("zw")
  try #require(search.key(kVK_Return, flags: .command))
  #expect(search.results.enteringParameter && search.launcher.visible)
  #expect(search.key(kVK_Escape) && search.editor.string == "zw")
  #expect(search.opened.addresses.isEmpty && board.changeCount == count)
}
