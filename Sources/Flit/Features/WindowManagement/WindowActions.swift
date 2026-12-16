import SwiftUI

extension WindowTarget {
  static var cycle: WindowCycle<AXUIElement>?
  private static var undo = UndoFrames<AXUIElement>()

  private func writable(_ key: String) -> Bool {
    var result = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(element, key as CFString, &result) == .success
      && result.boolValue
  }

  private func write(_ rect: CGRect, resize: Bool) -> Bool {
    var position = rect.origin
    var size = rect.size
    guard let point = AXValueCreate(.cgPoint, &position),
      let dimensions = AXValueCreate(.cgSize, &size)
    else { return false }
    func setSize() -> Bool {
      AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions) == .success
    }
    if resize { _ = setSize() }
    guard AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, point) == .success
    else { return false }
    return !resize || setSize()
  }

  private static func prune() {
    for key in Array(undo.frames.keys) {
      var role: CFTypeRef?
      if AXUIElementCopyAttributeValue(key, kAXRoleAttribute as CFString, &role)
        == .invalidUIElement
      {
        if cycle?.key == key { cycle = nil }
        undo.remove(key)
      }
    }
  }

  private static var active = Set<AXUIElement>()
  func apply(
    _ command: WindowCommand, screens: [ScreenArea], options: WindowOptions, exact: CGRect? = nil
  ) async
    -> String?
  {
    guard Self.active.insert(element).inserted else { return Strings.unsupported }
    defer { Self.active.remove(element) }
    Self.prune()
    guard stillFocused(), let original = frame(),
      let index = ScreenArea.best(screens, for: original)
    else { return Strings.missingWindow }
    let cycle = WindowCycle(previous: Self.cycle, key: element, command: command,
                            screen: screens[index], options: options, before: original)
    Self.cycle = nil
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value)
    if command == .fullScreen {
      guard writable("AXFullScreen"), let current = value as? Bool else {
        return Strings.unsupported
      }
      return AXUIElementSetAttributeValue(
        element, "AXFullScreen" as CFString,
        current ? kCFBooleanFalse : kCFBooleanTrue) == .success ? nil : Strings.unsupported
    }
    if value as? Bool == true { return Strings.unsupported }
    if let cycle {
      return await applyCycle(cycle, before: original, animate: options.animate)
    }
    let target: CGRect
    if command == .moveExact || command == .resizeExact {
      guard let exact,
        screens.contains(where: {
          $0.visible.intersects(CGRect(x: exact.midX - 12, y: exact.minY, width: 24, height: 22))
        })
      else { return Strings.unsupported }
      target = exact
    } else if command == .restore {
      guard let saved = Self.undo.frames[element] else { return Strings.noUndo }
      target = saved
    } else if command == .next || command == .previous {
      guard screens.count > 1 else { return Strings.noDisplay }
      let other = (index + (command == .next ? 1 : screens.count - 1)) % screens.count
      target = screens[index].move(original, to: screens[other], edge: options.edge)
    } else {
      guard
        let rect = screens[index].target(
          command, original: original, edge: options.edge, gap: options.gap)
      else {
        return Strings.unsupported
      }
      target = rect
    }
    let resize = original.size != target.size
    guard writable(kAXPositionAttribute), !resize || writable(kAXSizeAttribute) else {
      return Strings.unsupported
    }
    if original == target {
      if command == .restore { Self.undo.remove(element) }
      return nil
    }
    if options.animate && command != .next && command != .previous {
      await animate(from: original, to: target, resize: resize)
    }
    func matchesTarget() -> Bool { frame()?.isNear(target) == true }
    let written = write(target, resize: resize)
    var applied = written && matchesTarget()
    if !applied && ScreenArea.best(screens, for: target) != index {
      // AppKit may clamp the initial size to the source display until the move settles.
      try? await Task.sleep(for: .milliseconds(80))
      guard stillFocused() else { return Strings.missingWindow }
      applied = matchesTarget() || (write(target, resize: resize) && matchesTarget())
    }
    guard applied else {
      _ = write(original, resize: resize)
      return Strings.unsupported
    }
    Self.undo.success(element, original: original, command: command)
    return nil
  }

  private func animate(from original: CGRect, to target: CGRect, resize: Bool) async {
    for step in 1...5 {
      let progress = 1 - pow(1 - CGFloat(step) / 6, 2)
      func interpolate(_ a: CGFloat, _ b: CGFloat) -> CGFloat { round(a + (b - a) * progress) }
      let intermediate = CGRect(
        x: interpolate(original.minX, target.minX), y: interpolate(original.minY, target.minY),
        width: interpolate(original.width, target.width),
        height: interpolate(original.height, target.height))
      if !write(intermediate, resize: resize) { break }
      try? await Task.sleep(for: .milliseconds(16))
    }
  }

  private func applyCycle(_ start: WindowCycle<AXUIElement>, before: CGRect, animate: Bool) async
    -> String?
  {
    guard writable(kAXPositionAttribute), writable(kAXSizeAttribute) else {
      return Strings.unsupported
    }
    var cycle = start
    var seen = Set<CGFloat>()
    for offset in 0..<3 {
      cycle.step = start.step + offset
      guard let target = cycle.screen.target(
        cycle.command, original: before, edge: cycle.edge, gap: cycle.gap,
        step: cycle.step, widths: cycle.widths)
      else { break }
      guard seen.insert(target.width).inserted else { continue }
      if target == before {
        if start.step == 0 { Self.cycle = cycle; return nil }
        continue
      }
      if animate && offset == 0 {
        await self.animate(from: before, to: target, resize: true)
      }
      guard stillFocused() else { return Strings.missingWindow }
      guard let actual = applyAnchored(target, cycle: cycle) else {
        _ = write(before, resize: true)
        return Strings.unsupported
      }
      if actual == before && start.step > 0 { continue }
      cycle.actual = actual
      Self.cycle = cycle
      if actual != before {
        Self.undo.success(element, original: cycle.original, command: cycle.command)
      }
      return nil
    }
    // No distinct width remains. Keep the previous layout and its undo entry.
    if seen.isEmpty { return Strings.unsupported }
    Self.cycle = start
    return nil
  }

  private func applyAnchored(_ target: CGRect, cycle: WindowCycle<AXUIElement>) -> CGRect? {
    // Avoid moving a window when a narrower request resolves to its current width.
    // AppKit can limit growth to the free space below or to the right of the current origin.
    var size = target.size
    guard let dimensions = AXValueCreate(.cgSize, &size),
      AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions) == .success,
      var resized = frame()
    else { return nil }
    if resized.width < target.width || abs(resized.height - target.height) > 2 {
      guard write(target, resize: true), let adjusted = frame() else { return nil }
      resized = adjusted
    }
    guard let anchored = cycle.screen.anchored(cycle.command, size: resized.size, edge: cycle.edge),
      abs(anchored.height - target.height) <= 2,
      resized.origin == anchored.origin || write(anchored, resize: false),
      let actual = frame(), actual.isNear(anchored)
    else { return nil }
    return actual
  }
}

@MainActor
final class WindowActions {
  var restrictedTo: pid_t?
  var fixtureInput: ((WindowCommand, CGRect) -> CGRect)?
  private(set) var hud: NSPanel?
  private(set) var outstanding = 0
  private var pending: Task<Void, Never>?
  private var dismiss: Task<Void, Never>?

  func run(_ command: WindowCommand, front: Frontmost) {
    guard AXIsProcessTrusted() else {
      notify(Strings.needAccess, access: true)
      return
    }
    guard let target = front.target,
      restrictedTo == nil || restrictedTo == target.processIdentifier,
      let captured = front.window,
      let primary = NSScreen.screens.first
    else {
      notify(Strings.missingWindow)
      return
    }
    let screens = NSScreen.screens.map {
      var area = ScreenArea.fromAppKit(
        frame: $0.frame, visible: $0.visibleFrame, primaryTop: primary.frame.maxY)
      area.displayID = ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
      return area
    }
    // Serialize rapid presses across animation suspension points, preserving each capture.
    let previous = pending
    outstanding += 1
    pending = Task {
      defer { outstanding -= 1 }
      await previous?.value
      guard let window = await captured.value, !target.isTerminated,
        target.isActive || NSApp.isActive
      else {
        notify(Strings.missingWindow)
        return
      }
      if command == .minimizeAll {
        guard await window.stillFocused(), let frame = await window.frame(),
          let screen = ScreenArea.best(screens, for: frame)
        else {
          notify(Strings.missingWindow)
          return
        }
        let pids = NSWorkspace.shared.runningApplications.filter {
          $0 != .current && !$0.isTerminated
            && (restrictedTo == nil || $0.processIdentifier == restrictedTo)
        }.map(\.processIdentifier)
        let count = await WindowTarget.minimize(pids, screens: screens, index: screen)
        if count == 0 { notify(Strings.unsupported) }
        return
      }
      var exact: CGRect?
      if command == .moveExact || command == .resizeExact {
        guard let before = await window.frame() else {
          notify(Strings.missingWindow)
          return
        }
        if restrictedTo != nil, let fixtureInput {
          exact = fixtureInput(command, before)
        } else {
          exact = prompt(command, before: before)
          if NSApp.isActive && !target.isTerminated { target.activate() }
        }
        guard exact != nil, !target.isTerminated, target.isActive || NSApp.isActive else { return }
      }
      let defaults = Preferences.current
      var options = WindowOptions(
        edge: CGFloat(defaults.integer(forKey: "edge")),
        gap: CGFloat(defaults.integer(forKey: "gap")),
        animate: defaults.bool(forKey: "animate")
          && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      options.loadWidths(defaults)
      if let problem = await window.apply(command, screens: screens, options: options, exact: exact)
      {
        notify(problem)
      }
    }
  }

  func notify(_ message: String, access: Bool = false, shortcut: Bool = false) {
    dismiss?.cancel()
    hud?.orderOut(nil)
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    let view = NSHostingView(
      rootView:
        HStack(spacing: 12) {
          SymbolTile(
            symbol: shortcut ? "keyboard" : access ? "lock.fill" : "exclamationmark",
            color: shortcut ? .blue : .orange, size: 28)
          Text(message).font(.system(size: 14, weight: .medium))
          if access {
            Button(Strings.systemSettings) { ControlSettings.open() }
          }
        }.padding(.horizontal, 17).padding(.vertical, 13).flitGlass(radius: 23)
    )
    panel.contentView = view
    panel.setContentSize(view.fittingSize)
    panel.center()
    panel.orderFrontRegardless()
    hud = panel
    dismiss = Task {
      try? await Task.sleep(for: .seconds(shortcut ? 15 : (access ? 6 : 3)))
      if !Task.isCancelled { panel.orderOut(nil) }
    }
  }
}
