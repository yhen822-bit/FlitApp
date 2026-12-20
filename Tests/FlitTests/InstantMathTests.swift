import Carbon.HIToolbox
import SwiftUI
import Testing

@testable import Flit

private func answer(_ text: String) -> String? {
  InstantMath.evaluate(text, now: .distantPast, timeZone: .gmt).first?.value
}

@Test func instantMathExpressions() {
  for (input, value) in [
    ("0.1 + 0.2", "0.3"), ("=−(2 + .5) × -4 ÷ 2", "5"), ("8/4/2", "1"),
    ("(2+3)%", "0.05"), ("200 × 12.5％", "25"), ("15%", "0.15"),
    ("199 打 8.5 折", "169.15"), ("100 9折", "90"), ("10000 年利率 3.25%", "325"),
    ("本金5000年利率2%一年利息", "100"), ("9007199254740992+1", "9007199254740993"),
  ] {
    #expect(answer(input) == value, "\(input)")
  }
  for text in [
    "", "1", "-1", "2026-12-20", "2026/1/1", "400-123-4567", "abc+2", "1+2x", "1+2\n", "1/0",
    "2%%", "200 11折", "5000 2%利息", "5000年利率3", "2+3;exit()", "2^3",
    String(repeating: "9", count: 39) + "+1", String(repeating: "1+", count: 128) + "1",
    String(repeating: "(", count: 34) + "1+1" + String(repeating: ")", count: 34),
  ] {
    #expect(answer(text) == nil, "\(text)")
  }
}

@Test func instantPerformance() {
  let elapsed = ContinuousClock().measure {
    for _ in 0..<500 {
      _ = answer("1234.56 × (1-12.5%)")
      _ = answer(String(repeating: "9", count: 250) + "年利率")
    }
  }
  print("InstantMath 1000 evaluations \(elapsed)")
  #expect(elapsed < .seconds(3))
}

@Test func instantGrouping() {
  let name = ResultRow(id: "a", title: "1+2", subtitle: "", symbol: "", group: "A")
  let other = ResultRow(id: "b", title: "B", subtitle: "", symbol: "", group: "B")
  var alias = ResultRow(id: "c", title: "C", subtitle: "", symbol: "", group: "B")
  alias.alias = "1+2"
  #expect(InstantResults.merge([other, name], input: "1+2").map(\.title) == ["1+2", "3", "B"])
  let rows = [name, other, alias]
  #expect(InstantResults.merge(rows, input: "1+2").map(\.title) == ["C", "B", "3", "1+2"])
  #expect(InstantResults.merge(rows, input: "=1+2").map(\.title) == ["3", "1+2", "B", "C"])
  let extra = InstantResults.merge([], input: "time", providers: [
    ("clock", { _, _, _ in [("A", "1"), ("B", "2")] }),
  ])
  #expect(extra.map(\.title) == ["1", "2"])
}

@Test(.privateBoard) @MainActor func instantKeys() async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let launcher = Launcher(state: AppState())
  defer { launcher.hide() }
  let board = Board.current
  let initial = board.changeCount
  let field = launcher.search
  let panel = try #require(field.window)
  try #require(panel.makeFirstResponder(field))
  let editor = try #require(field.currentEditor() as? NSTextView)
  let results = launcher.results
  func replace(_ text: String) {
    editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }
  func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> Bool {
    launcher.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
      charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!)
  }
  func waitForSearch() async throws {
    let revision = results.scrollRevision
    for _ in 0..<100 where revision == results.scrollRevision {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(revision != results.scrollRevision)
  }
  replace("1+2")
  try await waitForSearch()
  let old = try #require(results.current)
  #expect(old.title == "3")
  #expect(!key(kVK_Space))
  #expect(key(kVK_ANSI_K, .command))
  #expect(!results.actionMode)
  replace("5+6")
  results.activate(old, at: 0)
  #expect(key(kVK_Return))
  replace("7+8")
  try await waitForSearch()
  results.activate(old, at: 0)
  #expect(board.changeCount == initial)
  editor.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0),
    replacementRange: NSRange(location: 0, length: 1))
  #expect(!key(kVK_Return))
  editor.unmarkText()
  replace("3+4")
  #expect(key(kVK_Return))
  #expect(key(kVK_Escape))
  #expect(results.rows.allSatisfy { $0.instantInput == nil })
  #expect(board.changeCount == initial)
  replace("100 × 25%")
  #expect(key(kVK_Return))
  try await waitForSearch()
  #expect(board.string(forType: .string) == "25")
  #expect(Board.ownCount == board.changeCount)
  #expect(launcher.state.catalog.ranking.history.isEmpty)
  #expect(launcher.state.clipboard.entries.isEmpty)
  replace("=1/3")
  try await waitForSearch()
  let full = try #require(answer("=1/3"))
  #expect(full.count > 30)
  #expect(results.current?.title == full)
  #expect(results.current?.subtitle == Strings.calculation)
  #expect(key(kVK_Return))
  #expect(board.string(forType: .string) == full)
  #expect(Board.ownCount == board.changeCount)
  #expect(results.rows.isEmpty && !panel.isVisible)
  #expect(launcher.state.catalog.ranking.history.isEmpty)
  #expect(launcher.state.clipboard.entries.isEmpty)
  replace("=4+5")
  try await waitForSearch()
  results.activate(try #require(results.current), at: 0)
  #expect(board.string(forType: .string) == "9")
  var item = Quicklink()
  item.name = "Fixture"
  item.shortcode = "unix"
  item.link = "https://example.org/"
  launcher.state.links.items = [item]
  replace("unix")
  #expect(results.current?.id == "link:" + item.id)
  replace("1024MiB")
  try await waitForSearch()
  #expect(key(kVK_Return))
  #expect(board.string(forType: .string) == "1 GiB")
  replace("1920x1080")
  try await waitForSearch()
  let ratio = try #require(results.current)
  #expect(ratio.title == "16:9")
  #expect(key(kVK_DownArrow))
  #expect(key(kVK_Return))
  #expect(board.string(forType: .string) == "2073600")
  replace("纽约时间")
  try await waitForSearch()
  let city = try #require(results.current)
  results.activate(ratio, at: 0)
  #expect(board.string(forType: .string) == "2073600")
  results.activate(city, at: 0)
  #expect(board.string(forType: .string) == city.title)
  #expect(launcher.state.catalog.ranking.history.isEmpty)
  launcher.state.clipboard.entries = [
    Clip(id: "fixture", date: .now, text: "1+2", kind: .text, bytes: 3)
  ]
  results.history = true
  replace("1+2")
  #expect(results.rows.allSatisfy { $0.instantInput == nil })
  try await waitForSearch()
  #expect(results.rows.map(\.id) == ["fixture"])
}

@Test @MainActor func instantPreview() async throws {
  guard let path = ProcessInfo.processInfo.environment["FLIT_INSTANT_PREVIEW"] else { return }
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let launcher = Launcher(state: AppState())
  defer { launcher.hide() }
  for (name, query) in [
    ("math", "12000 年利率 3.25%"), ("time", "2024-02-29"), ("units", "1024MiB"),
    ("resolution", "1920x1080"), ("color", "#abc"), ("city", "纽约时间"),
  ] {
    launcher.search.stringValue = query
    launcher.update()
    for _ in 0..<100 where launcher.results.current?.instantInput != query {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(launcher.results.current?.instantInput == query)
    for dark in [false, true] {
      let url = URL(fileURLWithPath: path).appending(path: name + (dark ? "-dark.png" : "-light.png"))
      try await launcher.writePreview(to: url, dark: dark)
    }
  }
}
