import Carbon.HIToolbox
import SwiftUI
import Testing

@testable import Flit

@MainActor @Suite(.serialized)
struct SelectionIntegrationTests {
  private func names(_ row: [SelectionUICommand]) -> [String] {
    row.map { $0.actionID ?? String(describing: $0) }
  }

  private func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    print("WAIT FAILED at \(file):\(line)")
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
    let math = try #require(host.toolbar.state)
    #expect(math.result == .value("7", canReplace: true))
    // 复制原文 comes first, then the answer with its cells, and 更多 last: no
    // duplicate 计算 cell, no QR code, and Return starts on the answer's own cell.
    #expect(names(math.row) == ["original", "expand", "copy", "replace", "more"])
    #expect(math.index == 1 && math.layout.width < 190)
    #expect(host.route("selection.key." + String(kVK_RightArrow)))
    #expect(host.route("selection.key." + String(kVK_Return)))
    try await waitFor { !host.visible }
    #expect(board.changeCount > before && board.string(forType: .string) == "7")
    #expect(Board.ownCount == board.changeCount)
    // Plain text keeps the generic row only.
    await source.set(text: "今天的会议纪要请见附件三")
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let plain = try #require(host.toolbar.state)
    #expect(plain.result == .idle && names(plain.row) == ["original", "more"])
    #expect(plain.overflow.contains { $0.id == "translate" })
    #expect(!plain.overflow.contains { $0.id == SelectionTools.Action.calculate.id })
    #expect(host.route(escape))
    // Foreign prose leads with an on-device translation, but Return still copies the original.
    let sentence = "The quick brown fox jumps over the lazy dog"
    await source.set(text: sentence)
    let beforeTranslation = board.changeCount
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let foreign = try #require(host.toolbar.state)
    #expect(foreign.result == .hint("英语 → 简体中文", .action("translate")))
    #expect(names(foreign.row) == ["original", "translate", "more"])
    #expect(foreign.index == 0)
    #expect(host.route("selection.key." + String(kVK_Return)))
    try await waitFor { !host.visible }
    #expect(board.changeCount > beforeTranslation && board.string(forType: .string) == sentence)
    // One known English word, as a double-click selects it, leads with the same
    // cell. Return still copies the original, and the request translates from
    // English rather than from whatever language the recognizer would guess.
    await source.set(text: "performance")
    let beforeWord = board.changeCount
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let word = try #require(host.toolbar.state)
    #expect(word.result == .hint("英语 → 简体中文", .action("translate")))
    #expect(names(word.row) == ["original", "translate", "more"] && word.index == 0)
    #expect(host.route("selection.key." + String(kVK_Return)))
    try await waitFor { !host.visible }
    #expect(board.changeCount == beforeWord + 1 && board.string(forType: .string) == "performance")
    // Without language packs the panel's translation host answers at once and
    // clears the request, so catch it as the answer arrives rather than by polling.
    var requested: SelectionServicesTranslation?
    let receive = host.toolbar.receive
    host.toolbar.receive = { id, result in
      requested = host.toolbar.request
      receive(id, result)
    }
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    #expect(host.route("selection.key." + String(kVK_RightArrow)))
    #expect(host.route("selection.key." + String(kVK_Return)))
    try await waitFor { requested != nil || host.toolbar.request != nil }
    let translation = try #require(requested ?? host.toolbar.request)
    #expect(translation.source == Locale.Language(identifier: "en"))
    #expect(translation.target == Locale.Language(identifier: "zh-Hans"))
    #expect(board.changeCount == beforeWord + 1)
    host.cancel()
    host.toolbar.receive = receive
    // English is not foreign to an English target, and a hidden translation cell
    // is not offered; the word then keeps the generic row.
    host.preferences.targetLanguage = "en"
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let native = try #require(host.toolbar.state)
    #expect(native.result == .idle && names(native.row) == ["original", "more"])
    host.preferences.targetLanguage = "zh-Hans"
    host.preferences.hidden = ["translate"]
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let unoffered = try #require(host.toolbar.state)
    #expect(unoffered.result == .idle && names(unoffered.row) == ["original", "more"])
    #expect(!unoffered.controls.contains { $0.actionID == "translate" })
    host.preferences.hidden = []
    // A word the system list does not know gets no language and no cell.
    await source.set(text: "perfomance")
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let unknown = try #require(host.toolbar.state)
    #expect(unknown.result == .idle && names(unknown.row) == ["original", "more"])
    #expect(unknown.overflow.contains { $0.id == "translate" })
    #expect(host.route(escape))
    // Conversions that would return the same text are not offered at all.
    await source.set(text: "HELLO WORLD")
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let shouted = try #require(host.toolbar.state)
    #expect(!shouted.actions.contains { $0.id == SelectionTools.Action.uppercase.id })
    #expect(shouted.actions.contains { $0.id == SelectionTools.Action.lowercase.id })
    #expect(names(shouted.row) == ["original", "translate", "more"])
    #expect(host.route(escape))
    // Hiding the action behind a result hides the result with its copy and replace
    // cells, for arithmetic and units alike; Return still copies the original.
    host.preferences.hidden = [
      SelectionTools.Action.calculate.id, SelectionTools.Action.convertUnits.id,
      SelectionTools.Action.rgb.id, SelectionTools.Action.prettyJSON.id,
    ]
    for (text, action) in [
      ("3+4", SelectionTools.Action.calculate), ("199打8.5折", .calculate), ("2 km", .convertUnits),
      ("#FF8800", .rgb), ("{\"name\":\"Flit\"}", .prettyJSON),
    ] {
      await source.set(text: text)
      let beforeHidden = board.changeCount
      _ = host.route(shortcut)
      try await waitFor { host.visible }
      let hidden = try #require(host.toolbar.state)
      #expect(hidden.result == .idle && hidden.swatch == nil, "for \(text)")
      #expect(names(hidden.row) == ["original", "more"], "for \(text)")
      #expect(!hidden.controls.contains(.copy) && !hidden.controls.contains(.replace), "for \(text)")
      #expect(!hidden.actions.contains { $0.id == action.id }, "for \(text)")
      #expect(host.route("selection.key." + String(kVK_Return)))
      try await waitFor { !host.visible }
      #expect(board.changeCount == beforeHidden + 1 && board.string(forType: .string) == text)
    }
    host.preferences.hidden = []
    await source.set(text: "2 km")
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let units = try #require(host.toolbar.state)
    #expect(units.result == .value("2000 m", canReplace: true) && names(units.row) == [
      "original", "expand", "copy", "replace", SelectionTools.Action.convertUnits.id, "more",
    ])
    #expect(host.route(escape))
    // A customized order ranks the contextual actions; hidden ones disappear.
    await source.set(text: "1700000000")
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    #expect(host.toolbar.state?.featured == [SelectionTools.Action.milliseconds.id, SelectionTools.Action.utc.id])
    #expect(host.route(escape))
    host.preferences.order = [SelectionTools.Action.utc.id] + host.catalog.map(\.id)
    host.preferences.hidden = [SelectionTools.Action.milliseconds.id]
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    let ordered = try #require(host.toolbar.state)
    #expect(ordered.featured == [SelectionTools.Action.utc.id])
    #expect(!ordered.actions.contains { $0.id == SelectionTools.Action.milliseconds.id })
    #expect(host.route(escape))
    host.preferences = SelectionPreferences()
    // Multi-line prose gets the practical cleanups between 复制原文 and 更多.
    await source.set(text: "划词工具栏在选中文字后显示，\n首排固定复制原文与更多操作，\n中间只保留与内容相关的动作。\n\n   不强行填满，   也不重复。\n无可靠推荐时只保留通用项。")
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    #expect(names(host.toolbar.state?.row ?? []) == [
      "original", SelectionTools.Action.mergeLines.id, SelectionTools.Action.cleanWhitespace.id, "more",
    ])
    #expect(host.toolbar.state?.result == .idle)
    #expect(host.route(escape))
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
    // Read-only text still gets the local answer: the address shows its host.
    try await waitFor {
      host.toolbar.state?.result == .value("example.invalid", canReplace: false)
    }
    #expect(names(host.toolbar.state?.row ?? []) == ["original", "expand", "copy", "more"])
    host.run(.action(SelectionTools.Action.openURL.id))
    #expect(board.changeCount == copied && opened.count == 1)
    #expect(host.toolbar.state?.controls.contains(.replace) == false)
    host.run(.action(SelectionTools.Action.qr.id))
    host.cancel()
    host.preferences.hidden = [SelectionTools.Action.convertUnits.id]
    _ = host.route(shortcut)
    try await waitFor { host.visible }
    board.clearContents()
    board.setString("2 km", forType: .string)
    host.run(.action("manual"))
    // With the conversion hidden, read-only text only offers itself; no unit result.
    try await waitFor { host.toolbar.state?.result == .value("2 km", canReplace: false) }
    #expect(names(host.toolbar.state?.row ?? []) == ["original", "expand", "copy", "more"])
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
