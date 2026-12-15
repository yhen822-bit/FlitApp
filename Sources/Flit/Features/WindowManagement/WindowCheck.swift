import AppKit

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
      for command in WindowCommand.allCases {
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

  func checkWindows(_ url: URL) async throws {
    let screens = validateScreens()
    guard AXIsProcessTrusted() else {
      print("SKIP: missing Accessibility permission")
      return
    }
    guard url.lastPathComponent == "FlitWindowFixture.app",
      Bundle(url: url)?.bundleIdentifier == "org.yhen.flit.windowfixture"
    else { return }
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    let fixture = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    defer { fixture.terminate() }
    guard fixture.bundleIdentifier == "org.yhen.flit.windowfixture",
      fixture.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else { return }
    try await Task.sleep(for: .milliseconds(800))
    let pid = fixture.processIdentifier
    guard let target = await WindowTarget(pid: pid), let original = await target.frame() else {
      print("FAIL: could not capture fixture window")
      return
    }
    var sequence: [WindowCommand] = [
      .left, .restore, .right, .maximize, .center, .maxWidth, .maxHeight,
      .top, .bottom, .topLeft, .topRight, .bottomLeft, .bottomRight, .thirdLeft, .thirdMiddle,
      .thirdRight,
    ]
    if screens.count > 1 { sequence += [.next, .left, .right, .maximize, .previous, .restore] }
    for (index, command) in sequence.enumerated() {
      guard !fixture.isTerminated, let captured = await WindowTarget(pid: pid) else { return }
      if let error = await captured.apply(command, screens: screens, options: .init()) {
        print("FAIL: \(command.id) \(error)")
        return
      }
      guard let frame = await captured.frame(), let i = ScreenArea.best(screens, for: frame) else {
        return
      }
      if index == 1 && frame != original {
        print("FAIL: restore mismatch")
        return
      }
      if let expected = screens[i].target(command, original: frame), expected != frame {
        print("FAIL: geometry mismatch \(frame) vs \(expected)")
        return
      }
      print("Window: \(command.id) display \(i), \(frame)")
    }
    print("PASS: external windows on \(screens.count) displays")
  }
}
