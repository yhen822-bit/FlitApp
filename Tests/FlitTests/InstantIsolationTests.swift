import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

private final class NoPower: AwakePower {
  var attempts = 0
  func acquire(_ mode: AwakeMode) -> UInt32? {
    attempts += 1
    return 1
  }
  func release(_ id: UInt32) -> Bool { true }
}

@Test func instantSharedFormats() async throws {
  for text in ["200 × (1 - 15％)", "−4 ÷ 2", "0.1+0.2", "-(3+4)/2", "7/3", "1-(-2)", "10000000000000000+1"] {
    let answer = try await SelectionTools.perform(.calculate, on: text)
    let row = try #require(InstantResults.merge([], input: text).first)
    #expect(answer == .text(row.title))
  }
  for input in ["2024-02-29T00:00:00.001Z", "2023-11-15T06:13:20.123+08:00",
                "1969-12-31T23:59:59.999Z"] {
    let time = InstantResults.merge([], input: input, timeZone: .gmt)
    try #require(time.count == 2)
    #expect(try await SelectionTools.perform(.seconds, on: input) == .text(time[0].title))
    #expect(try await SelectionTools.perform(.milliseconds, on: input) == .text(time[1].title))
  }
  for text in ["2024-02-30", "2024-13-01", "2023-02-29", "2024-2-1", "400-123-4567"] {
    #expect(InstantResults.merge([], input: text).isEmpty)
    let analysis = try await SelectionTools.analyze(text)
    #expect(analysis.kind != .expression, "\(text)")
  }
}

@Test func instantStress() {
  let now = Date(timeIntervalSince1970: 1_707_523_200)
  let inputs = ["120分钟", "12×12", "1/0", "2024-02-30", "防休眠 30m",
                "防休眠 18:00", "防休眠 0h", "恢复休眠", "今天新闻", "1700000000000"]
  var conversions = 0
  var requests = 0
  let elapsed = ContinuousClock().measure {
    for _ in 0..<200 {
      for text in inputs {
        if !InstantResults.merge([], input: text, now: now, timeZone: .gmt).isEmpty {
          conversions += 1
        }
        if AwakeRequest.parse(text, now: now) != nil { requests += 1 }
      }
    }
  }
  #expect(conversions == 400)
  #expect(requests == 800)
  print("2000 combined queries: \(elapsed)")
}

@Test(.privateBoard) @MainActor func instantInputIsolation() async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let power = NoPower()
  let state = AppState(awake: AwakeSession(power: power))
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  try await state.catalog.attach(store)
  let launcher = Launcher(state: state)
  defer { launcher.hide() }
  let field = launcher.search
  let panel = try #require(field.window)
  try #require(panel.makeFirstResponder(field))
  let editor = try #require(field.currentEditor() as? NSTextView)
  let board = Board.current
  let count = board.changeCount
  let results = launcher.results
  func type(_ text: String) {
    editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }
  func settle() async throws {
    let revision = results.scrollRevision
    for _ in 0..<200 where results.scrollRevision == revision {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(results.scrollRevision != revision)
  }
  for _ in 0..<40 {
    for input in ["防休眠 2h", "7+2", "防休眠 30m", "时间戳 1707523200"] {
      type(input)
      #expect(launcher.sendTestKey(kVK_Return))
    }
  }
  type("1920x1080")
  try await settle()
  try #require(results.current?.title == "16:9")
  #expect(launcher.sendTestKey(kVK_DownArrow))
  #expect(results.current?.title == "2073600")
  #expect(launcher.sendTestKey(kVK_UpArrow))
  #expect(results.current?.title == "16:9")
  #expect(launcher.sendTestKey(kVK_Escape))
  #expect(field.stringValue.isEmpty)
  for input in ["防休眠 30m", "1+2"] {
    type(input)
    #expect(launcher.sendTestKey(kVK_Return))
    launcher.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
    try await settle()
    launcher.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: panel))
  }
  #expect(board.changeCount == count)
  let old = try #require(results.current)
  launcher.hide()
  results.activate(old, at: 0)
  #expect(board.changeCount == count)
  #expect(power.attempts == 0)
  #expect(state.clipboard.entries.isEmpty)
  #expect(state.writes.isEmpty)
  let saved = try await store.loadRanking()
  #expect(saved.smart.choices.isEmpty && saved.history.isEmpty)
  #expect(!panel.isVisible && !panel.isKeyWindow)
}

@Test(.privateBoard) @MainActor func instantSelectionHandoff() async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let source = SelectionFixture()
  let service = SelectionCaptureService(source: source) {
    SelectionContext(pid: 10, bundleID: "example.fixture", primaryHeight: 900,
      pointer: CGPoint(x: 200, y: 200))
  }
  let host = SelectionHost(capture: service, web: SelectionServicesWeb { _ in
    Issue.record("Unexpected external action")
    return false
  })
  let power = NoPower()
  let app = AppState(awake: AwakeSession(power: power), selection: host)
  try await app.catalog.attach(store)
  let launcher = Launcher(state: app)
  host.attach(app, launcher: launcher)
  defer { host.cancel(); launcher.hide() }
  let panel = try #require(launcher.search.window)
  let board = Board.current
  try #require(board.name != .general && host.preferences.enabled)
  let initial = board.changeCount
  let shortcut = SelectionPreferences.shortcutName
  let results = launcher.results
  func route(_ key: Int) -> Bool { host.route("selection.key." + String(key)) }
  func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition())
  }
  await source.set(text: "防休眠 2h")
  #expect(host.route(shortcut))
  try await waitFor { host.visible }
  #expect(launcher.search.stringValue.isEmpty && results.rows.isEmpty)
  #expect(route(kVK_DownArrow))
  #expect(host.toolbar.state?.index == 1)
  #expect(route(kVK_UpArrow))
  #expect(host.toolbar.state?.index == 0)
  #expect(route(kVK_Escape) && !host.visible)
  await source.set(text: "731+29")
  #expect(host.route(shortcut))
  try await waitFor { host.visible }
  #expect(host.toolbar.state?.text == "760")
  #expect(launcher.search.stringValue.isEmpty && results.rows.isEmpty)
  #expect(route(kVK_RightArrow))
  await source.set(window: "other", text: "731+29")
  #expect(route(kVK_Return))
  try await waitFor { !host.visible }
  #expect(board.changeCount == initial)
  #expect(await source.writes == 0)

  #expect(host.route(shortcut))
  try await waitFor { host.visible }
  let stale = try #require(host.toolbar.session)
  launcher.beginInputSession()
  #expect(!host.visible)
  host.toolbar.update(.value("obsolete", canReplace: false), session: stale)
  #expect(host.toolbar.state == nil)
  try #require(panel.makeFirstResponder(launcher.search))
  let editor = try #require(launcher.search.currentEditor() as? NSTextView)
  func type(_ text: String) {
    editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }
  let reads = await source.reads
  type("1920x1080")
  try await waitFor { results.current?.title == "16:9" }
  #expect(host.route(shortcut))
  host.ocr("防休眠 2h", anchor: .zero)
  #expect(!route(kVK_DownArrow) && launcher.sendTestKey(kVK_DownArrow))
  #expect(results.current?.title == "2073600")
  #expect(!route(kVK_Return) && launcher.sendTestKey(kVK_Return))
  #expect(board.string(forType: .string) == "2073600")
  #expect(!launcher.ownsInput)
  let afterCopy = board.changeCount

  #expect(host.route(shortcut))
  launcher.beginInputSession()
  app.clipboard.entries = ["first", "second"].map {
    Clip(id: $0, date: .now, text: "sample " + $0, kind: .text, bytes: 12)
  }
  results.history = true
  type("sample")
  try await waitFor { results.rows.count == 2 }
  #expect(host.route(shortcut))
  #expect(!route(kVK_DownArrow) && launcher.sendTestKey(kVK_DownArrow))
  #expect(results.selection.index == 1)
  #expect(!route(kVK_UpArrow) && launcher.sendTestKey(kVK_UpArrow))
  #expect(results.selection.index == 0)
  type("first")
  #expect(!route(kVK_Return) && launcher.sendTestKey(kVK_Return))
  #expect(!route(kVK_Escape) && launcher.sendTestKey(kVK_Escape))
  try await waitFor { results.rows.count == 2 && launcher.search.stringValue.isEmpty }
  try await Task.sleep(for: .milliseconds(50))
  #expect(!host.visible && !panel.isKeyWindow && !panel.isVisible)
  #expect(await source.reads == reads)
  #expect(board.changeCount == afterCopy)
  #expect(power.attempts == 0)
  #expect(app.writes.isEmpty && app.catalog.ranking.smart.choices.isEmpty)
  let saved = try await store.loadRanking()
  #expect(saved.smart.choices.isEmpty && saved.history.isEmpty)
}

@Test func instantLocalClockAgreement() async throws {
  for input in ["2024-06-01", "2024-02-10 08:00:00.123", "1969-12-31 23:59:59.999"] {
    let row = try #require(InstantResults.merge([], input: input + "转毫秒时间戳").first)
    #expect(try await SelectionTools.perform(.milliseconds, on: input) == .text(row.title))
  }
  let ny = try #require(TimeZone(identifier: "America/New_York"))
  for invalid in ["2024-03-10 02:30:00", "2024-11-03 01:30:00"] {
    #expect(SelectionTools.timestamp(invalid, timeZone: ny) == nil)
    #expect(InstantResults.merge([], input: invalid, timeZone: ny).isEmpty)
  }
}
