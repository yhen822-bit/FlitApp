import AppKit

// Watch only Flit's own modal windows in an isolated smoke-test process.
@MainActor
private final class AlertProbe: NSObject {
  private(set) var messages: [String] = []
  private(set) var cancelled = false

  @objc private func inspect() {
    guard let modal = NSApp.modalWindow, let view = modal.contentView else { return }
    func descendants(_ view: NSView) -> [NSView] {
      [view] + view.subviews.flatMap(descendants)
    }
    let views = descendants(view)
    let labels = views.compactMap { ($0 as? NSTextField)?.stringValue }
    messages.append(labels.joined(separator: "\n"))
    if let cancel = views.compactMap({ $0 as? NSButton }).first(where: {
      $0.title == Strings.cancel && !$0.hasDestructiveAction
    }) {
      cancelled = true
      cancel.performClick(nil)
    } else {
      NSApp.abortModal()
    }
  }

  func start() -> Timer {
    let timer = Timer(
      timeInterval: 0.15, target: self, selector: #selector(inspect), userInfo: nil, repeats: true)
    RunLoop.main.add(timer, forMode: .modalPanel)
    return timer
  }
}

extension Launcher {
  func checkDialogs(fixture: NSRunningApplication, store: Storage) async throws {
    guard let id = fixture.bundleIdentifier, id == "org.yhen.flit.windowfixture",
      let url = fixture.bundleURL, fixture.isActive, Board.current !== NSPasteboard.general,
      Preferences.testSuite != nil
    else {
      print("FAIL: fixture unavailable")
      return
    }
    let indexed = IndexedApp(id: id, name: "Fixture", version: "1", url: url, terms: [])
    guard indexed.running?.processIdentifier == fixture.processIdentifier else { return }
    let probe = AlertProbe()
    let timer = probe.start()
    defer { timer.invalidate() }
    state.catalog.perform(.force, on: indexed, query: "")
    guard probe.cancelled, probe.messages.last?.contains(Strings.forceWarning) == true,
      !fixture.isTerminated
    else {
      print("FAIL: force quit cancellation")
      return
    }
    print("PASS: cancelled force quit on running fixture")
    let missing = URL(string: "flit-test-" + UUID().uuidString + "://example")!
    guard NSWorkspace.shared.urlForApplication(toOpen: missing) == nil else { return }
    state.links.open(missing, with: nil, choose: false)
    guard probe.messages.last?.contains(Strings.openLinkFailed) == true else {
      print("FAIL: missing scheme alert")
      return
    }
    print("PASS: no URL handler alert")
    let board = Board.current
    let model = state.clipboard
    let sample = "Flit fixture"
    let payload = ClipPayload(
      items: [[NSPasteboard.PasteboardType.string.rawValue: Data(sample.utf8)]], text: sample)
    _ = try await store.insert(payload, config: model.config)
    try await model.start(store, front: front, board: board)
    guard let clip = model.entries.first else { return }
    let authorized = CGPreflightPostEventAccess()
    let count = probe.messages.count
    for _ in 0..<(authorized ? 1 : 2) {
      fixture.activate()
      try await Task.sleep(for: .milliseconds(500))
      guard fixture.isActive else {
        print("FAIL: fixture inactive")
        return
      }
      showHistory()
      defer { if visible { hide() } }
      guard front.target?.processIdentifier == fixture.processIdentifier else { return }
      if authorized {
        guard let original = await front.window?.value, await original.raiseOtherFixtureWindow()
        else { return }
        try await Task.sleep(for: .milliseconds(300))
        guard !(await original.stillFocused()), fixture.isActive else {
          print("FAIL: window did not switch")
          return
        }
      }
      board.clearContents()
      await model.send(
        clip, action: .paste, front: front, dismiss: { self.hide() }, active: { self.visible })
      guard !visible, board.string(forType: .string) == sample else {
        print("FAIL: copy")
        return
      }
    }
    guard probe.messages.count == count + 1,
      probe.messages.last?.contains(authorized ? Strings.cancelledPaste : Strings.copiedOnly)
        == true
    else {
      print("FAIL: paste warning")
      return
    }
    print(
      authorized
        ? "PASS: changed window cancelled paste" : "PASS: two copies, one permission warning")
    if !AXIsProcessTrusted() {
      windowActions.run(.left, front: front)
      try await windowActions.checkHUD("Permission")
    }
    print("PASS: dialog checks")
  }
}

extension WindowActions {
  func checkHUD(_ kind: String) async throws {
    try await Task.sleep(for: .milliseconds(400))
    guard let panel = hud, panel.isVisible, panel.isOnActiveSpace, let view = panel.contentView,
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else {
      print("FAIL: HUD")
      throw HistoryError.removed
    }
    view.cacheDisplay(in: view.bounds, to: rep)
    let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
    try rep.representation(using: .png, properties: [:])?.write(to: path)
    print("\(kind) HUD: \(path.path)")
  }
}
