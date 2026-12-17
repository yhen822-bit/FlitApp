import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

@MainActor
private struct LinkSearch {
  let launcher: Launcher
  let editor: NSTextView
  var results: Results { launcher.results }

  init() throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let state = AppState()
    var item = Quicklink()
    item.name = "Zeta Docs"
    item.shortcode = "ZQ"
    item.link =
      #"https://example.org/?q={argument name="term"}"#
      + #"&lang={argument name="lang" default="zh" options=["zh","en"]}"#
    var other = item
    other.name = "Zeta Website"
    other.shortcode = nil
    other.link = #"https://example.org/?q={argument name="query" default="sample"}&c={clipboard}"#
    state.links.items = [item, other]
    launcher = Launcher(state: state)
    let field = launcher.search
    let panel = try #require(field.window)
    try #require(panel.makeFirstResponder(field))
    editor = try #require(field.currentEditor() as? NSTextView)
  }

  func replace(_ text: String) {
    editor.insertText(
      text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }

  func key(_ code: Int, flags: NSEvent.ModifierFlags = []) -> Bool {
    let text = code == kVK_Space ? " " : ""
    return launcher.handle(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: editor.window!.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))!)
  }

  func waitForResults() async throws {
    let revision = results.scrollRevision
    for _ in 0..<100 where revision == results.scrollRevision {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(revision != results.scrollRevision)
  }
}

@Test @MainActor func quicklinkSpaceFastShortcodeAndParameters() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  search.replace(" z")
  search.editor.insertText("q", replacementRange: search.editor.selectedRange())
  try #require(search.key(kVK_Space))
  #expect(search.results.enteringParameter && search.editor.string.isEmpty)
  #expect(search.launcher.search.placeholderString == "term")
  search.editor.insertText("a", replacementRange: search.editor.selectedRange())
  #expect(!search.key(kVK_Space))
  search.editor.insertText(" b", replacementRange: search.editor.selectedRange())
  try #require(search.key(kVK_Tab))
  #expect(search.editor.string == "zh")
  #expect(search.key(kVK_DownArrow))
  #expect(search.editor.string == "en")
  try #require(search.key(kVK_Tab, flags: .shift))
  await Task.yield()
  #expect(search.editor.string == "a b")
  #expect(search.results.current?.subtitle == "a b")
  #expect(search.key(kVK_Escape))
  #expect(search.results.mainSearch && search.editor.string == " zq")
  #expect(search.results.current?.title == "Zeta Docs")
}

@Test @MainActor func quicklinkSpaceNeedsExplicitNavigation() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  search.replace("zeta")
  try await search.waitForResults()
  #expect(search.results.rows.map(\.title) == ["Zeta Docs", "Zeta Website"])
  #expect(search.results.parameterShortcut == nil && !search.key(kVK_Space))
  #expect(search.key(kVK_DownArrow))
  #expect(search.results.parameterShortcut?.item.name == "Zeta Website")
  try #require(search.key(kVK_Space))
  #expect(search.editor.string == "sample" && search.editor.selectedRange().length == 6)
  // A newly added match changes the row index while the form is open.
  var added = Quicklink()
  added.name = "Zeta"
  added.link = "https://example.org/"
  search.launcher.state.links.items.append(added)
  #expect(search.key(kVK_Escape))
  try await search.waitForResults()
  #expect(search.results.selection.index == 2)
  #expect(search.results.current?.title == "Zeta Website" && search.editor.string == "zeta")
  #expect(search.results.parameterShortcut?.item.name == "Zeta Website")
  #expect(search.key(kVK_UpArrow))
  #expect(search.editor.selectedRange() == NSRange(location: 4, length: 0))
  try #require(search.key(kVK_Space))
  #expect(search.launcher.search.placeholderString == "term")
}

@Test @MainActor func quicklinkSpaceFollowsSectionJumps() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  search.launcher.state.catalog.apps = [
    IndexedApp(
      id: "example.test", name: "Zeta", version: "1", url: Bundle.main.bundleURL, terms: ["zeta"])
  ]
  search.replace("zeta")
  try await search.waitForResults()
  #expect(search.results.current?.title == "Zeta")
  #expect(search.key(kVK_DownArrow, flags: .command))
  #expect(search.results.parameterShortcut?.item.name == "Zeta Docs")
  #expect(search.key(kVK_UpArrow, flags: .command))
  #expect(search.results.parameterShortcut == nil && !search.key(kVK_Space))
  #expect(search.key(kVK_DownArrow, flags: .command))
  try #require(search.key(kVK_Space))
  #expect(search.results.enteringParameter)
}

@Test @MainActor func quicklinkSpaceDoesNotUseStaleRows() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  search.replace("zq")
  try #require(search.results.parameterShortcut != nil)
  search.replace("zeta")
  // The old shortcode row is still on screen until the new search completes.
  #expect(search.results.current?.title == "Zeta Docs")
  #expect(search.key(kVK_DownArrow))
  #expect(!search.key(kVK_Space))
  try await search.waitForResults()
  #expect(!search.key(kVK_Space))
  #expect(search.key(kVK_UpArrow))
  #expect(search.results.parameterShortcut?.item.name == "Zeta Docs")
  search.replace("zeta docs")
  #expect(!search.key(kVK_Space))
  try await search.waitForResults()
  #expect(search.results.rows.count == 1 && !search.key(kVK_Space))
  let row = try #require(search.results.current)
  search.results.activate(row, at: 0)
  #expect(search.results.enteringParameter)
  #expect(search.launcher.search.placeholderString == "term")
}

@Test @MainActor func quicklinkSpaceRespectsEditingAndComposition() throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  search.replace("Zq")
  try #require(search.results.parameterShortcut != nil)
  for flag: NSEvent.ModifierFlags in [.control, .shift, .command, .option, .function] {
    #expect(!search.key(kVK_Space, flags: flag))
  }
  search.editor.setSelectedRange(NSRange(location: 1, length: 0))
  #expect(!search.key(kVK_Space))
  search.editor.setSelectedRange(NSRange(location: 0, length: 2))
  #expect(!search.key(kVK_Space))
  search.editor.setMarkedText(
    "zq", selectedRange: NSRange(location: 2, length: 0),
    replacementRange: search.editor.selectedRange())
  try #require(search.editor.hasMarkedText())
  #expect(search.results.parameterShortcut != nil && !search.key(kVK_Space))
  #expect(!search.key(kVK_Return) && !search.key(kVK_DownArrow))
  search.editor.insertText("中文", replacementRange: search.editor.markedRange())
  #expect(search.results.mainSearch && search.editor.string == "中文")
}

@Test @MainActor func quicklinkSpaceRejectsHiddenAndNonArgumentLinks() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  let links = search.launcher.state.links
  search.replace("zq")
  try #require(search.results.parameterShortcut != nil)
  links.items[0].hidden = true
  #expect(!search.key(kVK_Space))
  search.launcher.update()
  try await search.waitForResults()
  #expect(search.results.rows.isEmpty && !search.key(kVK_Space))
  links.items[0].hidden = false
  for template in ["https://example.org/", "https://example.org/?q={clipboard}", "{invalid}"] {
    links.items[0].link = template
    search.launcher.update()
    #expect(search.results.current?.title == "Zeta Docs")
    #expect(search.results.parameterShortcut == nil && !search.key(kVK_Space))
    #expect(search.key(kVK_UpArrow) && !search.key(kVK_Space))
  }
}

@Test @MainActor func quicklinkSpaceStaysInMainSearch() throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  search.replace("zq")
  #expect(search.key(kVK_ANSI_K, flags: .command))
  try #require(search.results.actionMode)
  search.replace("zq")
  #expect(!search.key(kVK_Space))
  #expect(search.key(kVK_Escape) && search.key(kVK_Escape))
  try #require(search.results.mainSearch && search.results.parameterShortcut != nil)
  search.results.history = true
  #expect(!search.key(kVK_Space))
  search.results.renaming = true
  #expect(!search.key(kVK_Space))
}
