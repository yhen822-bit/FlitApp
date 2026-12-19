import AppKit
import Carbon.HIToolbox

struct SelectionOptionTaps {
  private var down: TimeInterval?
  private var lastUp: TimeInterval?
  private var keys: UInt32 = 0

  mutating func change(
    optionOnly: Bool, released: Bool, time: TimeInterval,
    keyCount: UInt32
  ) -> Bool {
    if optionOnly && down == nil {
      if keyCount != keys { lastUp = nil }
      keys = keyCount
      down = time
    } else if released, let start = down, keyCount == keys, (0...0.25).contains(time - start) {
      down = nil
      if let previous = lastUp, (0...0.4).contains(time - previous) {
        lastUp = nil
        return true
      }
      lastUp = time
    } else {
      self = Self()
    }
    return false
  }
}

@MainActor final class SelectionTriggers {
  var compatibility = false
  var delayMilliseconds = 300
  var canWake: () -> Bool = { true }
  var willWake: () -> Void = {}
  enum Trigger: Sendable { case hotkey, mouse, doubleOption }

  private let service: SelectionCaptureService
  private let deliver: (SelectionSnapshot?, Trigger) -> Void
  private var monitor: Any?
  private var pending: Task<Void, Never>?
  private var taps = SelectionOptionTaps()
  private var start: CGPoint?
  private var dragged = false
  private var gestureGeneration: UUID?

  init(
    service: SelectionCaptureService,
    deliver: @escaping (SelectionSnapshot?, Trigger) -> Void
  ) {
    self.service = service
    self.deliver = deliver
  }

  func configure(mouse: Bool, doubleOption: Bool) {
    stop()
    var mask: NSEvent.EventTypeMask = []
    if mouse { mask.formUnion([.leftMouseDown, .leftMouseDragged, .leftMouseUp]) }
    if doubleOption { mask.insert(.flagsChanged) }
    guard !mask.isEmpty else { return }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
      MainActor.assumeIsolated { self?.handle(event) }
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    cancel()
  }

  func cancel() {
    pending?.cancel()
    pending = nil
    start = nil
    gestureGeneration = nil
    dragged = false
    taps = SelectionOptionTaps()
    service.invalidate()
  }

  func hotkey() { wake(.hotkey) }

  private func handle(_ event: NSEvent) {
    guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else {
      cancel()
      return
    }
    if gestureGeneration != service.generation {
      taps = SelectionOptionTaps()
      start = nil
      dragged = false
      gestureGeneration = service.generation
    }
    switch event.type {
    case .leftMouseDown:
      cancel()
      gestureGeneration = service.generation
      start = NSEvent.mouseLocation
    case .leftMouseDragged:
      guard let start, !dragged else { return }
      let point = NSEvent.mouseLocation
      dragged = hypot(point.x - start.x, point.y - start.y) >= 3
    case .leftMouseUp:
      start = nil
      if dragged { wake(.mouse) }
    case .flagsChanged:
      guard event.keyCode == kVK_Option || event.keyCode == kVK_RightOption else {
        taps = SelectionOptionTaps()
        return
      }
      let flags = event.modifierFlags.intersection([.option, .command, .shift, .control, .function])
      // Compare only the system counter. No key-down monitor or key contents.
      if taps.change(
        optionOnly: flags == .option, released: flags.isEmpty, time: event.timestamp,
        keyCount: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown))
      {
        wake(.doubleOption)
      }
    default: break
    }
  }

  func wake(_ trigger: Trigger) {
    cancel()
    guard canWake() else { return }
    willWake()
    let delay = min(1500, max(0, delayMilliseconds))
    let generation = service.generation
    pending = Task { [weak self, service] in
      if trigger == .mouse {
        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
      }
      guard !Task.isCancelled, service.generation == generation, self?.canWake() == true else { return }
      let snapshot = await service.capture(allowManualCopy: trigger != .mouse && self?.compatibility == true)
      guard !Task.isCancelled, self?.canWake() == true else { return }
      self?.deliver(snapshot, trigger)
    }
  }
}
