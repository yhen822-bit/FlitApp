import Carbon.HIToolbox
import SwiftUI
import Testing

@testable import Flit

@MainActor @Suite(.serialized)
struct SelectionIntegrationTests {
  private func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(condition())
  }

  private func fixture(_ source: SelectionFixture, storage: Preferences, web: SelectionServicesWeb)
    -> SelectionHost
  {
    let service = SelectionCaptureService(source: source) {
      SelectionContext(
        pid: 10, bundleID: "test.editor", primaryHeight: 900,
        pointer: CGPoint(x: 400, y: 380))
    }
    return SelectionHost(storage: storage, capture: service, web: web)
  }

  @Test(.privateBoard) func integration() async throws {
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let suite = "Flit.Test." + UUID().uuidString
    let storage = Preferences(try #require(UserDefaults(suiteName: suite)))
    defer { storage.defaults.removePersistentDomain(forName: suite) }
    let source = SelectionFixture()
    var opened = [URL]()
    let web = SelectionServicesWeb {
      opened.append($0)
      return true
    }
    let host = fixture(source, storage: storage, web: web)
    let app = AppState()
    host.attach(app)
    defer { host.cancel() }
    let board = Board.current
    try #require(board.name != NSPasteboard.Name.general)
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let db = try await Storage.open(at: root)
    try await app.clipboard.start(db, front: Frontmost(), board: board)
    let before = board.changeCount
    let shortcut = SelectionPreferences.shortcutName
    let escape = "selection.key." + String(kVK_Escape)
    #expect(!host.route(escape))
    await source.set(text: "3+4")
    #expect(host.route(shortcut))
    try await waitFor { host.visible }
    #expect(host.toolbar.state?.result == .value("7", canReplace: true))
    #expect(host.route("selection.key." + String(kVK_RightArrow)))
    #expect(host.route("selection.key." + String(kVK_Return)))
    try await waitFor { !host.visible }
    #expect(board.changeCount > before && board.string(forType: .string) == "7")
    #expect(Board.ownCount == board.changeCount)
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    await source.set(window: "other", text: "3+4")
    host.run(.replace)
    try await waitFor { !host.visible }
    #expect(await source.writes == 0)
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    host.run(.replace)
    try await waitFor { !host.visible }
    #expect(await source.writes == 1)
    await source.set(text: "https://example.invalid")
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    host.run(.action(SelectionTools.Action.openURL.id))
    #expect(opened.isEmpty)
    #expect(host.route(escape))
    #expect(!host.visible)
    var link = Quicklink()
    link.link = "https://example.invalid/?q={argument name=\"x\"}"
    link.name = "Fixture"
    app.links.items = [link]
    let grant = try #require(host.linkOptions.first?.id)
    host.preferences.networkEnabled = true
    host.preferences.allowedLinks = [grant]
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    #expect(opened.isEmpty)
    host.run(.action(grant))
    try await waitFor { opened.count == 1 }
    app.links.items = []
    #expect(host.preferences.allowedLinks.isEmpty)
    host.preferences.compatibilityMode = true
    await source.set(text: "", editable: false, unsupported: true)
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let previous = board.changeCount
    host.run(.action("manual"))
    try await waitFor {
      host.toolbar.state?.result == .error(SelectionServicesError.empty.localizedDescription)
    }
    #expect(board.changeCount == previous)
    board.clearContents()
    let first = NSPasteboardItem()
    let second = NSPasteboardItem()
    first.setString("first", forType: .string)
    second.setString("second", forType: .string)
    try #require(board.writeObjects([first, second]))
    let multiple = board.changeCount
    host.run(.action("manual"))
    try await waitFor {
      host.toolbar.state?.result == .error(SelectionServicesError.multipleItems.localizedDescription)
    }
    #expect(board.changeCount == multiple && opened.count == 1)
    #expect(app.clipboard.entries.isEmpty)
    board.clearContents()
    board.setString("https://example.invalid/compat", forType: .string)
    let copied = board.changeCount
    try await Task.sleep(for: .milliseconds(600))
    #expect(app.clipboard.entries.isEmpty)
    host.run(.action("manual"))
    try await waitFor {
      host.toolbar.state?.result == .value("https://example.invalid/compat", canReplace: false)
    }
    host.run(.action(SelectionTools.Action.openURL.id))
    #expect(board.changeCount == copied && opened.count == 1)
    #expect(host.toolbar.state?.controls.contains(.replace) == false)
    host.run(.action(SelectionTools.Action.qr.id))
    host.cancel()
    try await Task.sleep(for: .milliseconds(100))
    #expect(!host.visible && host.toolbar.state == nil)
    host.preferences.excludedApps = ["test.editor"]
    let restarted = fixture(source, storage: storage, web: web)
    #expect(restarted.preferences == host.preferences)
    let reads = await source.reads
    _ = restarted.route(shortcut)
    try await Task.sleep(for: .milliseconds(80))
    #expect(await source.reads == reads)
    #expect(
      storage.defaults.data(forKey: "selectionPreferences")?.range(of: Data("example.invalid".utf8))
        == nil)
    #expect(app.clipboard.entries.isEmpty)
  }

  @Test func mousePreferenceRoundTrip() throws {
    let suite = "Flit.Test." + UUID().uuidString
    let storage = Preferences(try #require(UserDefaults(suiteName: suite)))
    defer { storage.defaults.removePersistentDomain(forName: suite) }
    _ = NSApplication.shared
    let host = SelectionHost(storage: storage)
    #expect(host.preferences.enabled && !host.preferences.mouseSelection)
    #expect(!host.preferences.doubleOption && host.preferences.delayMilliseconds == 300)
    for enabled in [true, false] {
      host.preferences.mouseSelection = enabled
      let restored = SelectionHost(storage: storage)
      #expect(restored.preferences.mouseSelection == enabled)
      #expect(!restored.preferences.doubleOption)
    }
  }

  @Test func hotkeyMigration() throws {
    let suite = "Flit.Test." + UUID().uuidString
    let storage = Preferences(try #require(UserDefaults(suiteName: suite)))
    defer { storage.defaults.removePersistentDomain(forName: suite) }
    let binding = SelectionPreferences.shortcutName
    func load() -> Hotkeys {
      let keys = Hotkeys(preferences: storage) { _, _ in true }
      keys.installSelectionDefault()
      return keys
    }
    let keys = load()
    #expect(keys.values[binding] == .selection)
    keys.assign(.launcher, to: binding)
    #expect(keys.values[binding] == .selection && keys.message(for: binding) != nil)
    keys.assign(nil, to: binding)
    #expect(load().values[binding] == nil)
    storage.defaults.removeObject(forKey: "selectionShortcutInstalled")
    try storage.write(["custom": Shortcut.selection], key: "shortcuts")
    let existing = load()
    #expect(existing.values["custom"] == .selection && existing.values[binding] == nil)
  }

  @Test func localTime() async throws {
    let value = try await SelectionTools.analyze("1700000000")
    #expect(value.inlineResult?.contains(TimeZone.current.identifier) == true)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let day = try #require(calendar.date(from: DateComponents(year: 2024, month: 6, day: 1)))
    #expect(
      try await SelectionTools.perform(.seconds, on: "2024-06-01")
        == .text(String(Int(day.timeIntervalSince1970))))
  }

  @Test func screenshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["FLIT_SELECTION_PREVIEWS"] else { return }
    try #require(Preferences.testSuite != nil)
    _ = NSApplication.shared
    let app = AppState()
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    app.storage = try await Storage.open(at: root)
    app.keys.installSelectionDefault()
    app.selection.attach(app)
    app.settingsPage = .selectionTools
    app.selection.ocr("#0088ff", anchor: CGRect(x: 300, y: 400, width: 80, height: 20))
    try await waitFor { app.selection.visible }
    defer { app.selection.cancel() }
    let state = try #require(app.selection.toolbar.state)
    for dark in [false, true] {
      let suffix = dark ? "dark.png" : "light.png"
      let bar = SelectionUIBar(state: state) { _ in }
        .padding(18).background(dark ? Color(white: 0.16) : Color(white: 0.93))
      for (name, root, size) in [
        (
          "settings-", AnyView(SettingsView(state: app).defaultAppStorage(Preferences.current)),
          CGSize(width: 820, height: 670)
        ),
        (
          "toolbar-", AnyView(bar),
          CGSize(width: state.size.width + 36, height: state.size.height + 36)
        ),
      ] {
        let view = NSHostingView(rootView: root.environment(\.colorScheme, dark ? .dark : .light))
        let window = NSPanel(
          contentRect: CGRect(origin: .zero, size: size),
          styleMask: [.borderless, .nonactivatingPanel],
          backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.setContentSize(size)
        try await Task.sleep(for: .milliseconds(250))
        view.layoutSubtreeIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(
          to: URL(fileURLWithPath: dir).appending(path: name + suffix))
        #expect(!window.isVisible)
      }
    }
  }
}
