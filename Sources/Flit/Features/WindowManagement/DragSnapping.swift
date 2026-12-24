import AppKit
import Carbon.HIToolbox
import SwiftUI

extension ScreenArea {
  /// The screens now, as window management sees them: those the system has, or, in an
  /// inspection session that its harness tells of others, those (`told()`).
  @MainActor static func now() -> [ScreenArea] {
    let told = told()
    if !told.isEmpty { return told }
    guard let primary = NSScreen.screens.first else { return [] }
    return NSScreen.screens.map {
      var area = ScreenArea.fromAppKit(
        frame: $0.frame, visible: $0.visibleFrame, primaryTop: primary.frame.maxY)
      area.displayID =
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
      return area
    }
  }
}

/// The window under the pointer while a button is held: read and moved on the accessibility
/// executor, so that no request waits on the main thread.
@AXWorker final class DraggedWindow {
  let target: WindowTarget
  /// Where the pointer is, as the observer last saw it.
  private let pointer: @MainActor () -> CGPoint

  init(_ target: WindowTarget, pointer: @escaping @MainActor () -> CGPoint) {
    self.target = target
    self.pointer = pointer
  }

  /// The window's frame and the pointer now.
  func read() async -> DragProof.Sample? {
    let point = await pointer()
    guard let frame = target.frame() else { return nil }
    return DragProof.Sample(frame: frame, pointer: point)
  }

  /// Whether it is an ordinary window that can be moved and resized.
  func fits() -> Bool { LayoutWindows.facts(target).map(LayoutCandidates.fits) == true }

  /// A window found under the pointer, with the process it belongs to.
  struct Found: Sendable {
    let window: WindowTarget
    let pid: pid_t
  }

  /// The window under a point of the screen, whatever part of it is under the pointer.
  static func under(_ point: CGPoint) -> Found? {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(
      AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
      let hit
    else { return nil }
    var element = hit
    for _ in 0..<32 {
      var role: CFTypeRef?
      guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success
      else { return nil }
      if role as? String == kAXWindowRole {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return Found(window: WindowTarget(pid: pid, element: element), pid: pid)
      }
      var parent: CFTypeRef?
      guard
        AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
        let parent, CFGetTypeID(parent) == AXUIElementGetTypeID()
      else { return nil }
      element = (parent as! AXUIElement)
    }
    return nil
  }

  /// The window for the observer to read, on the executor where it is read.
  static func make(_ found: Found, pointer: @escaping @MainActor () -> CGPoint) -> DraggedWindow {
    DraggedWindow(found.window, pointer: pointer)
  }

  enum Outcome: Equatable {
    /// The window after the command had its say.
    case applied(CGRect)
    /// Let go, the window moved by itself: it is on its way by another's hand, the system's own
    /// tiling usually, and is left to it.
    case deferred
    /// Gone, or no longer where it could be read.
    case gone
    /// The command would not do it; the window is back where it was let go.
    case refused(String)
  }

  /// Carries out what the preview showed, once the button was let go.
  func snap(_ target: SnapTarget, screens: [ScreenArea], options: WindowOptions) async -> Outcome {
    guard let first = self.target.frame() else { return .gone }
    try? await Task.sleep(for: .milliseconds(120))
    guard let settled = self.target.frame() else { return .gone }
    guard settled.isNear(first) else { return .deferred }
    // Dragged by hand since its last step, the window starts its cycle over.
    WindowTarget.cycle = nil
    if let problem = await self.target.apply(
      target.command, screens: screens, options: options, unfocused: true)
    {
      return .refused(problem)
    }
    return .applied(self.target.frame() ?? .zero)
  }
}

/// The picture of where a dragged window would go. It takes no click: the button let go over
/// it reaches the window being dragged.
struct SnapPreviewShape: View {
  let text: String
  @Environment(\.accessibilityReduceTransparency) private var solid

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    shape
      .fill(Color.accentColor.opacity(solid ? 0.45 : 0.22))
      .overlay(shape.strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 3))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: text))
      .accessibilityIdentifier("snap.preview")
  }
}

@MainActor
final class SnapPreview {
  private var panel: NSPanel?

  /// Shows the picture over a frame of the screen, or moves it there.
  func show(_ rect: CGRect, saying text: String) {
    guard let top = NSScreen.screens.first?.frame.maxY else { return }
    let panel = self.panel ?? make()
    self.panel = panel
    panel.contentView = NSHostingView(rootView: SnapPreviewShape(text: text))
    panel.setFrame(ScreenArea.flip(rect, primaryTop: top), display: false)
    if panel.isVisible { return }
    panel.orderFrontRegardless()
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    panel.alphaValue = 0
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.12
      panel.animator().alphaValue = 1
    }
  }

  func hide() {
    guard let panel else { return }
    panel.orderOut(nil)
    panel.alphaValue = 1
  }

  private func make() -> NSPanel {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
      defer: false)
    panel.isReleasedWhenClosed = false
    panel.isRestorable = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .floating
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.animationBehavior = .none
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    return panel
  }
}

/// What the observer does, a line at a time, for a check session that is given a file to write
/// it to. Nothing is written otherwise.
actor SnapTrace {
  private var handle: FileHandle?
  let on: Bool

  init(path: String?) {
    if let path { FileManager.default.createFile(atPath: path, contents: nil) }
    handle = path.flatMap { FileHandle(forWritingAtPath: $0) }
    on = handle != nil
  }

  func note(_ line: String) {
    guard let handle else { return }
    let stamp = String(
      format: "%.3f", Date.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
    handle.write((stamp + " " + line + "\n").data(using: .utf8)!)
  }
}

/// Watches the left button while the setting is on, and shows where a dragged window would go
/// if it came to an edge of its screen. Nothing is asked of a window until the button is let
/// go, and then only what a window command asks. A click, text or a file dragged inside a
/// window, a resize and a window on its way to another screen show nothing.
///
/// Nothing is installed while the setting is off. On, one monitor sees the left-button events
/// of other applications, and for as long as the button is held one more sees their key
/// events, for the escape key alone: each is compared to that one key code and nothing of any
/// key is kept. No event is consumed and none is sent.
@MainActor
final class DragSnapping {
  static let key = "snapDragging"
  /// The pointer must move this far, in points, before a window is read at all.
  static let leastMovement: CGFloat = 6
  /// How long between two readings of a window.
  static let readingInterval = ContinuousClock.Duration.milliseconds(40)

  /// Which processes this session may act on the windows of, or lay out from a saved layout:
  /// nil for every application, as the installed Flit does. An inspection session has only the
  /// processes a harness names, each by its number and by when it started, in
  /// `FLIT_INSPECTION_SNAP_PIDS` as `number:start`, one a comma; named none, it snaps nothing,
  /// whoever drags, and offers no window to a panel. A process that has one of the numbers
  /// since is not one of them, and nor is one that cannot be read.
  nonisolated static func permitted(environment: [String: String], inspection: String?) -> Set<ProcessIdentity>? {
    guard inspection != nil else { return nil }
    return Set((environment["FLIT_INSPECTION_SNAP_PIDS"] ?? "").split(separator: ",").compactMap { ProcessIdentity($0) })
  }

  /// Whether this session may act on a window of a process.
  nonisolated static func permitted(_ pid: pid_t, among processes: Set<ProcessIdentity>?) -> Bool {
    guard let processes else { return true }
    return ProcessIdentity.of(pid).map { processes.contains($0) } ?? false
  }

  /// The processes this session may write to at all, read from what it was launched with each
  /// time: every frame it sets goes past this, by whichever way the write comes, a command, a
  /// restore, a snap, a pair, a place of a layout or a minimize. What a page lists and what a
  /// command is run on are decided before; this is what holds when the window written is not
  /// the one the command was about, as the other of a pair is.
  nonisolated static var sessionPermitted: Set<ProcessIdentity>? {
    permitted(environment: ProcessInfo.processInfo.environment, inspection: Preferences.inspectionID)
  }

  private let permitted: Set<ProcessIdentity>?
  private let trace: SnapTrace
  private let traced: Bool
  private let options: () -> WindowOptions
  private let notify: (String) -> Void
  private let preview = SnapPreview()

  private var mouse: Any?
  private var keys: Any?
  private(set) var watching = false
  /// Raised whenever a drag ends, so that a reading still on its way is dropped.
  private var generation = 0
  /// The top of the primary screen, as AppKit counts; the pointer comes in that way.
  private var top: CGFloat = 0
  private var latest: CGPoint = .zero
  private var pressed: CGPoint?
  private var screens: [ScreenArea] = []
  private var proof = DragProof()
  private var window: DraggedWindow?
  /// The process of that window.
  private var pid: pid_t = 0
  private var reading = false
  private var readAt = ContinuousClock.now
  private var following = false
  private var zone: SnapTarget?
  private var cancelled = false
  private var givenUp = false

  init(
    permitted: Set<ProcessIdentity>? = DragSnapping.permitted(
      environment: ProcessInfo.processInfo.environment, inspection: Preferences.inspectionID),
    trace: String? = ProcessInfo.processInfo.environment["FLIT_INSPECTION_TRACE"],
    options: @escaping () -> WindowOptions = { .init() },
    notify: @escaping (String) -> Void = { _ in }
  ) {
    self.permitted = permitted
    let trace = SnapTrace(path: trace)
    self.trace = trace
    traced = trace.on
    self.options = options
    self.notify = notify
  }

  /// Starts or stops the watches by the setting and the permission, as they are now.
  func refresh() {
    let wanted = Preferences.current.bool(forKey: Self.key) && AXIsProcessTrusted()
    guard wanted != watching else { return }
    if wanted {
      mouse = NSEvent.addGlobalMonitorForEvents(
        matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
      ) { [weak self] event in
        MainActor.assumeIsolated { self?.receive(event) }
      }
      watching = mouse != nil
      note(watching ? "watching" : "could not watch the left button")
    } else {
      unwatch()
    }
  }

  func unwatch() {
    if let mouse { NSEvent.removeMonitor(mouse) }
    mouse = nil
    watching = false
    forgetKeys()
    let midDrag = following || pressed != nil
    end()
    preview.hide()
    if midDrag { note("stopped watching in the middle of a drag") }
    note("not watching")
  }

  private func note(_ line: String) {
    guard traced else { return }
    let trace = self.trace
    Task { await trace.note(line) }
  }

  private func forgetKeys() {
    if let keys { NSEvent.removeMonitor(keys) }
    keys = nil
  }

  /// The drag ends: nothing is followed until the button is pressed again.
  private func end() {
    generation += 1
    pressed = nil
    window = nil
    pid = 0
    following = false
    zone = nil
    proof.end()
  }

  /// The pointer of an event, in the coordinates of screens and windows.
  private func point(_ event: NSEvent) -> CGPoint {
    let location = event.locationInWindow
    return CGPoint(x: location.x, y: top - location.y)
  }

  private func receive(_ event: NSEvent) {
    guard watching else { return }
    switch event.type {
    case .leftMouseDown: down(at: point(event))
    case .leftMouseDragged: dragged(to: point(event))
    case .leftMouseUp: up(at: point(event))
    default: break
    }
  }

  private func down(at point: CGPoint) {
    end()
    top = NSScreen.screens.first?.frame.maxY ?? 0
    latest = point
    pressed = point
    screens = ScreenArea.now()
    cancelled = false
    givenUp = false
    keys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      MainActor.assumeIsolated {
        if event.keyCode == kVK_Escape { self?.escape() }
      }
    }
    note("down at \(point)")
  }

  /// Escape, for the rest of this drag: nothing shows again until the button is let go.
  private func escape() {
    guard pressed != nil, !cancelled else { return }
    cancelled = true
    zone = nil
    preview.hide()
    note("cancelled by escape\(following ? " while following" : "")")
  }

  private func dragged(to point: CGPoint) {
    latest = point
    guard let pressed, !givenUp, !cancelled else { return }
    if following {
      // Only a window that really is being dragged shows anything where it comes to an edge.
      let next = Snapping.target(at: point, screens: screens)
      guard next != zone else { return }
      zone = next
      if let next {
        show(next)
      } else {
        preview.hide()
        note("off the edges")
      }
      return
    }
    guard hypot(point.x - pressed.x, point.y - pressed.y) >= Self.leastMovement, !reading,
      ContinuousClock.now - readAt >= Self.readingInterval
    else { return }
    reading = true
    readAt = .now
    Task { await read() }
  }

  /// Reads the window under the pointer, then whether it goes with the pointer.
  private func read() async {
    defer { reading = false }
    let generation = self.generation
    guard pressed != nil, !cancelled, !givenUp else { return }
    if let window {
      guard let next = await window.read() else {
        lose("the window could no longer be read")
        return
      }
      guard generation == self.generation else { return }
      switch proof.check(next) {
      case .follows:
        following = true
        note("following the window of process \(pid)")
        zone = Snapping.target(at: latest, screens: screens)
        if let zone { show(zone) }
      case .other:
        lose("the window does not go with the pointer")
      case .wait:
        break
      }
      return
    }
    let point = latest
    guard let under = await DraggedWindow.under(point), under.pid != 0,
      under.pid != ProcessInfo.processInfo.processIdentifier,
      Self.permitted(under.pid, among: permitted)
    else {
      lose("nothing that may be snapped is under the pointer")
      return
    }
    let pid = under.pid
    let found = await DraggedWindow.make(under, pointer: { [weak self] in self?.latest ?? point })
    guard await found.fits(), let first = await found.read() else {
      lose("the window under the pointer cannot be moved and resized")
      return
    }
    guard generation == self.generation else { return }
    window = found
    self.pid = pid
    proof.begin(first)
    note("reading the window of process \(pid)")
  }

  private func lose(_ why: String) {
    note("given up: \(why)")
    givenUp = true
    window = nil
    following = false
    zone = nil
    proof.end()
    preview.hide()
  }

  private func show(_ zone: SnapTarget) {
    guard following, !cancelled else { return }
    let options = options()
    guard let frame = zone.frame(edge: options.edge, gap: options.gap, widths: options.sideWidths)
    else { return }
    preview.show(frame, saying: Strings.snapRelease(zone.command.title))
    note("preview \(zone.command.id) at \(frame)")
  }

  private func up(at point: CGPoint) {
    latest = point
    forgetKeys()
    guard pressed != nil else { return }
    let held = following
    let screens = self.screens
    // Shown to the last: the pointer may have left the zone after its last event.
    let target = zone.flatMap { Snapping.target(at: point, screens: screens) == $0 ? $0 : nil }
    let window = self.window
    end()
    preview.hide()
    guard held, let window else {
      note("let go: nothing was shown")
      return
    }
    guard !cancelled, let target else {
      note(cancelled ? "let go: cancelled" : "let go: off the edges")
      return
    }
    note("let go on \(target.command.id)")
    let options = options()
    Task {
      switch await window.snap(target, screens: screens, options: options) {
      case .applied(let frame): self.note("applied \(target.command.id): the window at \(frame)")
      case .deferred: self.note("left alone: the window moved by itself once it was let go")
      case .gone: self.note("left alone: the window could not be read")
      case .refused(let problem):
        self.note("refused: \(problem)")
        self.notify(problem)
      }
    }
  }
}
