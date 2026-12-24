import OSLog
import SwiftUI

extension WindowTarget {
  static var cycle: WindowCycle<AXUIElement>?
  static var undo = UndoFrames<AXUIElement>()
  /// The windows the last layout placed, each where it stood before it: a restore run on any of
  /// them puts them all back. Any other change to one of them ends the layout as one change.
  static var placed = UndoFrames<AXUIElement>()

  func writable(_ key: String) -> Bool {
    var result = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(element, key as CFString, &result) == .success
      && result.boolValue
  }

  /// Whether this session may write to this window at all. An inspection session writes to the
  /// windows of the processes its harness named, whichever way the write comes; the installed
  /// Flit writes to any.
  var mayWrite: Bool { DragSnapping.permitted(pid, among: DragSnapping.sessionPermitted) }

  func write(_ rect: CGRect, resize: Bool) -> Bool {
    guard mayWrite else { return false }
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

  /// Notes a change for a restore: where the window stood, on which screen, and the process
  /// showing it as it is now. A restore notes nothing, and ends what was noted for the window.
  static func remember(
    _ element: AXUIElement, before frame: CGRect, command: WindowCommand, on screen: ScreenArea
  ) {
    let process = ProcessIdentity.of(WindowTarget(element: element).pid)
    undo.success(element, original: frame, command: command, on: screen, process: process)
  }

  /// The frame to write to carry the window to another screen, with the least size its
  /// application gives it had in mind. A frame no smaller than the window is had as it is. For
  /// a smaller one the window is asked for that size first and read back: one that keeps more
  /// goes where that size has it by the same shares of the two usable areas, so long as the
  /// screen has room for it; one it has no room for is too large for the screen, and the window
  /// is as it was. A window that cannot be set or read is as it was too, and nothing is had.
  private func carry(
    _ asked: CGRect, than now: CGRect, had before: CGRect, from area: ScreenArea, on screen: ScreenArea,
    edge: CGFloat
  ) -> (frame: CGRect?, tooLarge: Bool) {
    guard asked.width < now.width - 2 || asked.height < now.height - 2 else { return (asked, false) }
    var size = asked.size
    guard mayWrite, let dimensions = AXValueCreate(.cgSize, &size), let from = frame(),
      AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions) == .success
    else {
      _ = write(now, resize: true)
      return (nil, false)
    }
    // Read once the window has had time to take the size, or to show that it keeps another.
    func took(_ frame: CGRect) -> Bool {
      abs(frame.width - asked.width) <= 2 && abs(frame.height - asked.height) <= 2
    }
    guard let read = Asking.resting(self, from: from, until: took) else {
      _ = write(now, resize: true)
      return (nil, false)
    }
    if took(read) { return (asked, false) }
    let kept = read.size
    guard let frame = screen.carrying(before, from: area, edge: edge, kept: kept) else {
      _ = write(now, resize: true)
      return (nil, true)
    }
    return (frame, false)
  }

  /// The windows Flit can put back that are out of every screen now, each told for the window
  /// it was or not: its process the same one as when Flit moved it, in the window server's list
  /// on screen under its number, and the one window of its application standing where that list
  /// has it. Nothing here moves. Read where accessibility is read, a window at a time.
  static func stranded(among screens: [ScreenArea]) -> [(window: WindowTarget, managed: ManagedWindow)] {
    let listed = LayoutWindows.onScreen()
    var facts: [pid_t: [AXUIElement: WindowFacts]] = [:]
    func known(_ pid: pid_t) -> [AXUIElement: WindowFacts] {
      if facts[pid] == nil { facts[pid] = LayoutWindows.windows(of: pid) }
      return facts[pid] ?? [:]
    }
    var result: [(window: WindowTarget, managed: ManagedWindow)] = []
    for (element, saved) in undo.frames {
      let window = WindowTarget(element: element)
      guard let now = window.frame(), let area = undo.screens[element],
        ScreenArea.offScreen(now, among: screens)
      else { continue }
      // The process it was: by its number, and by when it started, as when Flit moved it.
      let process = undo.processes[element]
      let same = process != nil && process == ProcessIdentity.of(window.pid) && listed.contains { entry in
        entry.pid == window.pid && entry.layer == 0
          && LayoutCandidates.standing(entry, excluded: [], windows: known)?.key == element
      }
      result.append((window, ManagedWindow(now: now, saved: saved, area: area, same: same)))
    }
    return result
  }

  /// Puts back the windows offered once the screens changed. Each is told for the window it
  /// was again now, before anything is asked of it: one that is not the window it was, or is no
  /// longer out of every screen, is left. What is left goes back by a restore run on it, as the
  /// restore command does: alone, with the window of its pair, or with every window of its
  /// layout. Answers how many went back and how many were left where they were.
  static func recover(
    _ offered: [(window: WindowTarget, managed: ManagedWindow)], among screens: [ScreenArea],
    options: WindowOptions
  ) async -> (back: Int, left: Int) {
    let same = Set(stranded(among: screens).filter { $0.managed.same }.map { $0.window.element })
    var back = 0
    var left = 0
    for offer in offered where same.contains(offer.window.element) && undo.frames[offer.window.element] != nil {
      if await offer.window.apply(.restore, screens: screens, options: options, unfocused: true) == nil {
        back += 1
      } else {
        left += 1
      }
    }
    return (back, left)
  }

  private static func prune() {
    for key in Array(undo.frames.keys) {
      var role: CFTypeRef?
      if AXUIElementCopyAttributeValue(key, kAXRoleAttribute as CFString, &role)
        == .invalidUIElement
      {
        if cycle?.key == key { cycle = nil }
        undo.remove(key)
        // A window of the last layout that is gone leaves the others to go back without it.
        placed.remove(key)
      }
    }
    for key in sides.newest {
      var role: CFTypeRef?
      if AXUIElementCopyAttributeValue(key, kAXRoleAttribute as CFString, &role) == .invalidUIElement {
        // Where it was left is kept: the side it took has lost its window, and is not open to
        // whichever window is the only one there now.
        sides.vanish(key)
      }
    }
  }

  static var active = Set<AXUIElement>()
  /// `unfocused`: the command is run on this window for its own sake, as after a drag, and it
  /// need not be the window its application has in front.
  func apply(
    _ command: WindowCommand, screens: [ScreenArea], options: WindowOptions, exact: CGRect? = nil,
    unfocused: Bool = false
  ) async
    -> String?
  {
    guard Self.active.insert(element).inserted else { return Strings.unsupported }
    defer { Self.active.remove(element) }
    Self.prune()
    if command != .restore, Self.placed.frames[element] != nil { Self.placed.clear() }
    guard unfocused || stillFocused(), let original = frame(),
      let index = ScreenArea.best(screens, for: original)
    else { return Strings.missingWindow }
    let cycle = WindowCycle(previous: Self.cycle, key: element, command: command,
                            screen: screens[index], options: options, before: original)
    Self.cycle = nil
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &value)
    if command == .fullScreen {
      guard mayWrite, writable("AXFullScreen"), let current = value as? Bool else {
        return Strings.unsupported
      }
      let done = AXUIElementSetAttributeValue(
        element, "AXFullScreen" as CFString,
        current ? kCFBooleanFalse : kCFBooleanTrue) == .success
      if done { Self.sides.remove(element) }
      return done ? nil : Strings.unsupported
    }
    if value as? Bool == true { return Strings.unsupported }
    if let cycle {
      // A window changed by hand since Flit laid it out on a side starts over.
      if cycle.command.isSide {
        _ = Self.sides.confirmed(
          element, current: { WindowTarget(element: $0).frame() }, onScreen: { _ in true })
      }
      // With a window Flit put on the other side of the screen, the two share the width.
      if cycle.command.isSide, let partner = partner(on: cycle.screen, of: cycle.command) {
        return await applySplit(
          cycle, partner: partner.target, layout: partner.layout, before: original, link: true,
          unfocused: unfocused)
      }
      return await applyCycle(
        cycle, before: original, animate: options.animate, unfocused: unfocused)
    }
    // The window and the one Flit put on its other side, while both still stand where Flit
    // left them: exchanged by a swap, put back together by a restore.
    // The windows a saved layout placed go back together, from any one of them.
    if command == .restore, Self.placed.frames[element] != nil { return applyLayoutRestore(screens: screens) }
    if command == .swapSides || command == .restore,
      let own = confirmedLayout(),
      let pair = partner(on: own.screen, of: own.side)
    {
      if command == .swapSides { return applySwap(pair.target, own: own, options: options) }
      if Self.undo.frames[element] != nil { return applyPairRestore(with: pair.target, screens: screens) }
    }
    if command == .swapSides { return Strings.noPair }
    let target: CGRect
    if command == .moveExact || command == .resizeExact {
      guard let exact,
        screens.contains(where: {
          $0.visible.intersects(CGRect(x: exact.midX - 12, y: exact.minY, width: 24, height: 22))
        })
      else { return Strings.unsupported }
      target = exact
    } else if command == .restore {
      guard let saved = Self.undo.frames[element] else { return Strings.noUndo }
      let from = Self.undo.screens[element] ?? screens[index]
      guard let carried = ScreenArea.restored(saved, from: from, among: screens) else {
        return Strings.restoreNoScreen
      }
      if carried == saved {
        target = saved
      } else {
        // The screen the frame stood on is gone: the frame goes where that one's successor has
        // it by the same shares, as wide as the window can be made.
        guard writable(kAXPositionAttribute), writable(kAXSizeAttribute),
          let screen = ScreenArea.replacement(for: from, among: screens)
            ?? ScreenArea.nearest(to: from, among: screens)
        else { return Strings.unsupported }
        let carry = self.carry(carried, than: original, had: saved, from: from, on: screen, edge: 0)
        guard let frame = carry.frame else {
          return carry.tooLarge ? Strings.windowTooLarge : Strings.unsupported
        }
        target = frame
      }
    } else if command == .next || command == .previous {
      guard screens.count > 1 else { return Strings.noDisplay }
      let other = (index + (command == .next ? 1 : screens.count - 1)) % screens.count
      guard writable(kAXPositionAttribute), writable(kAXSizeAttribute) else { return Strings.unsupported }
      let carry = self.carry(
        screens[index].move(original, to: screens[other], edge: options.edge), than: original,
        had: original, from: screens[index], on: screens[other], edge: options.edge)
      guard let frame = carry.frame else {
        return carry.tooLarge ? Strings.windowTooLarge : Strings.unsupported
      }
      target = frame
    } else {
      guard
        let rect = screens[index].target(
          command, original: original, edge: options.edge, gap: options.gap)
      else {
        return Strings.unsupported
      }
      target = rect
    }
    let resize = original.size != target.size
    guard writable(kAXPositionAttribute), !resize || writable(kAXSizeAttribute) else {
      return Strings.unsupported
    }
    if original == target {
      if command == .restore {
        Self.undo.remove(element)
        Self.sides.remove(element)
      }
      return nil
    }
    if options.animate && command != .next && command != .previous {
      await animate(from: original, to: target, resize: resize)
    }
    // AppKit may clamp the initial size to the source display until the move to another one
    // settles. An application may take the frame on a later turn of its own, each write composed
    // with the frame from before any of them. The window is asked again while its frame keeps
    // changing short of the target, and read each time once it has come to rest.
    let elsewhere = ScreenArea.best(screens, for: target) != index
    let rest = Asking.asking(
      self, target, resize: resize, until: { $0.isNear(target) },
      pause: elsewhere ? .milliseconds(80) : .zero, again: { unfocused || stillFocused() })
    guard let rest, rest.isNear(target) else {
      if !unfocused, !stillFocused() { return Strings.missingWindow }
      _ = write(original, resize: resize)
      return Strings.unsupported
    }
    // Only a side command leaves the window on a side of the screen; any other change ends that.
    Self.sides.remove(element)
    Self.remember(element, before: original, command: command, on: screens[index])
    return nil
  }

  /// Exchanges the sides of a pair; each window keeps its width.
  private func applySwap(_ other: WindowTarget, own: SideLayout, options: WindowOptions) -> String? {
    guard writable(kAXPositionAttribute), writable(kAXSizeAttribute),
      other.writable(kAXPositionAttribute), other.writable(kAXSizeAttribute)
    else { return Strings.unsupported }
    switch Splitter.swap(driving: self, partner: other, side: own.side, screen: own.screen, options: options) {
    case .failed, .crowded:
      return Strings.unsupported
    case .applied(let mine, let moved):
      guard let moved else { return Strings.unsupported }
      let kept = Self.sides.layout(other.element)?.minimum
      Self.sides.record(
        element,
        SideLayout(
          side: own.side.across, screen: own.screen, frame: mine, asked: mine.width, minimum: own.minimum))
      Self.sides.record(
        other.element,
        SideLayout(
          side: own.side, screen: own.screen, frame: moved, asked: moved.width, minimum: kept))
      Self.cycle = nil
      return nil
    }
  }

  /// Puts back together every window the last layout placed. They move as one change, as they
  /// did going there: one that will not go back is no reason to leave the others moved. On a
  /// screen that is gone since, each goes where that one's successor has its frame by the same
  /// shares; with no screen to take one of them, none goes.
  private func applyLayoutRestore(screens: [ScreenArea]) -> String? {
    let others = Self.placed.frames.filter { $0.key != element }
    guard writable(kAXPositionAttribute), writable(kAXSizeAttribute), let mine = Self.undo.frames[element],
      others.allSatisfy({
        WindowTarget(element: $0.key).writable(kAXPositionAttribute)
          && WindowTarget(element: $0.key).writable(kAXSizeAttribute)
      })
    else { return Strings.unsupported }
    func back(_ key: AXUIElement, to frame: CGRect) -> CGRect? {
      let now = ScreenArea.best(screens, for: WindowTarget(element: key).frame() ?? frame) ?? 0
      return ScreenArea.restored(frame, from: Self.undo.screens[key] ?? screens[now], among: screens)
    }
    guard let mine = back(element, to: mine) else { return Strings.restoreNoScreen }
    var moves: [(pane: WindowTarget, frame: CGRect)] = [(self, mine)]
    for other in others {
      guard let frame = back(other.key, to: other.value) else { return Strings.restoreNoScreen }
      moves.append((WindowTarget(element: other.key), frame))
    }
    guard LayoutSet.place(moves) == .applied else { return Strings.unsupported }
    for move in moves {
      Self.undo.remove(move.pane.element)
      Self.sides.remove(move.pane.element)
    }
    Self.placed.clear()
    Self.cycle = nil
    return nil
  }

  /// Puts a pair back where each was before Flit laid it out; on a screen that is gone since,
  /// where that one's successor has each frame by the same shares, both or not at all. Elsewhere
  /// the two go back together, and where the other will not, the window asked goes back on its
  /// own and the pair is at an end.
  private func applyPairRestore(with other: WindowTarget, screens: [ScreenArea]) -> String? {
    guard let mine = Self.undo.frames[element] else { return Strings.noUndo }
    let theirs = Self.undo.frames[other.element]
    func back(_ pane: WindowTarget, _ frame: CGRect) -> CGRect? {
      let now = ScreenArea.best(screens, for: pane.frame() ?? frame) ?? 0
      return ScreenArea.restored(frame, from: Self.undo.screens[pane.element] ?? screens[now], among: screens)
    }
    guard let mine = back(self, mine) else { return Strings.restoreNoScreen }
    var theirsTo = theirs
    if let frame = theirs {
      guard let carried = back(other, frame) else { return Strings.restoreNoScreen }
      theirsTo = carried
    }
    // The screen the other stood on is gone since, and its frame is had elsewhere.
    let elsewhere = theirsTo != theirs
    let movable = writable(kAXPositionAttribute) && writable(kAXSizeAttribute)
    if !movable || !Splitter.putBack(self, to: mine, other, to: theirsTo) {
      // The two do not go back together: the window asked goes back on its own, and the pair
      // is at an end. One that does not go back either is refused.
      guard !elsewhere, movable, putBack(mine) else { return Strings.unsupported }
    }
    Self.undo.remove(element)
    Self.undo.remove(other.element)
    Self.sides.remove(element)
    Self.sides.remove(other.element)
    Self.cycle = nil
    return nil
  }

  private func animate(from original: CGRect, to target: CGRect, resize: Bool) async {
    for step in 1...5 {
      let progress = 1 - pow(1 - CGFloat(step) / 6, 2)
      func interpolate(_ a: CGFloat, _ b: CGFloat) -> CGFloat { round(a + (b - a) * progress) }
      let intermediate = CGRect(
        x: interpolate(original.minX, target.minX), y: interpolate(original.minY, target.minY),
        width: interpolate(original.width, target.width),
        height: interpolate(original.height, target.height))
      if !write(intermediate, resize: resize) { break }
      try? await Task.sleep(for: .milliseconds(16))
    }
  }

  func applyCycle(
    _ start: WindowCycle<AXUIElement>, before: CGRect, animate: Bool, unfocused: Bool = false
  ) async
    -> String?
  {
    let known = Self.sides.layout(element)
    guard writable(kAXPositionAttribute), writable(kAXSizeAttribute) else {
      return Strings.unsupported
    }
    var cycle = start
    var seen = Set<CGFloat>()
    for offset in 0..<3 {
      cycle.step = start.step + offset
      guard let target = cycle.screen.target(
        cycle.command, original: before, edge: cycle.edge, gap: cycle.gap,
        step: cycle.step, widths: cycle.widths)
      else { break }
      guard seen.insert(target.width).inserted else { continue }
      if target == before {
        if start.step == 0 { Self.cycle = cycle; return nil }
        continue
      }
      if animate && offset == 0 {
        await self.animate(from: before, to: target, resize: true)
      }
      guard unfocused || stillFocused() else { return Strings.missingWindow }
      guard let actual = applyAnchored(target, cycle: cycle) else {
        _ = write(before, resize: true)
        return Strings.unsupported
      }
      if actual == before && start.step > 0 { continue }
      cycle.actual = actual
      Self.cycle = cycle
      if cycle.command.isSide {
        // Remembered for the window on the other side: where this one was left, and the width
        // it kept when it would not go as narrow as its step asked.
        Self.sides.record(
          element,
          SideLayout(
            side: cycle.command, screen: cycle.screen, frame: actual, asked: target.width,
            minimum: actual.width > target.width + 2 ? actual.width : known?.minimum))
      } else {
        Self.sides.remove(element)
      }
      if actual != before, !(cycle.command.isSide && known != nil) {
        // A window Flit laid out on a side before, and has not been restored since, keeps the
        // frame from before the first of those: one restore takes it back before the split.
        Self.remember(element, before: cycle.original, command: cycle.command, on: cycle.screen)
      }
      return nil
    }
    // No distinct width remains. Keep the previous layout and its undo entry.
    if seen.isEmpty { return Strings.unsupported }
    Self.cycle = start
    return nil
  }

  private func applyAnchored(_ target: CGRect, cycle: WindowCycle<AXUIElement>) -> CGRect? {
    // Avoid moving a window when a narrower request resolves to its current width.
    // AppKit can limit growth to the free space below or to the right of the current origin.
    var size = target.size
    guard mayWrite, let dimensions = AXValueCreate(.cgSize, &size), let from = frame(),
      AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, dimensions) == .success
    else { return nil }
    // The size asked for, exactly: a frame that is as wide or wider already is not evidence
    // that the window has taken what was written, as one that resizes on a later turn shows.
    func sized(_ frame: CGRect) -> Bool {
      abs(frame.width - target.width) <= 2 && abs(frame.height - target.height) <= 2
    }
    // Read once the window has had time to take the size, or to show that it keeps another.
    guard var resized = Asking.resting(self, from: from, until: sized) else { return nil }
    if resized.width < target.width || abs(resized.height - target.height) > 2 {
      guard let adjusted = Asking.asking(self, target, resize: true, until: sized) else { return nil }
      resized = adjusted
    }
    let anchored = cycle.screen.anchored(cycle.command, size: resized.size, edge: cycle.edge)
    guard let anchored, abs(anchored.height - target.height) <= 2 else { return nil }
    // Placed by the size it keeps; read once it has come to rest there.
    guard let actual = Asking.asking(self, anchored, resize: false, until: { $0.isNear(anchored) }),
      actual.isNear(anchored)
    else { return nil }
    return actual
  }
}

@MainActor
final class WindowActions {
  var restrictedTo: pid_t?
  let layoutPanel = LayoutPanelController()
  /// The watcher of drags; it asks for the options and shows a refusal as the commands do.
  lazy var snapping = DragSnapping(
    options: { [weak self] in self?.options() ?? .init() },
    notify: { [weak self] in self?.notify($0) })
  var fixtureInput: ((WindowCommand, CGRect) -> CGRect)?
  private(set) var hud: NSPanel?
  private(set) var outstanding = 0
  private var pending: Task<Void, Never>?
  private var dismiss: Task<Void, Never>?
  private var screenWatch: ScreenWatch?

  func run(
    _ command: WindowCommand, front: Frontmost, host: NSPanel? = nil,
    success: @escaping () -> Void = {}
  ) {
    guard AXIsProcessTrusted() else {
      notify(Strings.needAccess, access: true)
      return
    }
    let permitted = self.permitted
    // A command of an inspection session runs on a window of a process its harness named, and on no other.
    guard let target = front.target,
      restrictedTo == nil || restrictedTo == target.processIdentifier,
      DragSnapping.permitted(target.processIdentifier, among: permitted),
      let captured = front.window,
      NSScreen.screens.first != nil
    else {
      notify(Strings.missingWindow)
      return
    }
    let panel: FramePanel?
    if (command == .moveExact || command == .resizeExact)
      && (restrictedTo == nil || fixtureInput == nil)
    {
      let input = FramePanel(command, host: host)
      guard input.begin() else {
        input.finish()
        notify(Strings.missingWindow)
        return
      }
      panel = input
    } else {
      panel = nil
    }
    let screens = ScreenArea.now()
    // Serialize rapid presses across animation suspension points, preserving each capture.
    let previous = pending
    outstanding += 1
    pending = Task {
      defer {
        panel?.finish()
        outstanding -= 1
      }
      await previous?.value
      guard let window = await captured.value, !target.isTerminated,
        target.isActive || NSApp.isActive
      else {
        notify(Strings.missingWindow)
        return
      }
      if command == .minimizeAll {
        guard await window.stillFocused(), let frame = await window.frame(),
          let screen = ScreenArea.best(screens, for: frame)
        else {
          notify(Strings.missingWindow)
          return
        }
        let pids = NSWorkspace.shared.runningApplications.filter {
          $0 != .current && !$0.isTerminated
            && (restrictedTo == nil || $0.processIdentifier == restrictedTo)
            && DragSnapping.permitted($0.processIdentifier, among: permitted)
        }.map(\.processIdentifier)
        let count = await WindowTarget.minimize(pids, screens: screens, index: screen)
        if count == 0 { notify(Strings.unsupported) } else { success() }
        return
      }
      var exact: CGRect?
      if command == .moveExact || command == .resizeExact {
        guard let before = await window.frame() else {
          notify(Strings.missingWindow)
          return
        }
        if restrictedTo != nil, let fixtureInput {
          exact = fixtureInput(command, before)
        } else {
          exact = panel?.prompt(before: before)
        }
        guard exact != nil, !target.isTerminated, target.isActive || NSApp.isActive else { return }
      }
      if command.isLayout {
        await layout(command, window: window, target: target, screens: screens, host: host, success: success)
        return
      }
      if let problem = await window.apply(command, screens: screens, options: options(), exact: exact)
      {
        // Which command was refused and what was said: nothing of the window, not its title.
        Self.logger.info(
          "window command \(command.id, privacy: .public) refused: \(problem, privacy: .public)")
        notify(problem)
      } else { success() }
    }
  }

  /// Says in the log of the system when a window command is refused, that a report of one can
  /// be told from the run it came from.
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Flit", category: "Windows")

  /// Watches for a display gone or moved. Of the windows Flit moved, those out of every screen
  /// after it are offered a way back in a notice; nothing moves until the user asks for it.
  /// Not in an inspection session: a session moves nothing its harness did not ask for.
  func watchScreens() {
    screenWatch = ScreenWatch { [weak self] in self?.screensChanged($0) }
    screenWatch?.start()
  }

  private func screensChanged(_ screens: [ScreenArea]) {
    Task {
      let stranded = await WindowTarget.stranded(among: screens)
      let offered = ScreenRecovery.offered(stranded.map { $0.managed }, among: screens)
      guard !offered.isEmpty else { return }
      notify(Strings.recoverOffer(offered.count), action: (title: Strings.recover, run: { [weak self] in
        self?.recover(stranded, screens: screens)
      }))
    }
  }

  private func recover(_ stranded: [(window: WindowTarget, managed: ManagedWindow)], screens: [ScreenArea]) {
    let options = options()
    Task {
      let (back, left) = await WindowTarget.recover(stranded, among: screens, options: options)
      notify(back == 0 ? Strings.unsupported : Strings.recovered(back, left))
    }
  }

  private func options() -> WindowOptions {
    let defaults = Preferences.current
    var options = WindowOptions(
      edge: CGFloat(defaults.integer(forKey: "edge")),
      gap: CGFloat(defaults.integer(forKey: "gap")),
      animate: defaults.bool(forKey: "animate")
        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    options.loadWidths(defaults)
    return options
  }

  /// The panel of a layout command for a window. It is a picture until a choice is confirmed;
  /// the windows it lists arrive while it is open.
  private func layout(
    _ command: WindowCommand, window: WindowTarget, target: NSRunningApplication,
    screens: [ScreenArea], host: NSPanel?, success: @escaping () -> Void
  ) async {
    guard let before = await window.frame(), let index = ScreenArea.best(screens, for: before) else {
      notify(Strings.missingWindow)
      return
    }
    let options = options()
    let screen = screens[index]
    let available = screen.visible.width - 2 * options.edge - options.gap
    let restrictedTo = restrictedTo
    let permitted = self.permitted
    // The windows the saved layouts were given, that the listing tells which are still those windows.
    let given = command == .layoutPresets ? LayoutPresetMemory.all.values.flatMap { Array($0.values) } : []
    let listing = Task {
      await LayoutWindows.listing(
        for: window, before: before, screens: screens, screen: index, restrictedTo: restrictedTo,
        including: command != .splitLayout, permitted: permitted, remembering: given)
    }
    switch command {
    case .saveLayout:
      layoutPanel.deleted = nil
      let model = LayoutPanelModel.saving(screen: screen, screens: screens, presets: LayoutPresetStore.load(Preferences.current))
      async let chosen = layoutPanel.choose(model, on: screen, in: host)
      let listed = await listing.value
      if layoutPanel.showing { model.offer(candidates(listed.candidates), current: before) }
      guard case .saved(let preset, let windows) = await chosen else { return }
      presetSaved(preset, windows)
    case .layoutPresets:
      layoutPanel.deleted = { [weak self] in self?.presetDeleted($0) }
      let model = LayoutPanelModel.placing(
        screen: screen, screens: screens, presets: LayoutPresetStore.load(Preferences.current),
        memories: LayoutPresetMemory.all)
      async let chosen = layoutPanel.choose(model, on: screen, in: host)
      let listed = await listing.value
      // A window a layout was given is had for its place again only while the listing still
      // knows it for that window; any other leaves the place to the user.
      if layoutPanel.showing { model.offer(candidates(listed.candidates), current: before, confirmed: listed.confirmed) }
      guard case .place(let preset, let windows) = await chosen else { return }
      guard !target.isTerminated, target.isActive || NSApp.isActive else { return }
      switch await PresetApplier.apply(preset, to: windows, screens: screens, options: options) {
      case .applied:
        success()
        LayoutPresetMemory.remember(preset, windows)
      case .changed: notify(Strings.presetChanged)
      case .failed:
        // The user gave these windows these places, though they would not go: they are had for
        // them again.
        LayoutPresetMemory.remember(preset, windows)
        notify(Strings.presetFailed)
      case .noScreen: notify(Strings.presetNoScreen)
      }
    default:
      let model = LayoutPanelModel(
        choice: LayoutChoice(before: before, screen: screen, available: available, candidates: [], partner: nil),
        current: "", before: before, screen: screen, available: available, edge: options.edge)
      async let chosen = layoutPanel.choose(model, on: screen, in: host)
      let listed = await listing.value
      if layoutPanel.showing {
        model.current = listed.current
        model.listing = false
        // A choice already made stands; the list only grows under it.
        if model.touched {
          model.choice.candidates = listed.candidates
        } else {
          model.choice = LayoutChoice(
            before: before, screen: screen, available: available, candidates: listed.candidates,
            partner: listed.partner, side: listed.side, lost: listed.lost)
        }
      }
      guard case .split(let selection) = await chosen else { return }
      guard !target.isTerminated, target.isActive || NSApp.isActive else { return }
      let candidate = listed.candidates.first { $0.key == selection.other }
      if let problem = await window.applyLayout(
        selection, candidate: candidate, before: before, screens: screens, options: options)
      {
        notify(problem)
      } else { success() }
    }
  }

  /// The processes whose windows this session may act on: every one, as the installed Flit
  /// does, or those a harness named an inspection session.
  private var permitted: Set<ProcessIdentity>? {
    DragSnapping.permitted(
      environment: ProcessInfo.processInfo.environment, inspection: Preferences.inspectionID)
  }

  /// The windows listed, with the identifier of each application: what a layout is saved by.
  private func candidates(_ listed: [LayoutCandidate<LayoutWindow>]) -> [PresetCandidate] {
    listed.map { PresetCandidate(window: $0, bundle: NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier) }
  }

  /// A layout saved from the panel: kept with the others, its windows remembered for its
  /// places, and said so.
  private func presetSaved(_ preset: LayoutPreset, _ windows: [LayoutWindow]) {
    var presets = LayoutPresetStore.load(Preferences.current).filter { $0.id != preset.id }
    presets.append(preset)
    do {
      try LayoutPresetStore.save(presets, to: Preferences.current)
      LayoutPresetMemory.remember(preset, windows)
      notify(Strings.presetSaved(preset.name))
    } catch {
      notify(Strings.saveFailed)
    }
  }

  private func presetDeleted(_ preset: LayoutPreset) {
    LayoutPresetMemory.forget(preset)
    let presets = LayoutPresetStore.load(Preferences.current).filter { $0.id != preset.id }
    do {
      try LayoutPresetStore.save(presets, to: Preferences.current)
      notify(Strings.presetDeleted(preset.name))
    } catch {
      notify(Strings.saveFailed)
    }
  }

  /// `action`: a button of the notice that runs what is given; the notice stays for it as long
  /// as one does for a shortcut.
  func notify(
    _ message: String, access: Bool = false, shortcut: Bool = false,
    action: (title: String, run: @MainActor () -> Void)? = nil
  ) {
    dismiss?.cancel()
    hud?.orderOut(nil)
    let panel = NSPanel.notice { panel in
      HStack(spacing: 12) {
        SymbolTile(
          symbol: shortcut ? "keyboard" : access ? "lock.fill" : "exclamationmark",
          color: shortcut ? .blue : .orange, size: 28)
        Text(message).font(.system(size: 14, weight: .medium))
        if access {
          Button(Strings.systemSettings) { ControlSettings.open() }
        }
        if let action {
          Button(action.title) {
            panel.orderOut(nil)
            action.run()
          }
        }
      }.padding(.horizontal, 17).padding(.vertical, 13).flitGlass(radius: 23)
    }
    panel.center()
    hud = panel
    dismiss = panel.showNotice(for: shortcut || action != nil ? 15 : (access ? 6 : 3))
  }
}
