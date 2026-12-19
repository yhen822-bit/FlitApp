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

  func read(pid: pid_t, limit: Int, geometry: Bool) -> SelectionReading? {
    var range = CFRange()
    guard let (window, control) = focused(pid),
      let raw = attribute(control, kAXSelectedTextRangeAttribute),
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
