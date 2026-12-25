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

  func showWithoutTakingFocus() throws {
    let panel = try #require(launcher.search.window)
    panel.alphaValue = 0
    panel.ignoresMouseEvents = true
    panel.orderFrontRegardless()
    try #require(launcher.visible && panel.firstResponder === editor)
  }
}

@Test @MainActor func quicklinkFirstLoadRefreshesOpenQuery() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  let links = search.launcher.state.links
  let item = links.items[0]
  links.items = []
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  try await store.save([item.id: item], scope: "links")
  try search.showWithoutTakingFocus()
  search.replace("zq")
  try await search.waitForResults()
  try #require(search.results.rows.isEmpty)
  try await links.attach(store)
  #expect(search.results.current?.id == "link:" + item.id)
  #expect(search.editor.string == "zq")
  #expect(search.key(kVK_Space) && search.results.enteringParameter)
}

@Test @MainActor func quicklinkReturnSurvivesUnrelatedIndexChanges() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  let catalog = search.launcher.state.catalog
  // No suspension between input, Return and the catalog notifications.
  search.replace("zeta docs")
  try #require(search.key(kVK_Return))
  catalog.apps = [
    IndexedApp(id: "sample", name: "Other", version: "1", url: Bundle.main.bundleURL, terms: ["other"])
  ]
  catalog.changed?()
  catalog.changed?()
  try await search.waitForResults()
  #expect(search.results.enteringParameter && search.launcher.search.placeholderString == "term")
  #expect(search.editor.string.isEmpty)
}

@Test @MainActor func quicklinkReturnCannotFollowChangedWinner() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  let state = search.launcher.state
  search.replace("zeta")
  try #require(search.key(kVK_Return))
  var better = state.links.items[0]
  better.name = "Zeta"
  better.shortcode = nil
  state.links.items.append(better)
  state.catalog.changed?()
  try await search.waitForResults()
  #expect(search.results.current?.title == "Zeta")
  #expect(!search.results.enteringParameter && search.editor.string == "zeta")
}

@Test @MainActor func quicklinkPendingReturnRejectsReplacementWithSameName() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  let state = search.launcher.state
  search.replace("zeta docs")
  try #require(search.key(kVK_Return))
  state.links.items[0].link = #"https://example.invalid/?q={argument name="replacement"}"#
  state.catalog.changed?()
  try await search.waitForResults()
  #expect(search.results.current?.title == "Zeta Docs")
  #expect(!search.results.enteringParameter && search.editor.string == "zeta docs")
}

@Test @MainActor func quicklinkPendingReturnCancelledByInputOrComposition() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  let state = search.launcher.state
  search.replace("zeta docs")
  try #require(search.key(kVK_Return))
  state.catalog.changed?()
  search.replace("zeta website")
  try await search.waitForResults()
  #expect(search.results.current?.title == "Zeta Website" && search.results.mainSearch)
  search.replace("zeta docs")
  try #require(search.key(kVK_Return))
  state.catalog.changed?()
  search.editor.setMarkedText(
    "zeta docs", selectedRange: NSRange(location: 9, length: 0),
    replacementRange: NSRange(location: 0, length: 9))
  try await search.waitForResults()
  #expect(search.editor.hasMarkedText() && search.results.mainSearch)
  #expect(!search.key(kVK_Return) && !search.key(kVK_Space))
}

@Test @MainActor func quicklinkNewExactMatchDoesNotInheritReturn() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  let links = search.launcher.state.links
  search.replace("zeta")
  try #require(search.key(kVK_Return))
  links.items[1].shortcode = "zeta"
  links.changed?()
  try await search.waitForResults()
  #expect(search.results.current?.title == "Zeta Website")
  #expect(search.results.mainSearch && search.editor.string == "zeta")
  #expect(search.key(kVK_Space) && search.editor.string == "sample")
}

@Test @MainActor func quicklinkPendingReturnCancelledByLossOfFocus() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  search.replace("zeta")
  try #require(search.key(kVK_Return))
  search.launcher.state.catalog.changed?()
  search.launcher.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
  try await search.waitForResults()
  #expect(search.results.mainSearch && search.editor.string == "zeta")
}

@Test @MainActor func quicklinkPendingRowsCannotQueueClicks() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  search.replace("zq")
  let old = try #require(search.results.current)
  search.replace("zeta website")
  search.results.activate(old, at: 0)
  try await search.waitForResults()
  #expect(search.results.mainSearch && search.results.current?.title == "Zeta Website")
}

@Test @MainActor func quicklinkChangedTemplateInvalidatesSessionAndSpace() throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  let links = search.launcher.state.links
  search.replace("zq")
  try #require(search.key(kVK_Space))
  links.items[0].link = #"https://example.invalid/?q={argument name="new"}"#
  links.changed?()
  #expect(search.results.mainSearch && search.editor.string == "zq")
  #expect(search.results.parameterShortcut?.template.arguments.first?.name == "new")
  links.items[0].link = #"https://example.invalid/?q={argument name="bad" options=["a",,"b"]}"#
  #expect(!search.key(kVK_Space))
  links.changed?()
  #expect(search.results.parameterShortcut == nil && !search.key(kVK_Space))
}

@Test @MainActor func quicklinkPreparedIndexReplacedAfterCommit() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let links = Links()
  try await links.attach(Storage.open(at: root))
  var item = Quicklink()
  item.name = "Demo"
  item.shortcode = "Demo"
  item.link = #"https://example.org/s?&&&q={argument name="词"}"#
  links.commit([item])
  while links.busy { await Task.yield() }
  let row = try #require(links.match(" DEMO "))
  #expect(row.site?.absoluteString == "https://example.org/favicon.ico")
  #expect(links.index.entries[row.id]?.template?.arguments.first?.name == "词")
  item.link = "https://example.invalid/"
  item.shortcode = "second"
  item.iconName = "link"
  links.commit([item])
  while links.busy { await Task.yield() }
  #expect(links.match("demo") == nil && links.match("second")?.id == row.id)
  #expect(links.rows.first?.site == nil)
  #expect(links.index.entries[row.id]?.template?.arguments.isEmpty == true)
  item.hidden = true
  links.commit([item])
  while links.busy { await Task.yield() }
  #expect(links.match("second") == nil && links.rows.isEmpty && links.index.entries.isEmpty)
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

@Test @MainActor func quicklinkLastCharacterSurvivesRefreshAndRecomposition() async throws {
  let search = try LinkSearch()
  defer { search.launcher.hide() }
  try search.showWithoutTakingFocus()
  let catalog = search.launcher.state.catalog
  catalog.apps = (0..<500).map { i in
    IndexedApp(id: "org.example.zeta\(i)", name: "Zeta \(i)", version: "1",
      url: Bundle.main.bundleURL, terms: ["zeta", "中文"])
  }
  for _ in 0..<5 {
    search.replace("z")
    catalog.changed?()
    search.editor.insertText("q", replacementRange: search.editor.selectedRange())
    catalog.changed?()
    try await Task.sleep(for: .milliseconds(30))
    try #require(search.results.rows.map(\.id) == ["link:Zeta Docs"])
    #expect(search.results.parameterShortcut?.query == "zq")
    #expect(search.results.mainSearch && search.editor.string == "zq")
    search.editor.deleteBackward(nil)
    try await search.waitForResults()
    #expect(search.results.parameterShortcut == nil && search.results.rows.count >= 500)
    search.editor.setMarkedText(
      "zhong", selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: 0, length: 1))
    try #require(search.editor.hasMarkedText())
    search.editor.insertText("中文", replacementRange: search.editor.markedRange())
    try await search.waitForResults()
    #expect(search.editor.string == "中文" && search.results.rows.count >= 500)
  }
}
