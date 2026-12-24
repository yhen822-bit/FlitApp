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
final class FramePanel: NSObject, NSTextFieldDelegate {
  let window: NSPanel
  private let originalContent: NSView?
  private let originalResponder: NSView?
  private let originalFrame: CGRect
  private let command: WindowCommand
  private var edited = Set<Int>()
  private var pendingSubmit = false
  private var cancelled = false
  let fields: [NSTextField]

  init(_ command: WindowCommand, host: NSPanel? = nil) {
    window = host ?? NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel],
      backing: .buffered, defer: false)
    originalContent = host?.contentView
    originalResponder = host?.initialFirstResponder
    originalFrame = window.frame
    self.command = command
    let move = command == .moveExact
    let labels = move ? ["X", "Y"] : Strings.dimensions
    fields = labels.map { _ in NSTextField(string: "") }
    super.init()
    if host == nil {
      window.title = command.title
      window.level = .floating
      window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }
    let inputs = NSStackView()
    inputs.orientation = .horizontal
    inputs.spacing = 10
    for (field, label) in zip(fields, labels) {
      inputs.addArrangedSubview(NSTextField(labelWithString: label))
      field.delegate = self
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
    if host != nil {
      let title = NSTextField(labelWithString: command.title)
      title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
      stack.insertArrangedSubview(title, at: 0)
      stack.wantsLayer = true
      stack.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
      stack.layer?.cornerRadius = 14
    }
    stack.orientation = .vertical
    stack.alignment = .trailing
    stack.spacing = 16
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
    window.contentView = stack
    window.setContentSize(stack.fittingSize)
    window.initialFirstResponder = fields[0]
    fields[0].nextKeyView = fields[1]
    fields[1].nextKeyView = fields[0]
    window.center()
  }

  // Start receiving keys before hiding the launcher. AX may still be
  // resolving the original frame when the first characters arrive.
  func begin() -> Bool {
    NotificationCenter.default.addObserver(self, selector: #selector(resigned),
      name: NSWindow.didResignKeyNotification, object: window)
    window.makeKeyAndOrderFront(nil)
    fields[0].selectText(nil)
    return window.isKeyWindow && fields[0].currentEditor() != nil
  }

  func controlTextDidChange(_ notification: Notification) {
    guard let field = notification.object as? NSTextField,
      let index = fields.firstIndex(of: field) else { return }
    edited.insert(index)
  }

  func fillDefaults(_ before: CGRect) {
    let values = command == .moveExact ? [before.minX, before.minY] : [before.width, before.height]
    for index in fields.indices where !edited.contains(index) {
      let field = fields[index]
      field.stringValue = String(Int(values[index].rounded()))
      if field.currentEditor() != nil { field.selectText(nil) }
    }
  }

  @objc private func submit() {
    if NSApp.modalWindow === window { NSApp.stopModal(withCode: .OK) }
    else { pendingSubmit = true }
  }

  @objc func cancelOperation(_ sender: Any?) {
    cancelled = true
    if NSApp.modalWindow === window { NSApp.stopModal(withCode: .cancel) }
    else { window.orderOut(nil) }
  }

  @objc private func resigned() {
    cancelled = true
    if NSApp.modalWindow === window { NSApp.stopModal(withCode: .cancel) }
  }

  func finish() {
    NotificationCenter.default.removeObserver(self)
    window.orderOut(nil)
    if let originalContent {
      window.contentView = originalContent
      window.initialFirstResponder = originalResponder
      window.setFrame(originalFrame, display: false)
    }
  }

  func prompt(before: CGRect) -> CGRect? {
    guard !cancelled, window.isKeyWindow else { return nil }
    fillDefaults(before)
    while !cancelled && (pendingSubmit || NSApp.runModal(for: window) == .OK) {
      pendingSubmit = false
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
      // Each is asked of its own process, and of none this session was not told of.
      guard DragSnapping.permitted(pid, among: DragSnapping.sessionPermitted) else { continue }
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
