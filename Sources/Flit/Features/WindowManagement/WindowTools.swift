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

// Like the launcher, the dialog must take keyboard focus even when macOS
// keeps the target application active. An ordinary NSAlert can leave typing
// in the target document when a cooperative activation request is declined.
@MainActor
final class FramePanel: NSPanel {
  let fields: [NSTextField]
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  init(_ command: WindowCommand, before: CGRect) {
    let move = command == .moveExact
    let labels = move ? ["X", "Y"] : Strings.dimensions
    let values = move ? [before.minX, before.minY] : [before.width, before.height]
    fields = values.map { NSTextField(string: String(Int($0.rounded()))) }
    super.init(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel],
      backing: .buffered, defer: false)
    title = command.title
    level = .floating
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    let inputs = NSStackView()
    inputs.orientation = .horizontal
    inputs.spacing = 10
    for (field, label) in zip(fields, labels) {
      inputs.addArrangedSubview(NSTextField(labelWithString: label))
      field.controlSize = .large
      field.bezelStyle = .roundedBezel
      field.setAccessibilityLabel(label)
      field.widthAnchor.constraint(equalToConstant: 96).isActive = true
      inputs.addArrangedSubview(field)
    }
    let cancel = NSButton(title: Strings.cancel, target: self, action: #selector(cancelOperation(_:)))
    cancel.keyEquivalent = "\u{1b}"
    let apply = NSButton(title: Strings.applyFrame, target: self, action: #selector(submit))
    apply.keyEquivalent = "\r"
    let buttons = NSStackView(views: [cancel, apply])
    buttons.orientation = .horizontal
    let hint = NSTextField(labelWithString: move ? Strings.positionHint : Strings.sizeHint)
    let stack = NSStackView(views: [hint, inputs, buttons])
    stack.orientation = .vertical
    stack.alignment = .trailing
    stack.spacing = 16
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
    contentView = stack
    setContentSize(stack.fittingSize)
    initialFirstResponder = fields[0]
    fields[0].nextKeyView = fields[1]
    fields[1].nextKeyView = fields[0]
    center()
  }

  @objc private func submit() { NSApp.stopModal(withCode: .OK) }

  override func cancelOperation(_ sender: Any?) { NSApp.stopModal(withCode: .cancel) }
}

extension WindowActions {
  func prompt(_ command: WindowCommand, before: CGRect) -> CGRect? {
    let panel = FramePanel(command, before: before)
    defer { panel.orderOut(nil) }
    panel.makeKeyAndOrderFront(nil)
    panel.fields[0].selectText(nil)
    guard panel.isKeyWindow, panel.fields[0].currentEditor() != nil else {
      NSSound.beep()
      return nil
    }
    while NSApp.runModal(for: panel) == .OK {
      if let frame = command.exactFrame(panel.fields.map(\.stringValue), original: before) {
        return frame
      }
      NSSound.beep()
      panel.fields[0].selectText(nil)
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
