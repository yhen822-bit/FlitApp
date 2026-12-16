import AppKit

extension WindowCommand {
  func exactFrame(_ values: [String], original: CGRect) -> CGRect? {
    guard values.count == 2, let first = Int(values[0]), let second = Int(values[1]),
      (-100000...100000).contains(first), (-100000...100000).contains(second)
    else { return nil }
    var result = original
    switch self {
    case .moveExact: result.origin = CGPoint(x: first, y: second)
    case .resizeExact:
      guard first > 0 && second > 0 else { return nil }
      result.size = CGSize(width: first, height: second)
    default: return nil
    }
    return result
  }
}

extension WindowActions {
  func prompt(_ command: WindowCommand, before: CGRect) -> CGRect? {
    let move = command == .moveExact
    let alert = NSAlert()
    alert.messageText = command.title
    alert.informativeText = move ? Strings.positionHint : Strings.sizeHint
    let labels = move ? ["X", "Y"] : Strings.dimensions
    let values = move ? [before.minX, before.minY] : [before.width, before.height]
    let fields = values.map { NSTextField(string: String(Int($0.rounded()))) }
    let stack = NSStackView()
    stack.orientation = .horizontal
    stack.spacing = 10
    for index in fields.indices {
      stack.addArrangedSubview(NSTextField(labelWithString: labels[index]))
      fields[index].controlSize = .large
      fields[index].bezelStyle = .roundedBezel
      fields[index].setAccessibilityLabel(labels[index])
      fields[index].widthAnchor.constraint(equalToConstant: 90).isActive = true
      stack.addArrangedSubview(fields[index])
    }
    stack.setFrameSize(stack.fittingSize)
    alert.accessoryView = stack
    alert.addButton(withTitle: Strings.applyFrame)
    alert.addButton(withTitle: Strings.cancel)
    alert.window.initialFirstResponder = fields[0]
    fields[0].nextKeyView = fields[1]
    NSApp.activate()
    while alert.runModal() == .alertFirstButtonReturn {
      if let frame = command.exactFrame(fields.map(\.stringValue), original: before) {
        return frame
      }
      NSSound.beep()
      fields[0].selectText(nil)
    }
    return nil
  }
}

extension WindowTarget {
  static func minimize(_ pids: [pid_t], screens: [ScreenArea], index: Int) async -> Int {
    cycle = nil
    var count = 0
    for pid in pids {
      if Task.isCancelled { break }
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 0.2)
      var windows: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
        let list = windows as? [AXUIElement]
      else { continue }
      for window in list {
        AXUIElementSetMessagingTimeout(window, 0.2)
        func attribute(_ key: String) -> CFTypeRef? {
          var value: CFTypeRef?
          AXUIElementCopyAttributeValue(window, key as CFString, &value)
          return value
        }
        var writable = DarwinBoolean(false)
        guard
          AXUIElementIsAttributeSettable(window, kAXMinimizedAttribute as CFString, &writable)
            == .success,
          writable.boolValue, attribute(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
          attribute(kAXMinimizedAttribute) as? Bool == false,
          attribute("AXFullScreen") as? Bool != true,
          let bounds = frame(of: window), ScreenArea.best(screens, for: bounds) == index,
          screens[index].frame.intersects(bounds)
        else { continue }
        if AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
          == .success
        {
          count += 1
        }
      }
      await Task.yield()
    }
    return count
  }
}
