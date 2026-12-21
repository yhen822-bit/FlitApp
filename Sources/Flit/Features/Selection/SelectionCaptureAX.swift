import AppKit
import Carbon.HIToolbox

struct SelectionAXSource: SelectionSource {
  nonisolated init() {}

  private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard !Task.isCancelled,
      AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success
    else { return nil }
    return value
  }

  private func element(_ app: AXUIElement, _ name: String, pid: pid_t) -> AXUIElement? {
    guard let raw = attribute(app, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else {
      return nil
    }
    let result = raw as! AXUIElement
    var owner: pid_t = 0
    guard AXUIElementGetPid(result, &owner) == .success, owner == pid,
      AXUIElementSetMessagingTimeout(result, 0.15) == .success
    else { return nil }
    return result
  }

  // Chromium hosts can advertise this optional attribute on its application element. A cold
  // renderer may publish focus about two seconds after the request, even when
  // the setter reports notImplemented. Only the subsequent AX reads count.
  private func requestAccessibility(_ app: AXUIElement) {
    let key = "AXEnhancedUserInterface"
    var names: CFArray?
    var writable = DarwinBoolean(false)
    guard !Task.isCancelled, AXUIElementCopyAttributeNames(app, &names) == .success,
      (names as? [String])?.contains(key) == true,
      !Task.isCancelled, AXUIElementIsAttributeSettable(app, key as CFString, &writable) == .success,
      writable.boolValue, attribute(app, key) as? Bool == false,
      !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
      attribute(app, kAXFrontmostAttribute) as? Bool == true, !Task.isCancelled
    else { return }
    _ = AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue)
  }

  // Application attributes only. Never ask for a window, control or text here.
  func prepareAccessibility(pid: pid_t) async -> Bool {
    guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return false }
    let app = AXUIElementCreateApplication(pid)
    guard AXUIElementSetMessagingTimeout(app, 0.15) == .success else { return false }
    // Workspace activation can precede Chrome's application-level AX state.
    for delay in [0, 40, 80, 160, 240, 320] {
      if delay > 0 {
        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return false }
      }
      guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return false }
      if attribute(app, kAXFrontmostAttribute) as? Bool == true {
        requestAccessibility(app)
        return true
      }
    }
    return false
  }

  // Sample partial warm-up promptly, retaining the cold renderer fallback.
  static let chromeFocusOffsets = [
    0, 40, 90, 150, 240, 350, 500, 650, 800, 1000, 1200, 1400, 1600, 1800,
    2000, 2100, 2200, 2400, 2600, 2800,
  ]

  // A Chromium host may keep focus on a non-editable group without a text range.
  // This only permits an explanation. Never search descendants for a selection.
  nonisolated static func explainUnavailable(
    role: String, length: Int?, explainEmptyGroup: Bool
  ) -> Bool {
    if role == "AXWebArea" && length == nil { return true }
    return explainEmptyGroup && (role == kAXGroupRole || role == "AXWebArea")
      && (length == nil || length == 0)
  }

  func browserSelection(
    pid: pid_t, requestFocus: Bool, explainEmptyGroup: Bool, limit: Int
  ) async -> SelectionAttempt {
    let app = AXUIElementCreateApplication(pid)
    guard AXUIElementSetMessagingTimeout(app, 0.15) == .success,
      !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
      attribute(app, kAXFrontmostAttribute) as? Bool == true,
      let window = element(app, kAXFocusedWindowAttribute, pid: pid)
    else { return .empty }

    let start = ContinuousClock.now
    let offsets = requestFocus ? Self.chromeFocusOffsets : [0, 150]
    var wake: ChromeFocusWake?
    defer { wake?.stop() }
    var index = 0
    while index < offsets.count {
      let offset = offsets[index]
      index += 1
      if offset > 0 {
        let target = start.advanced(by: .milliseconds(offset))
        // Skip missed slots instead of bursting after a slow AX response.
        if requestFocus && target < .now { continue }
        do {
          if let wake {
            // An early notification may be unrelated. Keep the scheduled probe.
            if try await wake.wait(until: target) { index -= 1 }
          } else {
            try await Task.sleep(until: target, clock: .continuous)
          }
        } catch { return .empty }
      }
      guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
        attribute(app, kAXFrontmostAttribute) as? Bool == true,
        let current = element(app, kAXFocusedWindowAttribute, pid: pid),
        CFEqual(window, current)
      else { return .empty }
      var raw: CFTypeRef?
      let status = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw)
      if status == .noValue {
        if requestFocus && offset == 0 {
          requestAccessibility(app)
          guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
            attribute(app, kAXFrontmostAttribute) as? Bool == true else { return .empty }
          let signal = ChromeFocusWake()
          if signal.subscribe(pid, app: app) { wake = signal }
        }
        continue
      }
      guard status == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID(),
        let (owner, control) = focused(pid), CFEqual(owner, window), CFEqual(control, raw)
      else { return .empty }
      if let value = read(pid: pid, limit: limit, geometry: true) {
        guard CFEqual(value.window, window), CFEqual(value.control, control) else { return .empty }
        return .selection(value)
      }
      // Never infer a text selection from the page contents or a different element.
      guard let role = attribute(control, kAXRoleAttribute) as? String,
        role == "AXWebArea" || (explainEmptyGroup && role == kAXGroupRole)
      else { return .empty }
      var length: Int?
      if let raw = attribute(control, kAXSelectedTextRangeAttribute) {
        var range = CFRange()
        guard CFGetTypeID(raw) == AXValueGetTypeID(),
          AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return .empty }
        length = range.length
      }
      guard Self.explainUnavailable(role: role, length: length, explainEmptyGroup: explainEmptyGroup),
        let (last, target) = focused(pid), CFEqual(last, window), CFEqual(control, target)
      else { return .empty }
      return .unavailable
    }
    return .unavailable
  }

  // A native host can also embed WebKit. Check only focus metadata for an
  // explicit invocation after capture fails, never page contents or siblings.
  func missingWebRange(pid: pid_t) -> Bool {
    guard let (window, control) = focused(pid),
      attribute(control, kAXRoleAttribute) as? String == "AXWebArea",
      attribute(control, kAXSelectedTextRangeAttribute) == nil,
      let (last, target) = focused(pid)
    else { return false }
    return CFEqual(last, window) && CFEqual(control, target)
  }

  private func focused(_ pid: pid_t) -> (AXUIElement, AXUIElement)? {
    guard !Task.isCancelled, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
    let app = AXUIElementCreateApplication(pid)
    guard AXUIElementSetMessagingTimeout(app, 0.15) == .success,
      attribute(app, kAXFrontmostAttribute) as? Bool == true,
      let window = element(app, kAXFocusedWindowAttribute, pid: pid),
      let control = element(app, kAXFocusedUIElementAttribute, pid: pid),
      let owner = element(control, kAXWindowAttribute, pid: pid), CFEqual(window, owner),
      let role = attribute(control, kAXRoleAttribute) as? String,
      role != kAXSecureTextFieldSubrole
    else { return nil }
    var subrole: CFTypeRef?
    switch AXUIElementCopyAttributeValue(control, kAXSubroleAttribute as CFString, &subrole) {
    case .success:
      guard let name = subrole as? String, name != kAXSecureTextFieldSubrole else { return nil }
    case .attributeUnsupported, .noValue: break
    default: return nil
    }
    guard !IsSecureEventInputEnabled() else { return nil }
    return (window, control)
  }

  private func bounds(_ control: AXUIElement, range: CFTypeRef) -> CGRect? {
    var raw: CFTypeRef?
    var rect = CGRect.zero
    guard
      AXUIElementCopyParameterizedAttributeValue(
        control,
        kAXBoundsForRangeParameterizedAttribute as CFString, range, &raw) == .success,
      let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(raw as! AXValue, .cgRect, &rect)
    else { return nil }
    return rect
  }

  // WebKit may report a writable selection but leave the page unchanged.
  // Require a complete same-process path to the captured window, not just
  // the absence of a web area in a partial parent chain.
  nonisolated static func nativeToolbarPath(_ roles: [String]) -> Bool {
    roles.first == kAXTextFieldRole && roles.last == kAXWindowRole
      && roles.contains(kAXToolbarRole) && !roles.contains("AXWebArea")
  }

  func isNativeSafariField(_ reading: SelectionReading) -> Bool {
    guard CFGetTypeID(reading.control) == AXUIElementGetTypeID() else { return false }
    var node = reading.control as! AXUIElement
    var roles: [String] = []
    let deadline = ContinuousClock.now + .milliseconds(150)
    for _ in 0..<16 {
      guard !Task.isCancelled, ContinuousClock.now < deadline,
        let role = attribute(node, kAXRoleAttribute) as? String,
        role != "AXWebArea" else { return false }
      roles.append(role)
      if role == kAXWindowRole {
        return CFEqual(node, reading.window) && Self.nativeToolbarPath(roles)
      }
      guard let parent = element(node, kAXParentAttribute, pid: reading.pid) else { return false }
      node = parent
    }
    return false
  }

  func read(pid: pid_t, limit: Int, geometry: Bool) -> SelectionReading? {
    var range = CFRange()
    guard let (window, control) = focused(pid) else { return nil }
    var selected: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(
      control, kAXSelectedTextRangeAttribute as CFString, &selected)
    if status == .attributeUnsupported,
      attribute(control, kAXRoleAttribute) as? String == kAXStaticTextRole,
      !IsSecureEventInputEnabled()
    {
      return SelectionReading(
        pid: pid, window: window, control: control, range: NSRange(),
        text: "", bounds: nil, editable: false, unsupported: true)
    }
    guard status == .success, let raw = selected,
      CFGetTypeID(raw) == AXValueGetTypeID(),
      AXValueGetValue(raw as! AXValue, .cfRange, &range),
      range.location >= 0, range.length > 0, range.length <= limit,
      range.location <= Int.max - range.length, !IsSecureEventInputEnabled(),
      let text = attribute(control, kAXSelectedTextAttribute) as? String,
      !text.isEmpty, text.utf16.count <= limit
    else { return nil }
    var settable = DarwinBoolean(false)
    let editable =
      range.length == text.utf16.count
      && AXUIElementIsAttributeSettable(control, kAXSelectedTextAttribute as CFString, &settable)
        == .success
      && settable.boolValue
    let rect = geometry ? bounds(control, range: raw) : nil
    var confirmed = CFRange()
    guard let (lastWindow, lastControl) = focused(pid),
      CFEqual(window, lastWindow), CFEqual(control, lastControl),
      let lastRange = attribute(control, kAXSelectedTextRangeAttribute),
      CFGetTypeID(lastRange) == AXValueGetTypeID(),
      AXValueGetValue(lastRange as! AXValue, .cfRange, &confirmed),
      confirmed.location == range.location, confirmed.length == range.length,
      !IsSecureEventInputEnabled(),
      let confirmedText = attribute(control, kAXSelectedTextAttribute) as? String,
      text.utf16.elementsEqual(confirmedText.utf16), !IsSecureEventInputEnabled()
    else { return nil }
    return SelectionReading(
      pid: pid, window: window, control: control,
      range: NSRange(location: range.location, length: range.length), text: text,
      bounds: rect, editable: editable)
  }

  func write(_ text: String, to reading: SelectionReading, deadline: ContinuousClock.Instant)
    -> Bool
  {
    guard CFGetTypeID(reading.control) == AXUIElementGetTypeID(),
      !Task.isCancelled, !IsSecureEventInputEnabled(), AXIsProcessTrusted(),
      ContinuousClock.now < deadline
    else { return false }
    // Never retry a timed-out setter. Its side effect may have already occurred.
    return AXUIElementSetAttributeValue(
      reading.control as! AXUIElement,
      kAXSelectedTextAttribute as CFString, text as CFString) == .success
  }
}

// Subscribe only while a snapshot exists. AX sends metadata, never a stream of selected text.
@AXWorker enum SelectionFocus {
  private struct Watch {
    let observer: AXObserver
    let invalidate: @MainActor @Sendable () -> Void
  }
  private static var watches: [UUID: Watch] = [:]

  static func start(
    _ id: UUID, reading: SelectionReading,
    invalidate: @escaping @MainActor @Sendable () -> Void
  ) {
    guard !Task.isCancelled, CFGetTypeID(reading.control) == AXUIElementGetTypeID() else { return }
    guard let observer = create(reading.pid), !Task.isCancelled else { return }
    register(observer, reading)
    guard !Task.isCancelled else { return }
    watches[id] = Watch(observer: observer, invalidate: invalidate)
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }

  private nonisolated static func create(_ pid: pid_t) -> AXObserver? {
    var observer: AXObserver?
    guard AXObserverCreate(pid, selectionFocusChanged, &observer) == .success else { return nil }
    return observer
  }

  nonisolated static func notify(_ observer: AXObserver) {
    let key = ObjectIdentifier(observer)
    Task { @AXWorker in
      if let watch = watches.values.first(where: { ObjectIdentifier($0.observer) == key }) {
        await watch.invalidate()
      }
    }

  }

  private static func register(_ observer: AXObserver, _ reading: SelectionReading) {
    let app = AXUIElementCreateApplication(reading.pid)
    AXUIElementSetMessagingTimeout(app, 0.15)
    for name in [kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification] {
      AXObserverAddNotification(observer, app, name as CFString, nil)
    }
    let control = reading.control as! AXUIElement
    for name in [kAXSelectedTextChangedNotification, kAXUIElementDestroyedNotification] {
      AXObserverAddNotification(observer, control, name as CFString, nil)
    }
  }

  static func stop(_ id: UUID) {
    guard let old = watches.removeValue(forKey: id) else { return }
    CFRunLoopRemoveSource(
      CFRunLoopGetMain(), AXObserverGetRunLoopSource(old.observer), .commonModes)
  }
}

private func selectionFocusChanged(
  _ observer: AXObserver, _ element: AXUIElement,
  _ notification: CFString, _ context: UnsafeMutableRawPointer?
) {
  SelectionFocus.notify(observer)
}

// Wake one bounded focus retry on Chrome's first focus change. The notification
// carries no trusted selection. Every wake still goes through the regular checks.
@AXWorker final class ChromeFocusWake {
  // Never route a queued callback by an observer address that could be reused.
  // AX treats the registration number as opaque context and never dereferences it.
  private static var nextID: UInt = 0
  private static var active: [UInt: ChromeFocusWake] = [:]
  private let id: UInt
  private var stopped = false

  init() {
    Self.nextID += 1
    id = Self.nextID
  }
  private var observer: AXObserver?
  private var waiting: Task<Void, Never>?
  private var fired = false
  private var consumed = false

  func subscribe(_ pid: pid_t, app: AXUIElement) -> Bool {
    guard !stopped, !fired, observer == nil, !Task.isCancelled,
      let observer = Self.makeObserver(pid), !Task.isCancelled,
      AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString,
        UnsafeMutableRawPointer(bitPattern: id)) == .success, !Task.isCancelled
    else { return false }
    self.observer = observer
    Self.active[id] = self
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    return true
  }

  private nonisolated static func makeObserver(_ pid: pid_t) -> AXObserver? {
    var observer: AXObserver?
    guard AXObserverCreate(pid, chromeFocusChanged, &observer) == .success else { return nil }
    return observer
  }

  nonisolated static func notify(_ id: UInt) {
    Task { @AXWorker in active[id]?.signal() }
  }

  func signal() {
    guard !stopped, !fired else { return }
    fired = true
    detach()
    waiting?.cancel()
  }

  func wait(until target: ContinuousClock.Instant) async throws -> Bool {
    try Task.checkCancellation()
    guard !stopped else { throw CancellationError() }
    if !fired || consumed {
      let timer = Task<Void, Never> {
        try? await Task.sleep(until: target, clock: .continuous)
      }
      waiting = timer
      await withTaskCancellationHandler {
        await timer.value
      } onCancel: {
        timer.cancel()
      }
      waiting = nil
    }
    try Task.checkCancellation()
    guard !stopped else { throw CancellationError() }
    guard !consumed else { return false }
    consumed = fired
    return fired
  }

  func stop() {
    stopped = true
    waiting?.cancel()
    detach()
  }

  private func detach() {
    if let observer {
      Self.active.removeValue(forKey: id)
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
      self.observer = nil
    }
  }
}

private func chromeFocusChanged(
  _ observer: AXObserver, _ element: AXUIElement,
  _ notification: CFString, _ context: UnsafeMutableRawPointer?
) {
  if let context { ChromeFocusWake.notify(UInt(bitPattern: context)) }
}
