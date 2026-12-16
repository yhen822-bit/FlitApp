import AppKit
import Carbon.HIToolbox

extension WindowActions {
  @MainActor
  func validateScreens() -> [ScreenArea] {
    guard let primary = NSScreen.screens.first else { return [] }
    let areas = NSScreen.screens.map {
      ScreenArea.fromAppKit(
        frame: $0.frame, visible: $0.visibleFrame, primaryTop: primary.frame.maxY)
    }
    for area in areas {
      let original = area.visible.insetBy(dx: 100, dy: 100)
      for command in WindowCommand.supported {
        if let frame = area.target(command, original: original) {
          precondition(area.visible.contains(frame))
        }
      }
      for other in areas {
        precondition(other.visible.contains(area.move(original, to: other)))
      }
      print("Screen AX: \(area.frame), usable: \(area.visible)")
    }
    return areas
  }

  func checkWindows(_ url: URL, launcher: Launcher, store: Storage) async throws {
    let screens = validateScreens()
    let dialogs = CommandLine.arguments.contains("--check-dialogs")
    guard dialogs || AXIsProcessTrusted() else {
      print("SKIP: missing Accessibility permission")
      return
    }
    guard url.lastPathComponent == "FlitWindowFixture.app",
      Bundle(url: url)?.bundleIdentifier == "org.yhen.flit.windowfixture"
    else { return }
    if CommandLine.arguments.contains("--check-app") {
      try await launcher.checkApplicationShortcut(url.standardizedFileURL)
      return
    }
    let config = NSWorkspace.OpenConfiguration()
    config.environment = [
      "FLIT_TEST_BOARD": Board.current.name.rawValue, "FLIT_TEST_ROOT": store.root.path,
    ]
    let constrained = CommandLine.arguments.contains("--check-min-width")
    if constrained, let primary = screens.first {
      config.environment["FLIT_MIN_WIDTH"] = String(Int(primary.visible.width * 0.55))
    }
    let manual = CommandLine.arguments.contains("--manual-hotkeys")
    if manual { config.environment["FLIT_MANUAL_KEYS"] = "1" }
    config.createsNewApplicationInstance = true
    let fixture = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    defer { fixture.terminate() }
    guard fixture.bundleIdentifier == "org.yhen.flit.windowfixture",
      fixture.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return }
    try await Task.sleep(for: .milliseconds(800))
    restrictedTo = fixture.processIdentifier
    defer { restrictedTo = nil }
    if manual || CommandLine.arguments.contains("--check-hotkeys") {
      try await launcher.checkWindowHotkeys(fixture: fixture, screens: screens, manual: manual)
      return
    }
    if dialogs {
      try await launcher.checkDialogs(fixture: fixture, store: store)
      return
    }
    let pid = fixture.processIdentifier
    guard let target = await WindowTarget(pid: pid), let original = await target.frame() else {
      print("FAIL: could not capture fixture window")
      return
    }
    if constrained || CommandLine.arguments.contains("--check-cycles") {
      guard let index = ScreenArea.best(screens, for: original) else { return }
      let screen = screens[index]
      let profiles = constrained ? [["30", "40", "80"], ["20", "30", "40"]] : [[]]
      for profile in profiles {
        var options = WindowOptions()
        if let widths = WindowWidths(profile) {
          options.sideWidths = widths
          options.centerWidths = widths
        }
        for command in [WindowCommand.left, .right, .fixedCenter] {
          for step in 0..<4 {
            let expected: CGRect?
            if constrained && (step.isMultiple(of: 2) || profile.last == "40") {
              expected = screen.anchored(command, size: CGSize(
                width: original.width, height: screen.visible.height), edge: 0)
            } else {
              expected = screen.target(command, original: original, step: constrained ? 2 : step,
                widths: WindowWidths(profile))
            }
            guard !fixture.isTerminated, let captured = await WindowTarget(pid: pid),
              let expected, await captured.apply(command, screens: screens, options: options) == nil,
              let frame = await captured.frame(), frame.isNear(expected)
            else {
              print("FAIL: \(command.id) step \(step), actual \(String(describing: await target.frame()))")
              return
            }
            print("Cycle: \(command.id) \(frame)")
          }
          guard await target.apply(.restore, screens: screens, options: .init()) == nil,
            await target.frame() == original
          else {
            print("FAIL: restore after \(command.id)")
            return
          }
        }
      }
      print("PASS: window cycles restored \(original)")
      return
    }
    guard try await launcher.checkFixture(fixture, target: target, store: store) else {
      print("FAIL: fixture activation or clipboard")
      return
    }
    var sequence: [WindowCommand] = [
      .left, .restore, .center, .restore, .maxWidth, .restore, .maxHeight, .restore, .right,
      .maximize,
      .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight, .thirdLeft, .thirdMiddle,
      .thirdRight,
    ]
    if screens.count > 1 { sequence += [.next, .left, .right, .maximize, .previous, .restore] }
    var expectedRestore: CGRect?
    for (index, command) in sequence.enumerated() {
      guard !fixture.isTerminated, let captured = await WindowTarget(pid: pid),
        let before = await captured.frame()
      else { return }
      guard let source = ScreenArea.best(screens, for: before) else { return }
      let expected: CGRect?
      switch command {
      case .restore: expected = expectedRestore
      case .next, .previous:
        let offset = command == .next ? 1 : screens.count - 1
        expected = screens[source].move(before, to: screens[(source + offset) % screens.count])
      default: expected = screens[source].target(command, original: before)
      }
      if let error = await captured.apply(command, screens: screens, options: .init()) {
        print("FAIL: \(command.id) \(error)")
        return
      }
      guard let frame = await captured.frame(), let i = ScreenArea.best(screens, for: frame) else {
        return
      }
      if index < 8 && command == .restore && frame != original {
        print("FAIL: restore mismatch")
        return
      }
      guard let expected, expected == frame else {
        print("FAIL: geometry mismatch \(frame) vs \(String(describing:expected))")
        return
      }
      expectedRestore = command == .restore ? nil : before
      print("Window: \(command.id) display \(i), \(frame)")
    }
    guard await target.raiseOtherFixtureWindow() else {
      print("FAIL: raise")
      return
    }
    try await Task.sleep(for: .milliseconds(400))
    guard let second = await WindowTarget(pid: pid), let before = await second.frame(),
      await target.apply(.left, screens: screens, options: .init()) == Strings.missingWindow,
      await second.apply(.right, screens: screens, options: .init()) == nil,
      await second.apply(.restore, screens: screens, options: .init()) == nil,
      await second.frame() == before
    else {
      print("FAIL: focus or restore")
      return
    }
    print("PASS: stale target rejected, second window restored")
    guard await second.apply(.fullScreen, screens: screens, options: .init()) == nil else {
      print("FAIL: enter full screen")
      return
    }
    try await Task.sleep(for: .seconds(2))
    guard await second.fixtureFullScreen() == true, fixture.isActive else {
      print("FAIL: full screen focus")
      return
    }
    launcher.toggle()
    try await Task.sleep(for: .milliseconds(350))
    guard let panel = launcher.search.window, panel.isOnActiveSpace, panel.isKeyWindow,
      panel.isVisible, panel.screen?.visibleFrame.contains(panel.frame) == true,
      launcher.front.target?.processIdentifier == fixture.processIdentifier, fixture.isActive,
      launcher.search.currentEditor() != nil
    else {
      print("FAIL: full screen launcher focus or placement")
      launcher.hide()
      return
    }
    launcher.hide()
    print("PASS: panel on active Space kept fixture active during native full screen")
    run(.left, front: launcher.front)
    try await checkHUD("Full screen")
    guard await second.fixtureFullScreen() == true,
      await second.apply(.left, screens: screens, options: .init()) == Strings.unsupported,
      await second.apply(.fullScreen, screens: screens, options: .init()) == nil
    else {
      print("FAIL: full screen restriction")
      return
    }
    try await Task.sleep(for: .seconds(2))
    guard await second.fixtureFullScreen() == false else {
      print("FAIL: exit full screen")
      return
    }
    print("PASS: native full screen round trip and layout rejection")
    guard await second.received("Fixed size"), let fixed = await second.frame(),
      await second.apply(.maximize, screens: screens, options: .init()) == Strings.unsupported,
      await second.frame() == fixed
    else {
      print("FAIL: fixed size")
      return
    }
    guard fixture.isActive else { return }
    launcher.front.capture()
    guard launcher.front.target?.processIdentifier == fixture.processIdentifier else { return }
    let previous = hud
    run(.maximize, front: launcher.front)
    try await checkHUD("Fixed size")
    guard hud !== previous, await second.frame() == fixed else { return }
    print("PASS: nonresizable fixture rejected without changes")
    print("PASS: external windows on \(screens.count) displays")
  }
}

extension WindowTarget {
  func raiseOtherFixtureWindow() -> Bool {
    var list: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(
        AXUIElementCreateApplication(pid), kAXWindowsAttribute as CFString, &list) == .success,
      let windows = list as? [AXUIElement],
      let other = windows.first(where: { !CFEqual($0, element) })
    else { return false }
    return AXUIElementPerformAction(other, kAXRaiseAction as CFString) == .success
  }

  func fixtureFullScreen() -> Bool? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value)
    return value as? Bool
  }

  fileprivate func received(_ title: String) -> Bool {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
    return value as? String == title
  }
}

extension Launcher {
  fileprivate func checkFixture(
    _ fixture: NSRunningApplication, target: WindowTarget, store: Storage
  ) async throws -> Bool {
    guard let url = fixture.bundleURL, let id = fixture.bundleIdentifier,
      CGPreflightPostEventAccess(), Board.current !== NSPasteboard.general
    else { return false }
    let app = IndexedApp(id: id, name: "Fixture", version: "1", url: url, terms: [])
    fixture.hide()
    try await Task.sleep(for: .milliseconds(400))
    guard !fixture.isActive else {
      print("FAIL: deactivate")
      return false
    }
    state.catalog.launch(app, query: "fixture")
    try await Task.sleep(for: .milliseconds(800))
    guard fixture.isActive, app.running?.processIdentifier == fixture.processIdentifier else {
      return false
    }
    print("PASS: existing application reactivated")
    guard
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.standardizedFileURL
        == url.standardizedFileURL
    else {
      print("FAIL: fixture handler")
      return false
    }
    var itemLink = Quicklink()
    itemLink.name = "Fixture Local File"
    itemLink.link =
      store.root.path
      + #"/{argument name="stem" default="One"} {argument name="number" default="1"}.txt"#
    itemLink.openWith = id
    state.links.items = [itemLink]
    toggle()
    search.stringValue = itemLink.name
    update()
    try await Task.sleep(for: .milliseconds(250))
    guard results.current?.id == "link:" + itemLink.id else {
      print("FAIL: link search")
      return false
    }
    guard sendTestKey(kVK_Return), search.stringValue == "One",
      sendTestKey(kVK_Tab), search.stringValue == "1", sendTestKey(kVK_Tab, shift: true),
      search.stringValue == "One", sendTestKey(kVK_Return)
    else {
      print("FAIL: parameter navigation")
      return false
    }
    try await Task.sleep(for: .milliseconds(800))
    guard await target.received("Opened local file") else {
      print(
        "FAIL: open with, mismatched path: \(await target.received("URL mismatch")), focused: \(await target.stillFocused()), running: \(NSRunningApplication.runningApplications(withBundleIdentifier:id).count)"
      )
      return false
    }
    print("PASS: Tab, reverse Tab and local path in specified application")
    let model = state.clipboard
    let board = Board.current
    try await model.start(store, front: front, board: board)
    for paused in [true, false] {
      model.config.paused = paused
      if !paused { model.config.excluded.append(id) }
      board.clearContents()
      board.setString("Ignored fixture", forType: .string)
      try await Task.sleep(for: .milliseconds(700))
      guard fixture.isActive else {
        print("FAIL: fixture lost focus")
        return false
      }
      guard model.entries.isEmpty else {
        print("FAIL: recorded while paused or excluded")
        return false
      }
    }
    model.config.excluded.removeAll { $0 == id }
    try await Task.sleep(for: .milliseconds(700))
    guard model.entries.isEmpty else {
      print("FAIL: backfill")
      return false
    }
    print("PASS: pause and exclusion without backfill")
    let string = "Flit fixture"
    let rich = NSAttributedString(
      string: string, attributes: [.font: NSFont.boldSystemFont(ofSize: 16)])
    let data = try rich.data(
      from: NSRange(location: 0, length: rich.length),
      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    let item = NSPasteboardItem()
    item.setString(string, forType: .string)
    item.setData(data, forType: .rtf)
    board.clearContents()
    board.writeObjects([item])
    try await Task.sleep(for: .milliseconds(800))
    guard let clip = model.entries.first, clip.text == string else {
      print("FAIL: poll")
      return false
    }
    for action in [ClipAction.paste, .plain] {
      guard fixture.isActive, await target.stillFocused() else {
        print("FAIL: target changed")
        return false
      }
      showHistory()
      guard front.target?.processIdentifier == fixture.processIdentifier else {
        hide()
        return false
      }
      await model.send(
        clip, action: action, front: front, dismiss: { self.hide() },
        active: { self.visible && fixture.isActive })
      try await Task.sleep(for: .milliseconds(550))
      guard await target.received(action == .paste ? "Received RTF" : "Received plain"),
        model.entries.count == 1
      else {
        print("FAIL: paste \(action)")
        return false
      }
      print("PASS: fixture received \(action), no self-recording")
    }
    for kind in [ClipKind.image, .files] {
      let root = store.root
      guard fixture.isActive, await target.stillFocused() else {
        print("FAIL: lost fixture")
        return false
      }
      board.clearContents()
      if kind == .image {
        let data = try await Task.detached {
          try Data(contentsOf: root.appending(path: "Sample.png"))
        }.value
        board.setData(data, forType: .png)
      } else {
        let items = ["One 1.txt", "第二份.txt"].map { name in
          let item = NSPasteboardItem()
          item.setString(root.appending(path: name).absoluteString, forType: .fileURL)
          return item
        }
        board.writeObjects(items)
      }
      try await Task.sleep(for: .milliseconds(800))
      guard let entry = model.entries.first, entry.kind == kind else {
        print("FAIL: media capture")
        return false
      }
      showHistory()
      defer { if visible { hide() } }
      try await Task.sleep(for: .milliseconds(200))
      guard front.target?.processIdentifier == fixture.processIdentifier,
        results.current?.id == entry.id
      else {
        print("FAIL: media selection")
        return false
      }
      let preview = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: search.window!.windowNumber,
        context: nil,
        characters: "y", charactersIgnoringModifiers: "y", isARepeat: false,
        keyCode: UInt16(kVK_ANSI_Y))!
      guard handle(preview), results.preview?.id == entry.id else {
        print("FAIL: preview")
        return false
      }
      try await Task.sleep(for: .milliseconds(300))
      guard handle(preview), results.preview == nil else { return false }
      if kind == .image {
        guard model.ocrTask == nil, entry.scanned != true, entry.ocr.isEmpty else {
          print("FAIL: unexpected OCR")
          return false
        }
        search.stringValue = "SAMPLE"
        update()
        try await Task.sleep(for: .milliseconds(200))
        guard results.rows.isEmpty else { return false }
        model.config.recognize = true
        await model.ocrTask?.value
        try await Task.sleep(for: .milliseconds(250))
        guard results.current?.id == entry.id else {
          print("FAIL: OCR search")
          return false
        }
        model.config.recognize = false
        try await Task.sleep(for: .milliseconds(200))
        guard results.rows.isEmpty else {
          print("FAIL: OCR opt-out")
          return false
        }
        print("PASS: disabled OCR, Vision search and opt-out")
        search.stringValue = ""
        update()
        try await Task.sleep(for: .milliseconds(200))
      }
      guard results.current?.id == entry.id, fixture.isActive, await target.stillFocused() else {
        return false
      }
      await model.send(
        entry, action: .paste, front: front, dismiss: { self.hide() },
        active: { self.visible && fixture.isActive })
      try await Task.sleep(for: .milliseconds(550))
      guard await target.received(kind == .image ? "Received image" : "Received files") else {
        print("FAIL: media paste")
        return false
      }
      print("PASS: preview and restore \(kind)")
    }
    return true
  }
}
