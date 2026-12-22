import AppKit
import Carbon

/// One reading of the focused control of the frontmost application. Frames come
/// from Accessibility in screen coordinates with a top-left origin.
struct SelectionReading: Equatable, Sendable {
  enum State: Equatable, Sendable {
    /// An excluded application, a secure field, secure input, or text too long to handle.
    case refused
    /// Flit is not trusted for Accessibility.
    case noPermission
    /// The frontmost application or its focus changed while reading.
    case gone
    /// A Chromium host has not published its focused element yet.
    case pending
    /// The focused element exposes no selection range, such as a web area.
    case unsupported
    /// A range is exposed but empty.
    case empty
    case selection(String)
  }

  var state: State
  /// The selection itself, when the control gives geometry.
  var bounds: CGRect?
  /// The focused control.
  var anchor: CGRect?
  /// Where the selection starts in its control and how long it is, as the control
  /// counts them. Two readings of the same text at the same place are the same selection.
  var location: Int?
  var length: Int

  init(
    _ state: State, bounds: CGRect? = nil, anchor: CGRect? = nil, location: Int? = nil,
    length: Int = 0
  ) {
    self.state = state
    self.bounds = bounds
    self.anchor = anchor
    self.location = location
    self.length = length
  }

  var text: String? {
    if case .selection(let text) = state { text }
    else { nil }
  }

  /// Whether the control shows the other reading's selection: nothing for nothing,
  /// or the same text at the same place.
  func shows(_ other: SelectionReading) -> Bool {
    switch (state, other.state) {
    case (.empty, .empty): true
    case (.selection(let text), .selection(let otherText)):
      text == otherText && location == other.location && length == other.length
    default: false
    }
  }
}

@AXWorker protocol SelectionReadingSource: Sendable {
  func read(pid: pid_t, limit: Int) -> SelectionReading
  /// Asks a Chromium host that has not published its focused element to do so.
  /// Only after an explicit trigger. True when a request was sent or is in effect.
  func warm(pid: pid_t) -> Bool
  /// Waits once, at the given offsets in milliseconds, for a host that was just
  /// asked to publish its tree. Returns its selection only when the application is
  /// still in front, its focused window and control are the same throughout, the
  /// selection has geometry around `point` and reads the same twice. `valid` is
  /// asked before every reading; a false answer ends the wait.
  func settle(
    pid: pid_t, limit: Int, point: CGPoint, reach: CGFloat, offsets: [Int],
    valid: @Sendable () async -> Bool
  ) async -> SelectionReading?
  func forget(pid: pid_t)
  /// Calls `change` whenever the application changes its focus, window or selection.
  func watch(pid: pid_t, change: @escaping @Sendable () -> Void) -> UInt?
  /// Calls `change` whenever the focused control changes its selection, from now
  /// on and without reading it: for a gesture that has just begun. A reading
  /// taken at the same moment may come back after the gesture changed the
  /// selection; the notification cannot.
  func press(pid: pid_t, change: @escaping @Sendable () -> Void) -> UInt?
  func unwatch(_ id: UInt)
}

/// Reads only the selection of the focused control. The page contents, other
/// controls and the pasteboard are never requested.
@AXWorker final class SelectionAXReader: SelectionReadingSource {
  /// Chromium hosts list this application attribute and publish their tree once it is set.
  nonisolated static let enhanced = "AXEnhancedUserInterface"
  private var last: [pid_t: (window: AXUIElement, control: AXUIElement)] = [:]
  private var warmed: Set<pid_t> = []
  private var watches: [UInt: AXObserver] = [:]
  private static var callbacks: [UInt: @Sendable () -> Void] = [:]
  private static var next: UInt = 0
  private let trusted: @Sendable () -> Bool
  private let secureInput: @Sendable () -> Bool

  init(
    trusted: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
    secureInput: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() }
  ) {
    self.trusted = trusted
    self.secureInput = secureInput
  }

  /// Password fields never expose their selection, whatever their role says.
  nonisolated static func sensitive(role: String, subrole: String) -> Bool {
    role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole
  }

  nonisolated static func chromium(_ names: [String]) -> Bool { names.contains(enhanced) }

  /// A Chromium host publishes its tree once asked to. Some list the attribute,
  /// current ones only answer that it can be set.
  private func chromium(_ app: AXUIElement) -> Bool {
    if Self.chromium(copy(app, "AXAttributeNames").1 as? [String] ?? []) { return true }
    var settable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(app, Self.enhanced as CFString, &settable) == .success
      && settable.boolValue
  }

  /// Geometry counts only when it is a real rectangle. A Chromium web area
  /// answers a selection's bounds with success and an empty rectangle.
  nonisolated static func usable(_ rect: CGRect) -> CGRect? {
    guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite,
      abs(rect.minX).isFinite, abs(rect.minY).isFinite,
      abs(rect.minX) < 100_000, abs(rect.minY) < 100_000, rect.width < 100_000, rect.height < 100_000
    else { return nil }
    return rect
  }

  private func copy(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
    guard !Task.isCancelled else { return (.cannotComplete, nil) }
    var value: CFTypeRef?
    return (AXUIElementCopyAttributeValue(element, name as CFString, &value), value)
  }

  // The application element of a pid, for a process that is still frontmost.
  private func application(_ pid: pid_t) -> AXUIElement? {
    guard trusted(), !secureInput(), !Task.isCancelled else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.15)
    guard copy(app, kAXFrontmostAttribute).1 as? Bool == true else { return nil }
    return app
  }

  private func element(_ raw: CFTypeRef?, _ pid: pid_t) -> AXUIElement? {
    guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
    let result = raw as! AXUIElement
    var owner: pid_t = 0
    guard AXUIElementGetPid(result, &owner) == .success, owner == pid else { return nil }
    AXUIElementSetMessagingTimeout(result, 0.15)
    return result
  }

  // The focused window and control of the frontmost application, both its own.
  private func focused(_ pid: pid_t) -> (AXUIElement, AXUIElement)? {
    guard let app = application(pid),
      let window = element(copy(app, kAXFocusedWindowAttribute).1, pid),
      let control = element(copy(app, kAXFocusedUIElementAttribute).1, pid)
    else { return nil }
    return (window, control)
  }

  private static func same(_ lhs: CFRange?, _ rhs: CFRange) -> Bool {
    guard let lhs else { return false }
    return lhs.location == rhs.location && lhs.length == rhs.length
  }

  private static func range(_ value: CFTypeRef?) -> CFRange? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
  }

  private static func rect(_ value: CFTypeRef?) -> CGRect? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var rect = CGRect.zero
    return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
  }

  private func bounds(_ control: AXUIElement, _ range: CFTypeRef) -> CGRect? {
    var raw: CFTypeRef?
    guard !Task.isCancelled,
      AXUIElementCopyParameterizedAttributeValue(
        control, kAXBoundsForRangeParameterizedAttribute as CFString, range, &raw) == .success
    else { return nil }
    return Self.rect(raw).flatMap(Self.usable)
  }

  private func frame(_ element: AXUIElement) -> CGRect? {
    guard let origin = Self.rect(copy(element, kAXPositionAttribute).1),
      let size = Self.rect(copy(element, kAXSizeAttribute).1)
    else { return nil }
    return CGRect(origin: CGPoint(x: origin.minX, y: origin.minY), size: size.size)
  }

  func read(pid: pid_t, limit: Int) -> SelectionReading {
    guard trusted() else { return SelectionReading(.noPermission) }
    guard !secureInput(), !Task.isCancelled else { return SelectionReading(.refused) }
    guard let app = application(pid) else { return SelectionReading(.gone) }
    let (windowStatus, windowValue) = copy(app, kAXFocusedWindowAttribute)
    // A host that is busy may not answer within the timeout. That passes, and
    // the next reading is tried like one of a host that has not published yet.
    if windowStatus == .cannotComplete || windowStatus == .failure {
      return SelectionReading(.pending)
    }
    guard let window = element(windowValue, pid) else { return SelectionReading(.unsupported) }
    let (status, raw) = copy(app, kAXFocusedUIElementAttribute)
    guard status == .success else {
      // A Chromium host answers without a value until accessibility is on.
      return SelectionReading(chromium(app) ? .pending : .unsupported)
    }
    guard let control = element(raw, pid) else { return SelectionReading(.unsupported) }
    return selection(control, pid: pid, window: window, limit: limit)
  }

  /// The selection of a control that belongs to the focused window. The range
  /// counts as verified only when the control still reports the same one.
  private func selection(
    _ control: AXUIElement, pid: pid_t, window: AXUIElement, limit: Int
  ) -> SelectionReading {
    guard let owner = element(copy(control, kAXWindowAttribute).1, pid), CFEqual(owner, window) else {
      return SelectionReading(.unsupported)
    }
    let role = copy(control, kAXRoleAttribute).1 as? String ?? ""
    let subrole = copy(control, kAXSubroleAttribute).1 as? String ?? ""
    guard !Self.sensitive(role: role, subrole: subrole) else { return SelectionReading(.refused) }
    let anchor = frame(control)

    let (rangeStatus, rangeValue) = copy(control, kAXSelectedTextRangeAttribute)
    guard rangeStatus == .success, let rangeValue, let range = Self.range(rangeValue) else {
      if rangeStatus == .attributeUnsupported {
        return webArea(control, pid: pid, limit: limit, anchor: anchor)
      }
      return SelectionReading(.unsupported, anchor: anchor)
    }
    // A web area reports the selection of its page, or nothing; its text nodes
    // each report the part inside them.
    if role == "AXWebArea" {
      return webArea(control, pid: pid, limit: limit, anchor: anchor, own: rangeValue)
    }
    guard range.location >= 0, range.location <= Int.max - range.length, range.length <= limit else {
      return SelectionReading(.refused, anchor: anchor)
    }
    guard range.length > 0 else {
      return SelectionReading(.empty, anchor: anchor, location: range.location)
    }
    guard let text = copy(control, kAXSelectedTextAttribute).1 as? String,
      text.utf16.count == range.length
    else { return SelectionReading(.unsupported, anchor: anchor) }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return SelectionReading(.empty, anchor: anchor, location: range.location)
    }
    guard let (currentWindow, current) = focused(pid), CFEqual(currentWindow, window),
      CFEqual(current, control), Self.same(Self.range(copy(current, kAXSelectedTextRangeAttribute).1), range),
      copy(current, kAXSelectedTextAttribute).1 as? String == text, !secureInput()
    else { return SelectionReading(.gone) }
    last[pid] = (window, control)
    return SelectionReading(
      .selection(text), bounds: bounds(control, rangeValue), anchor: anchor,
      location: range.location, length: range.length)
  }

  /// A web area's text nodes each report the part of the selection inside them, in
  /// document order. Only roles that can hold text are asked, and only for their
  /// range and bounds; values are never requested. `own` is the range the area
  /// reported before, used when no node answered.
  private func webArea(
    _ area: AXUIElement, pid: pid_t, limit: Int, anchor: CGRect?, own: CFTypeRef? = nil
  ) -> SelectionReading {
    guard !Task.isCancelled else { return SelectionReading(.gone) }
    let deadline = ContinuousClock.now.advanced(by: .milliseconds(150))
    var stack: [AXUIElement] = [area]
    var visited = 0
    var parts: [String] = []
    var length = 0
    var start: Int?
    var union: CGRect?
    let textRoles: Set<String> = ["AXStaticText", "AXTextArea", "AXTextField", "AXLink", "AXHeading"]
    while let element = stack.popLast(), visited < 800, ContinuousClock.now < deadline {
      guard !Task.isCancelled else { return SelectionReading(.gone) }
      visited += 1
      let role = copy(element, kAXRoleAttribute).1 as? String ?? ""
      if textRoles.contains(role), let rangeValue = copy(element, kAXSelectedTextRangeAttribute).1,
        let range = Self.range(rangeValue), range.length > 0, length + range.length <= limit,
        let text = copy(element, kAXSelectedTextAttribute).1 as? String, text.utf16.count == range.length
      {
        parts.append(text)
        length += range.length
        if start == nil { start = range.location }
        if let piece = bounds(element, rangeValue) { union = piece.union(union ?? piece) }
      }
      if let children = copy(element, kAXChildrenAttribute).1 as? [AXUIElement] {
        // Pop in document order.
        stack.append(contentsOf: children.reversed())
      }
    }
    guard length <= limit else { return SelectionReading(.refused, anchor: anchor) }
    if parts.isEmpty {
      // A Chromium area whose text nodes stay hidden reports the selection of
      // the page itself, without geometry.
      guard let own, let range = Self.range(own) else { return SelectionReading(.unsupported, anchor: anchor) }
      guard range.length > 0 else { return SelectionReading(.empty, anchor: anchor, location: range.location) }
      guard range.length <= limit else { return SelectionReading(.refused, anchor: anchor) }
      guard let text = copy(area, kAXSelectedTextAttribute).1 as? String, text.utf16.count == range.length
      else { return SelectionReading(.unsupported, anchor: anchor) }
      parts = [text]
      start = range.location
    }
    let text = parts.joined()
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return SelectionReading(.empty, anchor: anchor)
    }
    // The page still has the focus and the web area is still its focused element.
    guard let (window, control) = focused(pid), CFEqual(control, area) else {
      return SelectionReading(.gone)
    }
    last[pid] = (window, area)
    return SelectionReading(.selection(text), bounds: union, anchor: anchor, location: start, length: length)
  }

  /// Whether a gesture that ended at `point` can have made this selection.
  nonisolated static func reachable(_ bounds: CGRect, _ point: CGPoint, reach: CGFloat) -> Bool {
    bounds.insetBy(dx: -reach, dy: -reach).contains(point)
  }

  func settle(
    pid: pid_t, limit: Int, point: CGPoint, reach: CGFloat, offsets: [Int],
    valid: @Sendable () async -> Bool
  ) async -> SelectionReading? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.15)
    guard trusted(), !secureInput(),
      let window = element(copy(app, kAXFocusedWindowAttribute).1, pid)
    else { return nil }
    let title = copy(window, kAXTitleAttribute).1 as? String ?? ""
    var control: AXUIElement?
    let start = ContinuousClock.now
    for offset in offsets {
      if offset > 0 {
        do {
          try await Task.sleep(until: start.advanced(by: .milliseconds(offset)), clock: .continuous)
        } catch { return nil }
      }
      guard await valid(), !Task.isCancelled, let app = application(pid),
        let current = element(copy(app, kAXFocusedWindowAttribute).1, pid), CFEqual(current, window),
        copy(window, kAXTitleAttribute).1 as? String ?? "" == title
      else { return nil }
      let (status, raw) = copy(app, kAXFocusedUIElementAttribute)
      guard status == .success, let here = element(raw, pid) else { continue }
      // Once the control is published it must stay the same one.
      if let control {
        guard CFEqual(control, here) else { return nil }
      } else {
        control = here
      }
      let reading = selection(here, pid: pid, window: window, limit: limit)
      if case .refused = reading.state { return nil }
      guard case .selection = reading.state, let bounds = reading.bounds,
        Self.reachable(bounds, point, reach: reach)
      else { continue }
      // The same window, control and selection once more.
      let again = selection(here, pid: pid, window: window, limit: limit)
      guard again.state == reading.state, again.location == reading.location,
        again.length == reading.length, await valid(),
        let (currentWindow, currentControl) = focused(pid), CFEqual(currentWindow, window),
        CFEqual(currentControl, here)
      else { return nil }
      return reading
    }
    return nil
  }

  func warm(pid: pid_t) -> Bool {
    guard trusted(), !secureInput(), !Task.isCancelled else { return false }
    if warmed.contains(pid) { return true }
    guard let app = application(pid), chromium(app) else { return false }
    var settable = DarwinBoolean(false)
    guard AXUIElementIsAttributeSettable(app, Self.enhanced as CFString, &settable) == .success,
      settable.boolValue
    else { return false }
    warmed.insert(pid)
    if copy(app, Self.enhanced).1 as? Bool == true { return true }
    // Chromium may answer notImplemented and still turn accessibility on.
    AXUIElementSetAttributeValue(app, Self.enhanced as CFString, kCFBooleanTrue)
    return true
  }

  func forget(pid: pid_t) {
    warmed.remove(pid)
    last[pid] = nil
  }

  func watch(pid: pid_t, change: @escaping @Sendable () -> Void) -> UInt? {
    guard let app = application(pid), let last = last[pid] else { return nil }
    return observe(
      pid, app: app, control: last.control, names: [
        kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification,
        kAXSelectedTextChangedNotification, kAXUIElementDestroyedNotification,
      ], change: change)
  }

  /// Focus notifications are left out on purpose: a focus change says nothing
  /// about the selection, which may be an old one.
  func press(pid: pid_t, change: @escaping @Sendable () -> Void) -> UInt? {
    guard let app = application(pid),
      let control = element(copy(app, kAXFocusedUIElementAttribute).1, pid)
    else { return nil }
    return observe(pid, app: app, control: control, names: [kAXSelectedTextChangedNotification], change: change)
  }

  // One observer for an application and its focused control. The application
  // receives its own notifications, the control the rest.
  private func observe(
    _ pid: pid_t, app: AXUIElement, control: AXUIElement, names: [String], change: @escaping @Sendable () -> Void
  ) -> UInt? {
    guard !Task.isCancelled else { return nil }
    var created: AXObserver?
    guard AXObserverCreate(pid, selectionChanged, &created) == .success, let created,
      !Task.isCancelled
    else { return nil }
    Self.next += 1
    let id = Self.next
    // Accessibility keeps the number as opaque context and never dereferences it.
    let context = UnsafeMutableRawPointer(bitPattern: id)
    var count = 0
    for name in names {
      let target = name == kAXFocusedWindowChangedNotification || name == kAXFocusedUIElementChangedNotification
        ? app : control
      if AXObserverAddNotification(created, target, name as CFString, context) == .success { count += 1 }
    }
    guard count > 0, !Task.isCancelled else { return nil }
    Self.callbacks[id] = change
    watches[id] = created
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
    return id
  }

  func unwatch(_ id: UInt) {
    Self.callbacks[id] = nil
    guard let observer = watches.removeValue(forKey: id) else { return }
    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }

  // The registration numbers of watches still attached. Called on the AX executor.
  static func received(_ id: UInt) { callbacks[id]?() }
}

// Runs on the main run loop without Swift context. It forwards the registration
// number only; the notification carries no selection.
private func selectionChanged(
  _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
  _ context: UnsafeMutableRawPointer?
) {
  guard let context else { return }
  let id = UInt(bitPattern: context)
  Task { @AXWorker in SelectionAXReader.received(id) }
}
