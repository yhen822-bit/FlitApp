import AppKit
import Carbon.HIToolbox

struct SelectionSnapshot: Sendable {
  let text: String
  let anchor: NSRect
  let isEditable: Bool
  let needsManualCopy: Bool
  fileprivate let id: UUID
}

struct SelectionContext: Sendable {
  let pid: pid_t
  let bundleID: String
  let primaryHeight: CGFloat
  let pointer: CGPoint

  func anchor(_ bounds: CGRect?) -> CGRect {
    guard let bounds, bounds.width > 0, bounds.height > 0,
      bounds.maxY.isFinite, bounds.maxX.isFinite, bounds.minX.isFinite
    else { return CGRect(origin: pointer, size: CGSize(width: 1, height: 1)) }
    return CGRect(
      x: bounds.minX, y: primaryHeight - bounds.maxY,
      width: bounds.width, height: bounds.height)
  }
}

// Confine both live AX references and synthetic identities to the AX executor.
@AXWorker final class SelectionReading {
  let window: CFTypeRef
  let control: CFTypeRef
  nonisolated let pid: pid_t
  nonisolated let range: NSRange
  nonisolated let text: String
  nonisolated let bounds: CGRect?
  nonisolated let unsupported: Bool
  nonisolated let editable: Bool

  init(
    pid: pid_t, window: CFTypeRef, control: CFTypeRef, range: NSRange, text: String,
    bounds: CGRect?, editable: Bool, unsupported: Bool = false
  ) {
    self.unsupported = unsupported
    self.pid = pid
    self.window = window
    self.control = control
    self.range = range
    self.text = text
    self.bounds = bounds
    self.editable = editable
  }

  func matches(_ other: SelectionReading) -> Bool {
    unsupported == other.unsupported && pid == other.pid && CFEqual(window, other.window)
      && CFEqual(control, other.control)
      && range == other.range && text.utf16.elementsEqual(other.text.utf16)
  }
}

@AXWorker protocol SelectionSource: Sendable {
  func read(pid: pid_t, limit: Int, geometry: Bool) -> SelectionReading?
  func isNativeSafariField(_ reading: SelectionReading) -> Bool
  func write(_ text: String, to reading: SelectionReading, deadline: ContinuousClock.Instant)
    -> Bool
}

extension SelectionSource {
  func replace(
    _ original: SelectionReading, with text: String, limit: Int,
    deadline: ContinuousClock.Instant, safari: Bool
  ) -> Bool {
    guard original.editable, !Task.isCancelled, ContinuousClock.now < deadline,
      !safari || isNativeSafariField(original),
      let current = read(pid: original.pid, limit: limit, geometry: false),
      current.editable, original.matches(current), !Task.isCancelled,
      ContinuousClock.now < deadline
    else { return false }
    return write(text, to: current, deadline: deadline)
  }
}

enum SelectionAttempt: Sendable {
  case empty, unavailable, selection(SelectionReading)
}

@MainActor final class SelectionCaptureService {
  var onInvalidated: (() -> Void)?
  var excludedBundleIDs: Set<String> = [] {
    didSet {
      if let preparation, excludedBundleIDs.contains(preparation.bundleID) { cancelPreparation() }
      invalidate()
    }
  }
  private static let chromeID = "com.google.Chrome"
  // Orca can require a second gesture if accessibility is first requested after mouse-up.
  private static let preflightHosts: Set<String> = [chromeID, "com.stablyai.orca"]
  private static let embeddedHosts: Set<String> = [
    "com.openai.codex", "com.alibaba.dingtalkmac", "com.stablyai.orca",
    "com.google.antigravity", "dev.zcode.app",
  ]
  private var mouseEnabled = false
  private var prepared = Set<pid_t>()
  private var awaitingForeground = false
  private(set) var preparation: (pid: pid_t, bundleID: String, task: Task<Void, Never>)?
  private let prepare: (@AXWorker @Sendable (pid_t) async -> Bool)?
  var maximumLength = 4096 { didSet { invalidate() } }
  private let source: any SelectionSource
  private let context: () -> SelectionContext?
  private let lifetime: Duration
  private(set) var generation = UUID()
  private var active: (reading: SelectionReading, deadline: ContinuousClock.Instant, safari: Bool)?
  private var focus: Task<Void, Never>?
  private var expiration: Task<Void, Never>?
  private var writing: Task<Bool, Never>?
  private var reading: Task<SelectionAttempt, Never>?
  private(set) var unavailable: (anchor: CGRect, supportsManualCopy: Bool)?

  convenience init() {
    self.init(source: SelectionAXSource(), prepare: { await SelectionAXSource().prepareAccessibility(pid: $0) }) {
      guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
        let app = NSWorkspace.shared.frontmostApplication, app != .current, !app.isTerminated,
        let bundle = app.bundleIdentifier, let primary = NSScreen.screens.first
      else { return nil }
      return SelectionContext(
        pid: app.processIdentifier, bundleID: bundle,
        primaryHeight: primary.frame.maxY, pointer: NSEvent.mouseLocation)
    }
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      self, selector: #selector(didDeactivate(_:)), name: NSWorkspace.didDeactivateApplicationNotification,
      object: nil)
    center.addObserver(self, selector: #selector(didActivate(_:)),
      name: NSWorkspace.didActivateApplicationNotification, object: nil)
    center.addObserver(self, selector: #selector(terminated(_:)),
      name: NSWorkspace.didTerminateApplicationNotification, object: nil)
  }

  @objc private func didDeactivate(_ notification: Notification) {
    let previous = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    focusLost(previous: previous?.processIdentifier)
  }

  func focusLost(previous: pid_t? = nil) {
    // AppKit may announce the new activation before the previous deactivation.
    // Only preserve preparation if its own process is still eligible and frontmost.
    if let pending = preparation,
      previous == nil || previous == pending.pid || (!awaitingForeground && allowed()?.pid != pending.pid) {
      cancelPreparation()
    }
    invalidate()
  }

  @objc private func terminated(_ notification: Notification) {
    guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      let bundle = app.bundleIdentifier, Self.preflightHosts.contains(bundle) else { return }
    forgetHost(app.processIdentifier)
  }

  func forgetHost(_ pid: pid_t) {
    prepared.remove(pid)
    if preparation?.pid == pid { cancelPreparation() }
  }

  private func cancelPreparation() {
    preparation?.task.cancel()
    preparation = nil
    awaitingForeground = false
  }

  func setMouseEnabled(_ enabled: Bool) {
    mouseEnabled = enabled
    if enabled { activated() } else { cancelPreparation() }
  }

  @objc private func didActivate(_ notification: Notification) {
    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    activatedHost(app?.processIdentifier, bundleID: app?.bundleIdentifier)
  }

  func activated() {
    let app = allowed()
    activatedHost(app?.pid, bundleID: app?.bundleID)
  }

  func activatedHost(_ pid: pid_t?, bundleID: String?) {
    if preparation?.pid != pid || preparation?.bundleID != bundleID { cancelPreparation() }
    guard mouseEnabled, let prepare, let pid, let bundleID, Self.preflightHosts.contains(bundleID),
      !excludedBundleIDs.contains(bundleID),
      !prepared.contains(pid), preparation == nil else { return }
    // Workspace notifications can lead frontmostApplication. Recheck only
    // local eligibility until the announced PID matches, without any AX calls.
    awaitingForeground = allowed()?.pid != pid
    let task = Task { [weak self, prepare] in
      defer {
        if !Task.isCancelled {
          self?.preparation = nil
          self?.awaitingForeground = false
        }
      }
      for delay in [0, 20, 60, 120] {
        if delay > 0 {
          do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
        }
        guard !Task.isCancelled, self?.mouseEnabled == true else { return }
        guard let current = self?.allowed(), current.pid == pid,
          current.bundleID == bundleID else {
          if self?.awaitingForeground == true { continue }
          return
        }
        self?.awaitingForeground = false
        guard await prepare(pid), !Task.isCancelled else { return }
        self?.prepared.insert(pid)
        return
      }
    }
    preparation = (pid, bundleID, task)
  }

  init(
    source: any SelectionSource, lifetime: Duration = .seconds(30),
    prepare: (@AXWorker @Sendable (pid_t) async -> Bool)? = nil,
    context: @escaping () -> SelectionContext?
  ) {
    self.prepare = prepare
    self.source = source
    self.context = context
    self.lifetime = lifetime
  }

  func invalidate() {
    unavailable = nil
    if let focus {
      focus.cancel()
      self.focus = nil
      let id = generation
      Task { await SelectionFocus.stop(id) }
    }
    generation = UUID()
    expiration?.cancel()
    reading?.cancel()
    writing?.cancel()
    expiration = nil
    reading = nil
    writing = nil
    guard active != nil else { return }
    active = nil
    onInvalidated?()
  }

  private func allowed() -> SelectionContext? {
    guard let app = context(), !app.bundleID.isEmpty, !excludedBundleIDs.contains(app.bundleID)
    else { return nil }
    return app
  }

  func valid(_ snapshot: SelectionSnapshot) async -> Bool {
    guard let active, generation == snapshot.id, allowed()?.pid == active.reading.pid,
      ContinuousClock.now < active.deadline
    else { return false }
    guard
      let current = await source.read(
        pid: active.reading.pid, limit: maximumLength, geometry: false),
      await active.reading.matches(current), !Task.isCancelled, generation == snapshot.id,
      allowed()?.pid == active.reading.pid, ContinuousClock.now < active.deadline
    else { return false }
    return true
  }

  func capture(allowManualCopy: Bool = false, explicit: Bool = false) async -> SelectionSnapshot? {
    guard !Task.isCancelled else { return nil }
    invalidate()
    guard let app = allowed(), maximumLength > 0 else { return nil }
    let id = generation
    let limit = maximumLength
    let chrome = app.bundleID == Self.chromeID
    let embedded = Self.embeddedHosts.contains(app.bundleID.lowercased())
    let safari = app.bundleID == "com.apple.Safari"
    let task = Task { @AXWorker [source] () -> SelectionAttempt in
      guard !Task.isCancelled else { return .empty }
      if let ax = source as? SelectionAXSource, chrome || safari || embedded {
        return await ax.browserSelection(
          pid: app.pid, requestFocus: chrome || embedded,
          explainEmptyGroup: explicit && embedded, limit: limit)
      }
      guard let value = source.read(pid: app.pid, limit: limit, geometry: true) else {
        if explicit, let ax = source as? SelectionAXSource, ax.missingWebRange(pid: app.pid) {
          return .unavailable
        }
        return .empty
      }
      return .selection(value)
    }
    reading = task
    let result = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    guard generation == id else { return nil }
    reading = nil
    guard !Task.isCancelled, let now = allowed(), now.pid == app.pid, now.bundleID == app.bundleID
    else { return nil }
    if case .unavailable = result { unavailable = (now.anchor(nil), false) }
    guard case .selection(let value) = result, value.pid == app.pid else { return nil }
    if embedded && value.unsupported && !allowManualCopy {
      unavailable = (now.anchor(nil), true)
      return nil
    }
    guard
      value.unsupported ? allowManualCopy : value.range.length > 0, value.range.length <= limit,
      value.text.utf16.count <= limit,
      value.unsupported || !value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    var editable = !chrome && !embedded && value.editable && !value.unsupported
    if safari && editable {
      editable = await source.isNativeSafariField(value)
      guard generation == id, !Task.isCancelled, allowed()?.pid == app.pid else { return nil }
    }
    let deadline = ContinuousClock.now.advanced(by: lifetime)
    active = (value, deadline, safari)
    if source is SelectionAXSource {
      focus = Task { [weak self] in
        await SelectionFocus.start(id, reading: value) { [weak self] in
          if self?.generation == id { self?.invalidate() }
        }
      }
    }
    expiration = Task { [weak self] in
      try? await Task.sleep(until: deadline, clock: .continuous)
      guard !Task.isCancelled, self?.generation == id else { return }
      self?.invalidate()
    }
    return SelectionSnapshot(
      text: value.text, anchor: app.anchor(value.bounds),
      isEditable: editable, needsManualCopy: value.unsupported, id: id)
  }

  func replace(_ snapshot: SelectionSnapshot, with text: String) async -> Bool {
    guard generation == snapshot.id, let active, writing == nil else { return false }
    defer { if generation == snapshot.id { invalidate() } }
    guard !Task.isCancelled, allowed()?.pid == active.reading.pid, snapshot.isEditable,
      text.utf16.count <= maximumLength
    else { return false }
    let task = Task { @AXWorker [source, maximumLength] in
      source.replace(
        active.reading, with: text, limit: maximumLength, deadline: active.deadline,
        safari: active.safari)
    }
    writing = task
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }
}
