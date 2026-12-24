import AppKit
import Carbon.HIToolbox

extension Launcher {
  // Automated runs target this application's event queue only. Manual runs wait for
  // Carbon to deliver a registered combination from the user's keyboard.
  private func trigger(
    _ name: String, shortcut: Shortcut, fixture: NSRunningApplication,
    prompt: String?
  ) async throws -> Bool {
    let registry = CarbonRegistry.shared
    guard fixture.isActive, let normal = registry.action else { return false }
    var received = false
    registry.action = { binding in
      guard binding == name, !received, fixture.isActive else { return }
      received = true
      normal(binding)
    }
    defer {
      state.keys.assign(nil, to: name)
      registry.action = normal
    }
    state.keys.assign(shortcut, to: name)
    guard state.keys.error == nil, var identifier = registry.identifier(for: name) else {
      print("FAIL: register \(name)")
      return false
    }
    if let prompt {
      windowActions.notify(prompt, shortcut: true)
    } else {
      var event: EventRef?
      guard
        CreateEvent(
          nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
          GetCurrentEventTime(), EventAttributes(kEventAttributeNone), &event) == noErr,
        let event
      else { return false }
      defer { ReleaseEvent(event) }
      guard
        SetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          MemoryLayout<EventHotKeyID>.size, &identifier) == noErr,
        SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr
      else { return false }
    }
    let deadline = ContinuousClock.now + .seconds(prompt == nil ? 2 : 15)
    while !received && fixture.isActive && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    if prompt != nil { windowActions.hud?.orderOut(nil) }
    return received
  }

  func checkWindowHotkeys(fixture: NSRunningApplication, screens: [ScreenArea], manual: Bool)
    async throws
  {
    guard Preferences.testSuite != nil, screens.count >= 2,
      let target = await WindowTarget(pid: fixture.processIdentifier)
    else {
      print("SKIP: two screens and an accessible test window required")
      return
    }
    let shortcut = Shortcut(
      code: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey),
      label: "K")
    let sequence: [WindowCommand] = [
      .left, .restore, .center, .maxHeight, .maxWidth, .top, .bottom, .right,
      .topLeft, .topRight, .bottomLeft, .bottomRight, .thirdLeft, .thirdMiddle, .thirdRight,
      .sixthTL, .sixthTC, .sixthTR, .sixthBL, .sixthBC, .sixthBR,
      .fixedCenter, .reasonable, .moveExact, .resizeExact, .maximize,
      .next, .left, .right, .previous, .fullScreen, .fullScreen, .minimizeAll,
    ]
    // The swap needs a pair; it follows below over two windows of the fixture.
    guard Set(sequence) == Set(WindowCommand.supported.filter { $0 != .swapSides && !$0.isLayout })
    else { return }
    let input: (WindowCommand, CGRect) -> CGRect = { command, frame in
      var result = frame
      if command == .moveExact {
        result.origin.x += 22
        result.origin.y += 18
      } else {
        result.size = CGSize(width: 604, height: 388)
      }
      return result
    }
    windowActions.fixtureInput = input
    defer { windowActions.fixtureInput = nil }
    let defaults = Preferences.current
    defaults.set(1, forKey: "screen")
    defaults.set(8, forKey: "edge")
    defaults.set(12, forKey: "gap")
    defaults.set(true, forKey: "animate")
    var previous: CGRect?
    var full = false
    for (i, command) in sequence.enumerated() {
      guard fixture.isActive, await target.stillFocused(), let before = await target.frame(),
        let source = ScreenArea.best(screens, for: before)
      else {
        print("FAIL: fixture lost focus")
        return
      }
      let expected: CGRect?
      switch command {
      case .moveExact, .resizeExact: expected = input(command, before)
      case .restore: expected = previous
      case .previous, .next:
        let offset = command == .next ? 1 : screens.count - 1
        expected = screens[source].move(
          before, to: screens[(source + offset) % screens.count], edge: 8)
      case .fullScreen:
        expected = nil
        full.toggle()
      default: expected = screens[source].target(command, original: before, edge: 8, gap: 12)
      }
      let prompt = "\(i+1)/\(sequence.count)   \(shortcut.title)   \(command.title)"
      guard
        try await trigger(
          command.id, shortcut: shortcut, fixture: fixture, prompt: manual ? prompt : nil)
      else {
        print("FAIL: missing hotkey \(command.id)")
        return
      }
      if command == .minimizeAll {
        try await Task.sleep(for: .seconds(1))
        guard await target.fixtureMinimized(),
          CarbonRegistry.shared.identifier(for: command.id) == nil
        else {
          print("FAIL: minimize fixture")
          return
        }
        print("PASS: hotkey \(command.id)")
        continue
      }
      if command == .fullScreen {
        try await Task.sleep(for: .seconds(2))
        guard await target.fixtureFullScreen() == full else {
          print("FAIL: full screen hotkey")
          return
        }
      } else {
        guard let expected, expected != before else {
          print("FAIL: ineffective test \(command.id)")
          return
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while await target.frame() != expected && ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(150))
        guard let actual = await target.frame(), actual == expected else {
          print(
            "FAIL: \(command.id) expected \(expected), actual \(String(describing:await target.frame()))"
          )
          return
        }
        previous = before
      }
      guard fixture.isActive, front.target?.processIdentifier == fixture.processIdentifier,
        CarbonRegistry.shared.identifier(for: command.id) == nil
      else { return }
      guard !visible else {
        print("FAIL: panel did not dismiss")
        return
      }
      print("PASS: hotkey \(command.id)")
      if !manual && (command == .left || full) {
        guard let bounds = await target.frame(), let index = ScreenArea.best(screens, for: bounds),
          try await checkPanelHotkeys(fixture: fixture, shortcut: shortcut, screen: screens[index])
        else {
          print("FAIL: panel hotkeys or placement")
          return
        }
        print("PASS: launcher and history hotkeys on display \(index), fullscreen=\(full)")
      }
    }
    print("PASS: all window hotkeys (\(manual ? "manual" : "process-local events"))")
    if !manual {
      guard try await checkSwapHotkey(fixture: fixture, shortcut: shortcut, screens: screens) else { return }
      print("PASS: swap over a pair, and one restore for both")
    }
  }

  /// Two windows of the fixture put on opposite sides with hotkeys, exchanged with the swap
  /// hotkey, and both put back with one restore.
  private func checkSwapHotkey(
    fixture: NSRunningApplication, shortcut: Shortcut, screens: [ScreenArea]
  ) async throws -> Bool {
    let pid = fixture.processIdentifier
    func settled(_ target: WindowTarget, _ expected: CGRect?) async throws -> Bool {
      let deadline = ContinuousClock.now + .seconds(3)
      while await target.frame() != expected && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(25))
      }
      try await Task.sleep(for: .milliseconds(150))
      return await target.frame() == expected
    }
    guard let first = await WindowTarget(pid: pid), let original = await first.frame(),
      let start = ScreenArea.best(screens, for: original),
      let left = screens[start].target(.left, original: original, edge: 8, gap: 12),
      try await trigger(WindowCommand.left.id, shortcut: shortcut, fixture: fixture, prompt: nil),
      try await settled(first, left), fixture.isActive
    else {
      print("FAIL: swap pair, the left window")
      return false
    }
    guard await first.raiseOtherFixtureWindow(), let second = await WindowTarget(pid: pid),
      let secondOriginal = await second.frame(), await second.stillFocused(),
      let right = screens[start].target(.right, original: secondOriginal, edge: 8, gap: 12),
      try await trigger(WindowCommand.right.id, shortcut: shortcut, fixture: fixture, prompt: nil),
      try await settled(second, right), try await settled(first, left), fixture.isActive
    else {
      print("FAIL: swap pair, the right window")
      return false
    }
    // Each keeps its width and takes the other side.
    let swapped = screens[start].anchored(.left, size: right.size, edge: 8)
    let other = screens[start].anchored(.right, size: left.size, edge: 8)
    guard try await trigger(WindowCommand.swapSides.id, shortcut: shortcut, fixture: fixture, prompt: nil),
      try await settled(second, swapped), try await settled(first, other), await second.stillFocused()
    else {
      print("FAIL: swap hotkey: \(String(describing: await second.frame())) and \(String(describing: await first.frame()))")
      return false
    }
    guard try await trigger(WindowCommand.restore.id, shortcut: shortcut, fixture: fixture, prompt: nil),
      try await settled(second, secondOriginal), try await settled(first, original)
    else {
      print("FAIL: one restore for both: \(String(describing: await second.frame())) and \(String(describing: await first.frame()))")
      return false
    }
    return true
  }

  private func checkPanelHotkeys(
    fixture: NSRunningApplication, shortcut: Shortcut, screen: ScreenArea
  ) async throws -> Bool {
    guard let primary = NSScreen.screens.first else { return false }
    for name in ["launcher", "history"] {
      guard try await trigger(name, shortcut: shortcut, fixture: fixture, prompt: nil) else {
        return false
      }
      try await Task.sleep(for: .milliseconds(350))
      guard let panel = search.window, panel.isVisible, panel.isKeyWindow, panel.isOnActiveSpace,
        let display = panel.screen, display.visibleFrame.contains(panel.frame),
        ScreenArea.flip(display.frame, primaryTop: primary.frame.maxY) == screen.frame,
        abs(panel.frame.midX - display.visibleFrame.midX) <= 1,
        results.history == (name == "history"), search.currentEditor() != nil,
        fixture.isActive, front.target?.processIdentifier == fixture.processIdentifier
      else {
        hide()
        return false
      }
    }
    // The next window hotkey must act on the captured window and dismiss the panel.
    return true
  }
}

extension WindowTarget {
  func fixtureMinimized() -> Bool {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &value)
    return value as? Bool == true
  }
}

extension Launcher {
  func checkApplicationShortcut(_ url: URL) async throws {
    let app = IndexedApp(
      id: "org.yhen.flit.windowfixture", name: "Fixture", version: "1", url: url, terms: [])
    guard Preferences.testSuite != nil, app.running == nil else { throw HistoryError.removed }
    state.catalog.apps.append(app)
    let key = Shortcut(
      code: UInt32(kVK_F16), modifiers: 0,
      label: "F16")
    state.keys.assign(key, to: app.binding)
    defer {
      state.keys.assign(nil, to: app.binding)
      app.running?.terminate()
    }
    guard let id = CarbonRegistry.shared.identifier(for: app.binding) else {
      throw HistoryError.removed
    }
    for hide in [false, true, false] {
      var identifier = id
      var ref: EventRef?
      guard
        CreateEvent(
          nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
          GetCurrentEventTime(), EventAttributes(kEventAttributeNone), &ref) == noErr,
        let event = ref
      else { throw HistoryError.removed }
      defer { ReleaseEvent(event) }
      guard
        SetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          MemoryLayout<EventHotKeyID>.size, &identifier) == noErr,
        SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr
      else { throw HistoryError.removed }
      let deadline = ContinuousClock.now + .seconds(5)
      while ContinuousClock.now < deadline {
        if let process = app.running, process.isHidden == hide, process.isActive != hide { break }
        try await Task.sleep(for: .milliseconds(50))
      }
      guard let process = app.running, process.isHidden == hide, process.isActive != hide else {
        print("FAIL: app toggle hidden=\(hide)")
        throw HistoryError.removed
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    print("PASS: application shortcut launch, hide and reactivate")
  }
}
