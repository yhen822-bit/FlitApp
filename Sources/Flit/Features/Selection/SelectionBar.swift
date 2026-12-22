import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Why the bar shows a message instead of actions.
enum SelectionHint: Equatable, Sendable {
  case nothing, permission, unsupported, unverified, reading

  var symbol: String {
    switch self {
    case .nothing: "text.cursor"
    case .permission: "hand.raised"
    case .unsupported: "questionmark.circle"
    case .unverified: "text.badge.xmark"
    case .reading: "clock"
    }
  }

  var text: String {
    switch self {
    case .nothing: Strings.selectionNothing
    case .permission: Strings.selectionPermission
    case .unsupported: Strings.selectionUnsupported
    case .unverified: Strings.selectionUnverified
    case .reading: Strings.selectionReading
    }
  }
}

enum SelectionTrigger: Equatable {
  case hotkey
  case gesture(SelectionGesture.Release, CGPoint)
}

/// The compact bar over a verified selection of the frontmost application. It never
/// becomes active, reads only that selection, and puts nothing on the pasteboard
/// until the user taps a cell.
@MainActor
final class SelectionBarController: NSObject {
  // Unit tests render offscreen and never listen. The user's session shows the bar;
  // an inspection session also listens once started with --inspect-selection.
  static var displays: Bool { !Preferences.unitTesting }
  static var listens: Bool {
    Preferences.testSuite == nil
      || (Preferences.inspectionID != nil && CommandLine.arguments.contains("--inspect-selection"))
  }
  static let escape = "selection.bar.escape"
  /// Idle seconds before the bar closes itself.
  static let lifetime: Duration = .seconds(20)
  /// Reading offsets after a gesture release, in milliseconds. A native control
  /// commits its selection within a few frames of the release.
  static let gestureOffsets = [0, 16, 32, 48, 64, 96, 130, 170]
  /// Reading offsets after the hotkey. A cold Chromium host needs about two seconds.
  static let hotkeyOffsets = [
    0, 40, 90, 150, 240, 350, 500, 650, 800, 1000, 1200, 1400, 1600, 1800, 2000, 2200, 2400,
    2600,
  ]
  /// Reading offsets after a gesture that asked a cold host to publish its tree.
  /// The wait is bounded by the last one.
  static let coldOffsets = [
    0, 40, 90, 150, 240, 350, 500, 700, 900, 1100, 1300, 1500, 1650, 1800, 1900, 2000, 2100, 2200,
    2300, 2400, 2500, 2600, 2700, 2800,
  ]
  /// A drag ends inside its selection; anything farther is the previous selection.
  static let reach: CGFloat = 30
  /// A click that selects a word ends inside it.
  static let clickReach: CGFloat = 2
  /// A release settles in the source for this long before its change notifications
  /// can be trusted to mean a new selection.
  static let settle: Duration = .milliseconds(120)

  enum Content: Equatable {
    case bar(SelectionBarModel)
    case hint(SelectionHint)
    case input(String, SelectionBarModel)
  }

  let panel = SelectionBarPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  private(set) var preferences = SelectionBarPreferences()
  var maximumLength = 4096
  /// The launcher, a capture, a recording or a modal window has the input.
  var blocked: () -> Bool = { false }
  var keyCount: () -> UInt32 = {
    CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
  }
  /// The application in front, unless it is Flit itself.
  lazy var candidate: () -> (pid: pid_t, bundleID: String)? = {
    guard let app = NSWorkspace.shared.frontmostApplication, app != .current, !app.isTerminated,
      let bundle = app.bundleIdentifier, !bundle.isEmpty
    else { return nil }
    return (app.processIdentifier, bundle)
  }

  // The application in front, unless excluded.
  private func frontmost() -> (pid: pid_t, bundleID: String)? {
    guard let app = candidate(), !preferences.excludes(app.bundleID) else { return nil }
    return app
  }

  private var injected: (any SelectionReadingSource)?
  private var resolved: (any SelectionReadingSource)?
  private var gesture = SelectionGesture()
  private let mouse = SelectionMouseMonitor()
  private var generation = UUID()
  /// The reading started by the last wake. It ends when its result is shown or its
  /// wait is given up, and stays until the bar is dismissed.
  private(set) var work: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private var watchTask: Task<Void, Never>?
  private var watchID: UInt?
  private var monitors: [Any] = []
  private var escapeMonitor: Any?
  private var escapeRegistered = false
  private var session: (token: UUID, pid: pid_t, gesture: Bool, began: Bool)?
  /// Hosts whose selection came with geometry. The others, and hosts not read yet,
  /// get one reading when a gesture begins, to compare with.
  private var placedHosts: Set<pid_t> = []
  private var baseline: (pid: pid_t, reading: Task<SelectionReading, Never>)?
  /// The source reported a change of its selection since the first press of the
  /// gesture in progress, and the observer that reports it.
  private var changed = false
  private var pressWatch: Task<Void, Never>?
  private var pressWatchID: UInt?
  /// The current gesture already asked its host to publish its tree.
  private var requested = false
  /// Where the first press of the current gesture landed, and how many changes
  /// the source reported since. A reading of the first press that came in before
  /// any report is the selection from before the gesture.
  private var pressPoint: CGPoint?
  private var reports = 0
  private var baselineClean = false
  private var anchor = CGRect.zero
  private var bounds: CGRect?
  private(set) var content: Content?
  private(set) var text: String?

  var visible: Bool { panel.isVisible }
  var isActive: Bool { content != nil || work != nil }

  init(source: (any SelectionReadingSource)? = nil) {
    injected = source
    super.init()
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    panel.isMovable = false
    panel.isRestorable = false
    panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
    panel.onEscape = { [weak self] in self?.dismiss() }
    mouse.handle = { [weak self] in self?.handle($0) }
    if Self.listens {
      let center = NSWorkspace.shared.notificationCenter
      center.addObserver(
        self, selector: #selector(focusChanged),
        name: NSWorkspace.didActivateApplicationNotification, object: nil)
      center.addObserver(
        self, selector: #selector(focusChanged),
        name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
      center.addObserver(
        self, selector: #selector(terminated(_:)),
        name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }
  }

  isolated deinit {
    mouse.stop()
    panel.orderOut(nil)
  }

  private func reader() async -> (any SelectionReadingSource)? {
    if let injected { return injected }
    if let resolved { return resolved }
    let made = await Task { @AXWorker in SelectionAXReader() }.value
    resolved = made
    return made
  }

  static func saved(from defaults: UserDefaults = Preferences.current) -> SelectionBarPreferences {
    defaults.read(SelectionBarPreferences.key, fallback: SelectionBarPreferences())
  }

  /// A change from Settings: kept in this user's preferences, then applied.
  func update(_ preferences: SelectionBarPreferences, keys: Hotkeys) {
    try? Preferences.current.write(preferences, key: SelectionBarPreferences.key)
    configure(preferences, keys: keys)
  }

  /// Applies settings: the hotkey is registered while enabled and the mouse is
  /// watched only while a gesture is on.
  func configure(_ preferences: SelectionBarPreferences, keys: Hotkeys) {
    let wasEnabled = self.preferences.enabled
    self.preferences = preferences
    if preferences.enabled, !wasEnabled {
      keys.installDefault(.selectionBar, for: SelectionBarPreferences.shortcutName)
    }
    keys.setEnabled(preferences.enabled, for: SelectionBarPreferences.shortcutName)
    if Self.listens && preferences.listensToMouse { mouse.start() } else { mouse.stop() }
    if !preferences.enabled { dismiss() }
  }

  /// Hotkeys of this controller, called first by the shared Carbon dispatcher.
  func route(_ name: String) -> Bool {
    if name == Self.escape {
      dismiss()
      return true
    }
    if name == SelectionBarPreferences.shortcutName {
      wake(.hotkey)
      return true
    }
    return false
  }

  func wake(_ trigger: SelectionTrigger) {
    guard preferences.enabled, !blocked(), let target = frontmost() else { return }
    dismiss()
    let token = UUID()
    generation = token
    let keys = keyCount()
    work = Task { [weak self] in
      guard let self, let source = await self.reader() else { return }
      let limit = self.maximumLength
      switch trigger {
      case .hotkey:
        await self.hotkey(target.pid, source: source, limit: limit, token: token, keys: keys)
      case .gesture(let release, let point):
        await self.afterGesture(
          target.pid, release: release, point: point, source: source, limit: limit, token: token,
          keys: keys)
      }
    }
  }

  private func hotkey(
    _ pid: pid_t, source: any SelectionReadingSource, limit: Int, token: UUID, keys: UInt32
  ) async {
    let start = ContinuousClock.now
    var progress = false
    for (index, offset) in Self.hotkeyOffsets.enumerated() {
      if offset > 0 {
        do {
          try await Task.sleep(until: start.advanced(by: .milliseconds(offset)), clock: .continuous)
        } catch { return }
      }
      guard current(token, pid: pid), keyCount() == keys else { return }
      let reading = await source.read(pid: pid, limit: limit)
      guard current(token, pid: pid), keyCount() == keys else { return }
      switch reading.state {
      case .selection(let text):
        present(.bar(SelectionBarModel.make(text: text)), text: text, reading: reading, gesture: false)
        return
      case .empty:
        present(.hint(.nothing), text: nil, reading: reading, gesture: false)
        return
      case .noPermission:
        present(.hint(.permission), text: nil, reading: reading, gesture: false)
        return
      case .unsupported:
        present(.hint(.unsupported), text: nil, reading: reading, gesture: false)
        return
      case .unverified:
        // Not proven whole: nothing is offered but the explicit paste path.
        present(.hint(.unverified), text: nil, reading: reading, gesture: false)
        return
      case .refused, .gone:
        return
      case .pending:
        // Asked once per process; the following offsets see the published tree.
        _ = await source.warm(pid: pid)
        guard current(token, pid: pid) else { return }
        if !progress, index >= 2 {
          progress = true
          present(.hint(.reading), text: nil, reading: reading, gesture: false, hold: true)
        }
      }
    }
    guard current(token, pid: pid) else { return }
    present(.hint(.unsupported), text: nil, reading: SelectionReading(.unsupported), gesture: false)
  }

  private func afterGesture(
    _ pid: pid_t, release: SelectionGesture.Release, point: CGPoint,
    source: any SelectionReadingSource, limit: Int, token: UUID, keys: UInt32
  ) async {
    defer { endPressWatch() }
    let start = ContinuousClock.now
    for offset in Self.gestureOffsets {
      if offset > 0 {
        do {
          try await Task.sleep(until: start.advanced(by: .milliseconds(offset)), clock: .continuous)
        } catch { return }
      }
      guard waiting(token, pid: pid, keys: keys) else { return }
      let reading = await source.read(pid: pid, limit: limit)
      guard waiting(token, pid: pid, keys: keys) else { return }
      switch reading.state {
      case .selection, .unverified:
        // A double-click selects a word of the host's own choosing, which stays
        // within one block; any other selection is not offered unproven.
        if case .unverified = reading.state, release != .double { return }
        // A drag that began on the selection already there and left it as it was
        // moved it; nothing is shown for it.
        if release == .drag, await draggedExisting(reading, pid: pid) { return }
        var whole = reading
        if let text = reading.text { whole.state = .selection(text) }
        guard let placed = await placement(whole, pid: pid, release: release, point: point) else {
          continue
        }
        present(
          .bar(SelectionBarModel.make(text: placed.text ?? "")), text: placed.text, reading: placed,
          gesture: true)
        return
      case .empty, .gone:
        // The selection is still committing, or the range moved between two reads.
        continue
      case .pending:
        // A host that answered the same way at the first press is cold: it was
        // asked during the gesture and is read again for a bounded moment, so
        // that the gesture needs no repeat. Only a selection with geometry
        // around the gesture appears, and only while nothing else happened.
        // A host that answered before is busy for a moment; the next reading
        // is tried as before.
        guard case .some(.pending) = await baseline?.reading.value.state else { continue }
        let reach = release == .drag ? Self.reach : Self.clickReach
        guard await source.warm(pid: pid),
          let settled = await source.settle(
            pid: pid, limit: limit, point: unflip(point), reach: reach,
            offsets: Self.coldOffsets,
            valid: { [weak self] in await self?.waiting(token, pid: pid, keys: keys) ?? false })
        else { return }
        guard waiting(token, pid: pid, keys: keys), let text = settled.text, let bounds = settled.bounds,
          flip(bounds).insetBy(dx: -reach, dy: -reach).contains(point)
        else { return }
        placedHosts.insert(pid)
        present(.bar(SelectionBarModel.make(text: text)), text: text, reading: settled, gesture: true)
        return
      case .refused, .noPermission, .unsupported:
        return
      }
    }
  }

  /// A drag ends inside its selection and a click inside the word it selected. A
  /// control that gives no geometry must show a selection other than the one it
  /// had when the gesture began, or one that the source reported as changed
  /// since the first press: the reading taken at the press may come back after
  /// the gesture has made its selection, and then says nothing about before.
  /// Nil keeps waiting for the selection to commit.
  private func placement(
    _ reading: SelectionReading, pid: pid_t, release: SelectionGesture.Release, point: CGPoint
  ) async -> SelectionReading? {
    if let bounds = reading.bounds {
      let reach = release == .drag ? Self.reach : Self.clickReach
      guard flip(bounds).insetBy(dx: -reach, dy: -reach).contains(point) else { return nil }
      placedHosts.insert(pid)
      return reading
    }
    guard !changed else {
      var placed = reading
      placed.anchor = flip(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
      return placed
    }
    guard let baseline, baseline.pid == pid else { return nil }
    let before = await baseline.reading.value
    guard !before.shows(reading) else { return nil }
    // Without geometry, as in a Chromium page, the bar sits by the pointer.
    var placed = reading
    placed.anchor = flip(CGRect(origin: point, size: CGSize(width: 1, height: 1)))
    return placed
  }

  private func current(_ token: UUID, pid: pid_t) -> Bool {
    generation == token && frontmost()?.pid == pid
  }

  /// Whether the drag began on the selection the first press found and left it
  /// as it was: the selection was dragged, not made. The reading of the first
  /// press counts only when it came in before the source reported any change;
  /// a late one may already hold the selection the gesture made. Its frame is
  /// taken a little smaller, so that a drag from the edge of a selection, which
  /// the host takes as a new one, still shows.
  private func draggedExisting(_ reading: SelectionReading, pid: pid_t) async -> Bool {
    guard reading.text != nil, let baseline, baseline.pid == pid, let pressPoint else { return false }
    let before = await baseline.reading.value
    guard baselineClean, let frame = before.bounds, reading.shows(before) else { return false }
    return flip(frame).insetBy(dx: 2, dy: 2).contains(pressPoint)
  }

  /// The same gesture is still the one to answer: nothing was typed, pressed or
  /// switched, and the feature is still on.
  private func waiting(_ token: UUID, pid: pid_t, keys: UInt32) -> Bool {
    current(token, pid: pid) && keyCount() == keys && !gesture.active && preferences.enabled
      && !blocked()
  }

  // Accessibility frames use a top-left origin of the main screen. A point of
  // height one maps both ways.
  private func flip(_ rect: CGRect) -> CGRect {
    guard let primary = NSScreen.screens.first else { return rect }
    return CGRect(
      x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
  }

  private func unflip(_ point: CGPoint) -> CGPoint {
    CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
  }

  /// `hold` shows a reading hint for an attempt that has not produced its result yet.
  private func present(
    _ content: Content, text: String?, reading: SelectionReading, gesture: Bool, hold: Bool = false
  ) {
    self.content = content
    self.text = text
    anchor = reading.anchor.map(flip)
      ?? CGRect(origin: NSEvent.mouseLocation, size: CGSize(width: 1, height: 1))
    bounds = reading.bounds.map(flip)
    if session == nil { session = (generation, frontmost()?.pid ?? 0, gesture, false) }
    render()
    guard !hold, var current = session, !current.began else { return }
    current.began = true
    session = current
    if Self.listens { captureEscape(); monitorClicks() }
    NotificationCenter.default.addObserver(
      self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification, object: panel)
    watchTask = Task { [weak self] in
      do {
        try await Task.sleep(for: gesture ? SelectionBarController.settle : .zero)
      } catch { return }
      guard let self, let pid = self.session?.pid, let source = await self.reader() else { return }
      let id = await source.watch(pid: pid) { [weak self] in
        Task { @MainActor [weak self] in self?.sourceChanged() }
      }
      guard !Task.isCancelled else {
        if let id { await source.unwatch(id) }
        return
      }
      self.watchID = id
    }
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: SelectionBarController.lifetime) } catch { return }
      self?.dismiss()
    }
  }

  private func render() {
    guard let content else { return }
    let size = SelectionBarLayout.size(content)
    let visibleFrame = (NSScreen.screens.first {
      $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY))
    } ?? NSScreen.main)?.visibleFrame ?? .zero
    // The temporary input and the open list replace the bar in place: the row
    // under the pointer stays put and the list extends downward.
    var keep: CGPoint?
    switch content {
    case .input:
      if panel.isVisible { keep = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height) }
    case .bar(let model) where model.more:
      if panel.isVisible { keep = CGPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height) }
    case .bar, .hint:
      break
    }
    let frame = SelectionBarLayout.frame(
      size: size, anchor: anchor, bounds: bounds, visible: visibleFrame, keep: keep)
    let view = SelectionBarContent(
      content: content,
      copy: { [weak self] in self?.copyOriginal() },
      run: { [weak self] in self?.run($0) },
      more: { [weak self] in self?.toggleMore() },
      input: { [weak self] in self?.startInput() },
      settings: { [weak self] in self?.openSettings() },
      paste: { [weak self] in self?.paste() },
      changed: { [weak self] in self?.typed($0) })
    // A new hosting view each time: the field of the temporary input is created
    // once per session and `typed` never renders again.
    let host = SelectionBarHost(rootView: view)
    host.sizingOptions = []
    panel.contentView = host
    panel.setFrame(frame, display: true)
    if Self.displays, !panel.isVisible { panel.orderFrontRegardless() }
  }

  func dismiss() {
    guard isActive else { return }
    generation = UUID()
    work?.cancel()
    work = nil
    content = nil
    text = nil
    bounds = nil
    session = nil
    end()
  }

  private func end() {
    expiry?.cancel()
    expiry = nil
    watchTask?.cancel()
    watchTask = nil
    unwatch()
    endPressWatch()
    monitors.forEach { NSEvent.removeMonitor($0) }
    monitors = []
    if let monitor = escapeMonitor {
      NSEvent.removeMonitor(monitor)
      escapeMonitor = nil
    }
    if escapeRegistered {
      _ = CarbonRegistry.shared.replace(Self.escape, nil)
      escapeRegistered = false
    }
    NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: panel)
    panel.acceptsKey = false
    panel.orderOut(nil)
    panel.contentView = nil
  }

  private func unwatch() {
    guard let id = watchID else { return }
    watchID = nil
    Task { [weak self] in await self?.reader()?.unwatch(id) }
  }

  // From the first press of a gesture, the source's own report of a change of
  // its selection. A drag or a second click changes it, a drag over nothing
  // leaves it empty; either way the reading after the release decides.
  private func watchPress(_ pid: pid_t) {
    changed = false
    reports = 0
    baselineClean = false
    endPressWatch()
    pressWatch = Task { [weak self] in
      guard let self, let source = await self.reader() else { return }
      // A busy host may not answer at once; the gesture is still under way.
      var id: UInt?
      for attempt in 0..<3 where id == nil {
        if attempt > 0 {
          do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
        id = await source.press(pid: pid) { [weak self] in
          Task { @MainActor [weak self] in
            self?.changed = true
            self?.reports += 1
          }
        }
      }
      guard let id else { return }
      guard !Task.isCancelled else { await source.unwatch(id); return }
      self.pressWatchID = id
    }
  }

  private func endPressWatch() {
    pressWatch?.cancel()
    pressWatch = nil
    guard let id = pressWatchID else { return }
    pressWatchID = nil
    Task { [weak self] in await self?.reader()?.unwatch(id) }
  }

  // Escape is taken only while the bar is up, so it never reaches the source by
  // accident. When another owner holds the bare key, a monitor that looks at key
  // codes alone closes the bar without consuming anything.
  private func captureEscape() {
    let key = Shortcut(code: UInt32(kVK_Escape), modifiers: 0, label: "")
    if CarbonRegistry.shared.replace(Self.escape, key) {
      escapeRegistered = true
      return
    }
    escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      MainActor.assumeIsolated {
        if event.keyCode == kVK_Escape { self?.dismiss() }
      }
    }
  }

  private func monitorClicks() {
    let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: mask,
      handler: { [weak self] event in
        if let self, event.window !== self.panel { self.dismiss() }
        return event
      })
    {
      monitors.append(local)
    }
    if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
      MainActor.assumeIsolated { self?.dismiss() }
    }) {
      monitors.append(global)
    }
  }

  @objc private func resignedKey() { dismiss() }

  // Another application coming to the front, or the source going away, ends the bar.
  @objc private func focusChanged() {
    if isActive { dismiss() }
  }

  @objc private func terminated(_ notification: Notification) {
    guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    else { return }
    if session?.pid == app.processIdentifier { dismiss() }
    placedHosts.remove(app.processIdentifier)
    Task { [weak self] in await self?.reader()?.forget(pid: app.processIdentifier) }
  }

  private func sourceChanged() { dismiss() }

  // Left-button events of other applications.
  func handle(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown:
      // A third click keeps the bar of the second until its own release.
      if event.clickCount < 3 || session?.gesture != true { dismiss() }
      gesture.down(at: event.locationInWindow, clicks: event.clickCount)
      // The first press of a gesture remembers what is selected now, for a control
      // that will not say where its selection is.
      requested = false
      if event.clickCount == 1 {
        pressPoint = event.locationInWindow
        if let target = frontmost(), !placedHosts.contains(target.pid) {
          let limit = maximumLength
          // The observer goes first, so that a change during the reading is reported.
          watchPress(target.pid)
          baseline = (target.pid, Task { [weak self] in
            let reading = await self?.reader()?.read(pid: target.pid, limit: limit) ?? SelectionReading(.gone)
            // Whether the reading came in before the source reported any change.
            self?.baselineClean = self?.reports == 0
            return reading
          })
        }
      }
      if event.clickCount == 2 { askColdHost() }
    case .leftMouseDragged:
      gesture.drag(to: event.locationInWindow)
      if gesture.isDrag { askColdHost() }
    case .leftMouseUp:
      let point = event.locationInWindow
      if let release = gesture.up(at: point) {
        let wanted = release == .drag ? preferences.drag : preferences.doubleClick
        if wanted { wake(.gesture(release, point)) }
      }
    case .scrollWheel, .rightMouseDown, .otherMouseDown:
      // The user moved on while a reading was still waiting for its host.
      if work != nil { dismiss() }
    default:
      break
    }
  }

  /// A drag or a second click that has begun in a host which answered that it had
  /// not published its tree yet asks for it now, while the gesture is still going
  /// on. A plain click never does; the host is in front and the user is acting.
  private func askColdHost() {
    guard !requested, let baseline, let target = frontmost(), baseline.pid == target.pid,
      !placedHosts.contains(target.pid)
    else { return }
    requested = true
    Task { [weak self] in
      guard let self, case .pending = await self.baseline?.reading.value.state else { return }
      _ = await self.reader()?.warm(pid: target.pid)
    }
  }

  // MARK: Cells

  func copyOriginal() {
    guard let text else { return }
    Board.copy(text)
    dismiss()
  }

  func run(_ item: SelectionBarModel.Item) {
    guard let text, let output = model?.output(item, text: text) else { return }
    Board.copy(output)
    dismiss()
  }

  private var model: SelectionBarModel? {
    switch content {
    case .bar(let model), .input(_, let model): model
    case .hint, nil: nil
    }
  }

  func toggleMore() {
    guard case .bar(var model) = content else { return }
    model.more.toggle()
    content = .bar(model)
    render()
  }

  /// The explicit path for an application that exposes nothing: the user pastes
  /// or types text into a temporary field. Only ⌘V or typing fills it.
  func startInput() {
    guard content != nil else { return }
    unwatch()
    text = nil
    content = .input("", SelectionBarModel(slots: [], menu: []))
    panel.acceptsKey = true
    render()
    if Self.displays { panel.makeKey() }
  }

  func typed(_ value: String) {
    guard case .input = content, value.utf16.count <= maximumLength else { return }
    text = value.isEmpty ? nil : value
    content = .input(value, value.isEmpty ? SelectionBarModel(slots: [], menu: []) : .make(text: value))
  }

  func paste() {
    guard case .input = content else { return }
    NSApp.sendAction(#selector(NSText.paste(_:)), to: panel.firstResponder, from: nil)
  }

  func openSettings() {
    dismiss()
    ControlSettings.open()
  }

  /// Shows `content` over `rect` without its monitors, for preview images.
  func preview(_ content: Content, over rect: CGRect) {
    self.content = content
    text = nil
    anchor = rect
    bounds = rect
    render()
  }
}

extension SelectionBarController {
  /// Images of the bar over synthetic pages in both appearances. The panels
  /// neither activate Flit nor send input.
  static func renderPreviews(to folder: URL) async {
    guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let pageRect = CGRect(
      origin: CGPoint(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 40),
      size: CGSize(width: 640, height: 420))
    // "hello world" at the start of the second line.
    let selection = CGRect(x: pageRect.minX + 200, y: pageRect.minY + 130, width: 79, height: 18)
    var more = SelectionBarModel.make(text: "hello world")
    more.more = true
    let page: [(String, Content)] = [
      ("bar", .bar(SelectionBarModel.make(text: "hello world"))),
      ("result", .bar(SelectionBarModel.make(text: "12*34"))),
      ("units", .bar(SelectionBarModel.make(text: "3 km"))),
    ]
    let extra: [(String, Content)] = [
      ("more", .bar(more)), ("hint", .hint(.unsupported)), ("permission", .hint(.permission)),
      ("reading", .hint(.reading)), ("unverified", .hint(.unverified)),
      ("input", .input("3 km", SelectionBarModel.make(text: "3 km"))),
    ]
    let looks: [(String, NSAppearance.Name, NSColor, NSColor)] = [
      ("light-bar-light-page", .aqua, NSColor(white: 1, alpha: 1), NSColor(white: 0.1, alpha: 1)),
      ("light-bar-dark-page", .aqua, NSColor(white: 0.1, alpha: 1), NSColor(white: 0.92, alpha: 1)),
      ("dark-bar-light-page", .darkAqua, NSColor(white: 1, alpha: 1), NSColor(white: 0.1, alpha: 1)),
      ("dark-bar-dark-page", .darkAqua, NSColor(white: 0.1, alpha: 1), NSColor(white: 0.92, alpha: 1)),
    ]
    for (name, appearance, background, ink) in looks {
      let sheet = NSPanel(
        contentRect: pageRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      sheet.isOpaque = true
      sheet.backgroundColor = background
      sheet.hasShadow = false
      sheet.isMovable = false
      sheet.isRestorable = false
      sheet.collectionBehavior = [.transient, .ignoresCycle]
      sheet.appearance = NSAppearance(named: appearance)
      sheet.contentView = SyntheticPage(ink: ink)
      sheet.orderFrontRegardless()
      let controller = SelectionBarController()
      controller.panel.appearance = NSAppearance(named: appearance)
      for (label, content) in page + (name == "light-bar-light-page" ? extra : []) {
        controller.preview(content, over: selection)
        try? await Task.sleep(for: .milliseconds(500))
        let region = pageRect
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = [
          "-x", "-R\(Int(region.minX)),\(Int(screen.frame.maxY - region.maxY)),\(Int(region.width)),\(Int(region.height))",
          folder.appending(path: "\(label)-\(name).png").path,
        ]
        try? process.run()
        process.waitUntilExit()
      }
      controller.dismiss()
      sheet.orderOut(nil)
    }
  }
}

/// A page of synthetic text with one highlighted line.
private final class SyntheticPage: NSView {
  let ink: NSColor
  init(ink: NSColor) {
    self.ink = ink
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { nil }
  override var isOpaque: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    (ink == NSColor(white: 0.1, alpha: 1) ? NSColor(white: 1, alpha: 1) : NSColor(white: 0.1, alpha: 1)).setFill()
    bounds.fill()
    let font = NSFont.systemFont(ofSize: 13)
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
    let left: CGFloat = 44
    let base: CGFloat = 130
    let above = [
      "FlitProbe alpha bravo charlie delta echo foxtrot golf hotel india juliet",
      "Second paragraph: november oscar papa quebec romeo sierra tango uniform",
      "Third paragraph: victor whiskey xray yankee zulu one two three four five",
      "Fourth paragraph: six seven eight nine ten eleven twelve thirteen fourteen",
    ]
    let below = [
      "#1A2B3C color sample line for the selection probe",
      "Fifth paragraph: 1700000000 timestamp sample and 2024-03-01 date sample",
      "Sixth paragraph: https://example.invalid/flit-probe/sample path",
      "Seventh paragraph: lorem ipsum dolor sit amet consectetur adipiscing elit",
    ]
    for (index, line) in above.enumerated() {
      NSString(string: line).draw(at: CGPoint(x: left, y: base + 26 * CGFloat(index + 1)), withAttributes: attributes)
    }
    for (index, line) in below.enumerated() {
      NSString(string: line).draw(at: CGPoint(x: left, y: base - 26 * CGFloat(index + 1)), withAttributes: attributes)
    }
    var highlighted = attributes
    highlighted[.backgroundColor] = NSColor.controlAccentColor.withAlphaComponent(0.28)
    NSString(string: "hello world").draw(at: CGPoint(x: 200, y: base), withAttributes: highlighted)
    NSString(string: " 12*34 3 km sample line").draw(at: CGPoint(x: 283, y: base), withAttributes: attributes)
  }
}
