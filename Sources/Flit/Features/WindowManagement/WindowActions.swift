import SwiftUI

extension WindowTarget {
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
        undo.remove(key)
      }
    }
  }

  func apply(_ command: WindowCommand, screens: [ScreenArea]) -> String? {
    Self.prune()
    guard stillFocused(), let original = frame(),
      let index = ScreenArea.best(screens, for: original)
    else { return Strings.missingWindow }
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value)
    if value as? Bool == true { return Strings.unsupported }
    let target: CGRect
    if command == .restore {
      guard let saved = Self.undo.frames[element] else { return Strings.noUndo }
      target = saved
    } else {
      guard let rect = screens[index].target(command, original: original) else {
        return Strings.unsupported
      }
      target = rect
    }
    let resize = original.size != target.size
    guard writable(kAXPositionAttribute), !resize || writable(kAXSizeAttribute) else {
      return Strings.unsupported
    }
    if original == target { return nil }
    guard write(target, resize: resize), let actual = frame(),
      abs(actual.width - target.width) <= 2, abs(actual.height - target.height) <= 2,
      abs(actual.minX - target.minX) <= 2, abs(actual.minY - target.minY) <= 2
    else {
      _ = write(original, resize: resize)
      return Strings.unsupported
    }
    Self.undo.success(element, original: original, command: command)
    return nil
  }
}

@MainActor
final class WindowActions {
  private var hud: NSPanel?
  private var dismiss: Task<Void, Never>?

  func run(_ command: WindowCommand, front: Frontmost) {
    guard AXIsProcessTrusted() else {
      notify(Strings.needAccess, access: true)
      return
    }
    guard let target = front.target, let captured = front.window,
      let primary = NSScreen.screens.first
    else {
      notify(Strings.missingWindow)
      return
    }
    let screens = NSScreen.screens.map {
      ScreenArea(
        frame: ScreenArea.flip($0.frame, primaryTop: primary.frame.maxY),
        visible: ScreenArea.flip($0.visibleFrame, primaryTop: primary.frame.maxY))
    }
    Task {
      guard let window = await captured.value, !target.isTerminated,
        target.isActive || NSApp.isActive
      else {
        notify(Strings.missingWindow)
        return
      }
      if let problem = await window.apply(command, screens: screens) { notify(problem) }
    }
  }

  func notify(_ message: String, access: Bool = false) {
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
        HStack {
          Image(systemName: "exclamationmark.circle")
          Text(message)
          if access {
            Button(Strings.systemSettings) {
              if let url = URL(
                string:
                  "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
              {
                NSWorkspace.shared.open(url)
              }
            }
          }
        }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    )
    panel.contentView = view
    panel.setContentSize(view.fittingSize)
    panel.center()
    panel.orderFrontRegardless()
    hud = panel
    dismiss = Task {
      try? await Task.sleep(for: .seconds(access ? 6 : 3))
      if !Task.isCancelled { panel.orderOut(nil) }
    }
  }
}
