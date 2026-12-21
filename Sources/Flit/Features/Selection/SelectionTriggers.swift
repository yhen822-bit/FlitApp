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

struct SelectionMouseGesture {
  private var start: CGPoint?
  private var dragged = false
  private var doubleClick = false

  mutating func down(at point: CGPoint, clickCount: Int) {
    start = point
    dragged = false
    doubleClick = clickCount == 2
  }

  mutating func drag(to point: CGPoint) {
    guard let start, !dragged else { return }
    dragged = hypot(point.x - start.x, point.y - start.y) >= 3
  }

  mutating func up() -> Bool {
    defer { self = Self() }
    return start != nil && (dragged || doubleClick)
  }
}

@MainActor final class SelectionTriggers {
  // Compare only the aggregate counter. Never register Esc before the panel is
  // visible or inspect what the user typed in another application.
  var keyDownCount: () -> UInt32 = {
    CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
  }
  var compatibility = false
  var delayMilliseconds = 300

  // TextEdit can deliver the selection change from mouse-up after the first AX read.
  // Let that notification settle before attaching the snapshot's invalidation observer.
  var mouseCaptureDelay: Duration {
    .milliseconds(max(32, min(1500, delayMilliseconds)))
  }
  var canWake: () -> Bool = { true }
  var willWake: () -> Void = {}
  enum Trigger: Sendable { case hotkey, mouse, doubleOption }

  private let service: SelectionCaptureService
  private let deliver: (SelectionSnapshot?, Trigger) -> Void
  private var monitor: Any?
  private var pending: Task<Void, Never>?
  private var taps = SelectionOptionTaps()
  private var mouse = SelectionMouseGesture()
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
    service.setMouseEnabled(mouse)
    var mask: NSEvent.EventTypeMask = []
    if mouse { mask.formUnion([.leftMouseDown, .leftMouseDragged, .leftMouseUp]) }
    if doubleOption { mask.insert(.flagsChanged) }
    guard !mask.isEmpty else { return }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
      MainActor.assumeIsolated { self?.handle(event) }
    }
  }

  func stop() {
    service.setMouseEnabled(false)
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    cancel()
  }

  func cancel() {
    pending?.cancel()
    pending = nil
    mouse = SelectionMouseGesture()
    gestureGeneration = nil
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
      mouse = SelectionMouseGesture()
      gestureGeneration = service.generation
    }
    switch event.type {
    case .leftMouseDown:
      cancel()
      gestureGeneration = service.generation
      // Use the position recorded at event time even if the main queue was busy.
      mouse.down(at: event.locationInWindow, clickCount: event.clickCount)
    case .leftMouseDragged:
      mouse.drag(to: event.locationInWindow)
    case .leftMouseUp:
      if mouse.up() { wake(.mouse) }
    case .flagsChanged:
      guard event.keyCode == kVK_Option || event.keyCode == kVK_RightOption else {
        taps = SelectionOptionTaps()
        return
      }
      let flags = event.modifierFlags.intersection([.option, .command, .shift, .control, .function])
      // Compare only the system counter. No key-down monitor or key contents.
      if taps.change(
        optionOnly: flags == .option, released: flags.isEmpty, time: event.timestamp,
        keyCount: keyDownCount())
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
    let keys = trigger == .mouse ? keyDownCount() : nil
    let delay = mouseCaptureDelay
    let generation = service.generation
    pending = Task { [weak self, service] in
      if trigger == .mouse {
        do { try await Task.sleep(for: delay) } catch { return }
      }
      guard !Task.isCancelled, service.generation == generation, self?.canWake() == true else { return }
      if let keys, keys != self?.keyDownCount() { return }
      let snapshot = await service.capture(
        allowManualCopy: trigger != .mouse && self?.compatibility == true, explicit: trigger != .mouse)
      guard !Task.isCancelled, self?.canWake() == true else { return }
      if let keys, keys != self?.keyDownCount() {
        service.invalidate()
        return
      }
      self?.deliver(snapshot, trigger)
    }
  }
}
