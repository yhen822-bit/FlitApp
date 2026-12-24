import AppKit

@MainActor
final class Frontmost {
  private(set) var last: NSRunningApplication?
  private(set) var target: NSRunningApplication?
  private(set) var window: Task<WindowTarget?, Never>?
  var activated: ((NSRunningApplication) -> Void)?

  init() {
    update()
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(update),
      name: NSWorkspace.didActivateApplicationNotification, object: nil)
  }

  @objc private func update() {
    guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return }
    last = app
    activated?(app)
  }

  func capture() {
    update()
    target = last
    window = nil
    guard let app = target, !app.isTerminated else { return }
    let pid = app.processIdentifier
    window = Task.detached(priority: .userInitiated) { await WindowTarget(pid: pid) }
  }
}

@globalActor actor AXWorker { static let shared = AXWorker() }

@AXWorker final class WindowTarget {
  let pid: pid_t
  let element: AXUIElement

  init?(pid: pid_t) {
    guard AXIsProcessTrusted() else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    guard let window = Self.focused(app) else { return nil }
    self.pid = pid
    self.element = window
    AXUIElementSetMessagingTimeout(window, 0.25)
  }

  /// Another window of an application, addressed directly.
  init(pid: pid_t, element: AXUIElement) {
    self.pid = pid
    self.element = element
    AXUIElementSetMessagingTimeout(element, 0.25)
  }

  convenience init(element: AXUIElement) {
    var owner: pid_t = 0
    AXUIElementGetPid(element, &owner)
    self.init(pid: owner, element: element)
  }

  static func focused(_ app: AXUIElement) -> AXUIElement? {
    for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
      var value: CFTypeRef?
      if AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
        let value, CFGetTypeID(value) == AXUIElementGetTypeID()
      {
        return (value as! AXUIElement)
      }
    }
    return nil
  }

  func frame() -> CGRect? { Self.frame(of: element) }

  static func frame(of element: AXUIElement) -> CGRect? {
    var point = CGPoint.zero
    var size = CGSize.zero
    var positionValue: CFTypeRef?
    var sizeValue: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue)
        == .success,
      AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
      let positionValue, let sizeValue,
      CFGetTypeID(positionValue) == AXValueGetTypeID(),
      CFGetTypeID(sizeValue) == AXValueGetTypeID(),
      AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
      AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    else { return nil }
    return CGRect(origin: point, size: size)
  }
}
