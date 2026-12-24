import AppKit

extension WindowTarget: LayoutPane {
  /// To a frame of a saved layout. A window whose application insists on more width keeps it,
  /// at the left and top of the frame; it stands anywhere else and this is not done. Where it
  /// is and how it goes back are those of a split, `current` and `putBack`.
  func layOut(_ frame: CGRect) -> Bool {
    func stands(_ actual: CGRect) -> Bool {
      abs(actual.minX - frame.minX) <= 2 && abs(actual.minY - frame.minY) <= 2
        && abs(actual.height - frame.height) <= 2 && actual.width >= frame.width - 2
    }
    // Read once the window has had time to take the frame, as a window is after a command.
    guard writable(kAXPositionAttribute), writable(kAXSizeAttribute),
      let actual = Asking.asking(self, frame, resize: true, until: stands)
    else { return false }
    return stands(actual)
  }
}

/// Carries a saved layout out. Every window is found again as the window the user gave its
/// place before anything moves, and the windows move as one change.
@AXWorker enum PresetApplier {
  enum Outcome: Equatable, Sendable {
    /// Every window is where the layout has it.
    case applied
    /// A window could not be found again as the one that was chosen: nothing moved.
    case changed
    /// A window would not go where the layout has it: every window is back where it was.
    case failed
    /// The screen the layout was saved on is not among the screens now.
    case noScreen
  }

  /// The window of a layout as it is now, as its application tells of it: still on screen
  /// under its own number, in the process it was listed in, the one window of its application
  /// standing there, the very window that was listed and not another under its number, and one
  /// nothing else is moving. Nil, and nothing asked of any window, for any other.
  static func key<K: Hashable>(
    _ window: LayoutWindow, onScreen: [OnScreenWindow], facts: (pid_t) -> [K: WindowFacts],
    started: (pid_t) -> UInt64?, claimed: [LayoutWindow: K], taken: (K) -> Bool
  ) -> K? {
    let candidate = LayoutCandidate(
      key: window, windowID: window.id, pid: window.pid, application: "", title: "", frame: .zero)
    guard
      let key = LayoutCandidates.resolve(
        candidate, onScreen: onScreen, windows: facts, started: started, claimed: claimed[window]),
      !taken(key)
    else { return nil }
    return key
  }

  /// What is to move: every window found again, with where it stands now and where the layout
  /// has it. Nil, and nothing asked of any window, as soon as the windows do not match the
  /// places one to one, or one is not found again as the window it was given as, or where it
  /// stands cannot be read. Finding is asked of `find` a window at a time: a window nobody hands
  /// in is never reached.
  static func moves<P: LayoutPane>(
    _ preset: LayoutPreset, windows: [LayoutWindow], screen: ScreenArea, find: (LayoutWindow) -> P?
  ) -> [(pane: P, frame: CGRect, before: CGRect)]? {
    // One window for each place, and no window for two.
    guard windows.count == preset.slots.count, Set(windows).count == windows.count else { return nil }
    var moves: [(pane: P, frame: CGRect, before: CGRect)] = []
    for (slot, window) in zip(preset.slots, windows) {
      guard let pane = find(window), let before = pane.current else { return nil }
      moves.append((pane, slot.frame(in: screen.visible), before))
    }
    return moves
  }

  /// Moves the windows as one change: every one goes, or none does.
  static func place<P: LayoutPane>(_ moves: [(pane: P, frame: CGRect, before: CGRect)]) -> Outcome {
    LayoutSet.place(moves.map { (pane: $0.pane, frame: $0.frame) }) == .applied ? .applied : .failed
  }

  static func apply(
    _ preset: LayoutPreset, to windows: [LayoutWindow], screens: [ScreenArea], options: WindowOptions
  ) async -> Outcome {
    guard let screen = LayoutPreset.screen(for: preset, among: screens) else { return .noScreen }
    LayoutClaims.prune()
    let onScreen = LayoutWindows.onScreen()
    let claims = LayoutClaims.all
    var facts: [pid_t: [AXUIElement: WindowFacts]] = [:]
    func known(_ pid: pid_t) -> [AXUIElement: WindowFacts] {
      if facts[pid] == nil { facts[pid] = LayoutWindows.windows(of: pid) }
      return facts[pid] ?? [:]
    }
    guard let moves = moves(
      preset, windows: windows, screen: screen,
      find: { (window: LayoutWindow) -> WindowTarget? in
        guard
          let element = key(
            window, onScreen: onScreen, facts: known, started: ProcessIdentity.started, claimed: claims,
            taken: { WindowTarget.active.contains($0) })
        else { return nil }
        let target = WindowTarget(pid: window.pid, element: element)
        guard target.writable(kAXPositionAttribute), target.writable(kAXSizeAttribute) else { return nil }
        return target
      })
    else { return .changed }
    guard place(moves) == .applied else { return .failed }
    for (window, move) in zip(windows, moves) { LayoutClaims.claim(window, move.pane.element) }
    // Each window goes back where it was with a restore, as after a command, and starts its
    // cycle over. Two left as a side command leaves them, each on its side, are a pair.
    WindowTarget.cycle = nil
    // A restore, run on any of them, puts them all back where they stood.
    WindowTarget.placed.clear()
    for move in moves {
      let frame = move.frame
      WindowTarget.remember(move.pane.element, before: move.before, command: .layoutPresets, on: screen)
      WindowTarget.placed.success(move.pane.element, original: move.before, command: .layoutPresets, on: screen)
      if Splitter.inPlace(frame, on: .left, width: frame.width, screen: screen, edge: options.edge) {
        WindowTarget.sides.record(
          move.pane.element,
          SideLayout(side: .left, screen: screen, frame: frame, asked: frame.width, minimum: nil))
      } else if Splitter.inPlace(frame, on: .right, width: frame.width, screen: screen, edge: options.edge) {
        WindowTarget.sides.record(
          move.pane.element,
          SideLayout(side: .right, screen: screen, frame: frame, asked: frame.width, minimum: nil))
      } else {
        WindowTarget.sides.remove(move.pane.element)
      }
    }
    return .applied
  }
}
