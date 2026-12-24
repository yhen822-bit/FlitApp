import Foundation

/// A window Flit put on one side of a screen, as it was left there.
struct SideLayout: Equatable, Sendable {
  let side: WindowCommand
  let screen: ScreenArea
  /// Where Flit left the window. Another frame means it was changed since, by hand or by
  /// another command, and it no longer takes part in a pair.
  let frame: CGRect
  /// The width the step of the cycle asked for. The window is wider only when its application
  /// refused to go that narrow.
  let asked: CGFloat
  /// The narrowest width the window is known to keep; nil until it refused a step.
  let minimum: CGFloat?
}

/// The windows Flit put on a side of a screen, newest last.
struct SideLayouts<Key: Hashable> {
  private(set) var layouts: [Key: SideLayout] = [:]
  private(set) var newest: [Key] = []
  /// Where the windows Flit put on a side stood before they were gone, newest last. A side
  /// that lost its window is known by them after the window itself can no longer be read.
  private(set) var gone: [SideLayout] = []

  func layout(_ key: Key) -> SideLayout? { layouts[key] }

  mutating func record(_ key: Key, _ layout: SideLayout) {
    remove(key)
    layouts[key] = layout
    newest.append(key)
  }

  mutating func remove(_ key: Key) {
    layouts[key] = nil
    newest.removeAll { $0 == key }
  }

  /// A window Flit put on a side is gone: where it was left is kept, so that the side it took
  /// is known to have lost the window rather than never to have had one.
  mutating func vanish(_ key: Key) {
    guard let layout = layouts[key] else { return }
    gone.append(layout)
    if gone.count > 32 { gone.removeFirst() }
    remove(key)
  }

  /// The layout of a window while it still is what Flit left and the window is on screen;
  /// nil, and the layout dropped, when the window was changed since.
  mutating func confirmed(
    _ key: Key, current: (Key) -> CGRect?, onScreen: (Key) -> Bool
  ) -> SideLayout? {
    guard let layout = layouts[key], let frame = current(key) else { return nil }
    guard frame.isNear(layout.frame) else {
      remove(key)
      return nil
    }
    return onScreen(key) ? layout : nil
  }

  /// What became of the window Flit put on the other side of a screen.
  enum Counterpart: Equatable {
    /// None was put there that still stands as it was left.
    case none
    /// The window Flit most recently put there, still where Flit left it and on screen.
    case found(Key, SideLayout)
    /// One was put there and is gone or cannot be read, and none that stands is had in its
    /// place. Nothing is chosen in its stead: the user names a window.
    case lost
  }

  /// The window Flit most recently put on the other side of a screen, when it still stands
  /// where Flit left it and is on screen. Never `driver`, the window asking: one that was put
  /// on the far side itself and is asked for this side goes alone. A window found changed
  /// since is let go: its layout was changed by hand or by another command. One that cannot be
  /// read ends the search: nothing is guessed from a window laid out before it, and the side
  /// is lost rather than open to any window that happens to be there.
  mutating func counterpart(
    on screen: ScreenArea, of side: WindowCommand, otherThan driver: Key?, current: (Key) -> CGRect?,
    onScreen: (Key) -> Bool
  ) -> Counterpart {
    for key in newest.reversed() {
      guard key != driver, let layout = layouts[key], layout.side == side.across,
        layout.screen == screen
      else { continue }
      guard let frame = current(key) else { return .lost }
      guard frame.isNear(layout.frame) else {
        remove(key)
        continue
      }
      return onScreen(key) ? .found(key, layout) : .none
    }
    return gone.contains { $0.side == side.across && $0.screen == screen } ? .lost : .none
  }

  /// The window Flit most recently put on the other side of a screen, when it still stands
  /// where Flit left it and is on screen; nil when there is none, or when one is gone.
  mutating func partner(
    on screen: ScreenArea, of side: WindowCommand, otherThan driver: Key?, current: (Key) -> CGRect?,
    onScreen: (Key) -> Bool
  ) -> (key: Key, layout: SideLayout)? {
    if case .found(let key, let layout) = counterpart(
      on: screen, of: side, otherThan: driver, current: current, onScreen: onScreen)
    {
      return (key, layout)
    }
    return nil
  }
}

/// What the split does with a window: to a width on one side of its screen, or back to a frame.
@AXWorker protocol SplitPane: Sendable {
  /// Where the window is now; nil when it cannot be read.
  var current: CGRect? { get }
  /// Sets the window to a width and the usable height on one side of the screen and answers
  /// where it settled, or nil when it could not be moved and is back where it was. An
  /// application may keep the window wider than asked.
  func place(_ side: WindowCommand, width: CGFloat, screen: ScreenArea, options: WindowOptions) -> CGRect?
  /// Puts the window back at a frame it had.
  func putBack(_ frame: CGRect) -> Bool
}

enum SplitOutcome: Equatable {
  /// The window the command was run on after the step, and the other window when the step
  /// moved it.
  case applied(driving: CGRect, partner: CGRect?)
  /// The two windows cannot share the screen at these widths; both are back where they were.
  case crowded
  /// A window could not be moved; both are back where they were.
  case failed
}

/// How two windows on opposite sides of a screen share its width.
@AXWorker enum Splitter {
  /// The width the driving window takes before anything is measured: what its step asks for,
  /// less only when the other window's known minimum leaves less.
  static func width(asked: CGFloat, available: CGFloat, partnerMinimum: CGFloat?) -> CGFloat {
    guard let partnerMinimum, partnerMinimum > available - asked else { return asked }
    return available - partnerMinimum
  }

  /// Whether a window already takes one side of a screen as a step would have placed it: at its
  /// edge, the full height of the usable area and as wide as the share, each within two points.
  /// The step leaves it where it is; one moved or resized by hand is placed again. A window of
  /// an application that keeps it on a grid of its own stands as near as it can, and is had as
  /// placed: asked again for the share it would be moved by a point or two, and the step spent.
  static func inPlace(
    _ frame: CGRect, on side: WindowCommand, width: CGFloat, screen: ScreenArea, edge: CGFloat
  ) -> Bool {
    let region = screen.visible.insetBy(dx: edge, dy: edge)
    guard
      side.isSide, width > 0, abs(frame.width - width) <= 2, abs(frame.height - region.height) <= 2,
      let anchor = screen.anchored(side, size: CGSize(width: width, height: frame.height), edge: edge)
    else { return false }
    return abs(frame.minX - anchor.minX) <= 2 && abs(frame.minY - anchor.minY) <= 2
  }

  /// Whether the step of a side cycle is the layout already there, so that it moves nothing:
  /// the window takes its side of the screen as the step would leave it, and, linked, the
  /// window on the other side has the rest of the width.
  static func stepInPlace(
    _ frame: CGRect, side: WindowCommand, width: CGFloat, screen: ScreenArea, edge: CGFloat,
    other: CGRect?, available: CGFloat, link: Bool
  ) -> Bool {
    guard inPlace(frame, on: side, width: width, screen: screen, edge: edge) else { return false }
    return !link || other.map { abs($0.width - (available - width)) <= 2 } == true
  }

  /// Exchanges the sides of a pair. Each window keeps its width.
  static func swap<P: SplitPane>(
    driving: P, partner: P, side: WindowCommand, screen: ScreenArea, options: WindowOptions
  ) -> SplitOutcome {
    guard side.isSide, let before = driving.current, let other = partner.current else { return .failed }
    var done = false
    defer {
      if !done {
        _ = driving.putBack(before)
        _ = partner.putBack(other)
      }
    }
    guard
      let mine = driving.place(side.across, width: before.width, screen: screen, options: options),
      abs(mine.width - before.width) <= 2,
      let moved = partner.place(side, width: other.width, screen: screen, options: options),
      abs(moved.width - other.width) <= 2
    else { return .failed }
    done = true
    return .applied(driving: mine, partner: moved)
  }

  /// Puts a pair back at two frames, or neither.
  static func putBack<P: SplitPane>(_ driving: P, to frame: CGRect, _ partner: P?, to other: CGRect?) -> Bool {
    guard driving.current != nil else { return false }
    let theirs = partner?.current
    if let partner, let other, !partner.putBack(other) { return false }
    guard driving.putBack(frame) else {
      if let partner, other != nil, let theirs { _ = partner.putBack(theirs) }
      return false
    }
    return true
  }

  /// One step of a side cycle on `driving`, with the window Flit put on the other side of the
  /// screen. The other window keeps its place unless a minimum forces the two apart; linked,
  /// the two always share the width. Each window is moved at most twice, and a pair that
  /// cannot fit is put back as it was.
  static func step<P: SplitPane>(
    side: WindowCommand, asked: CGFloat, available: CGFloat, driving: P, partner: P?,
    partnerMinimum: CGFloat?, screen: ScreenArea, options: WindowOptions, link: Bool
  ) -> SplitOutcome {
    guard side.isSide, let before = driving.current else { return .failed }
    let width = width(asked: asked, available: available, partnerMinimum: partnerMinimum)
    guard let placed = driving.place(side, width: width, screen: screen, options: options) else {
      return .failed
    }
    var settled = placed
    // The other window keeps its place while the step was met and no minimum is in the way.
    let kept = !link && width == asked && settled.width <= asked + 2
    guard let partner, !kept, let other = partner.current else {
      return .applied(driving: settled, partner: nil)
    }
    let share = available - settled.width
    guard share > 0 else {
      _ = driving.putBack(before)
      return .crowded
    }
    if inPlace(other, on: side.across, width: share, screen: screen, edge: options.edge) {
      return .applied(driving: settled, partner: nil)
    }
    guard let moved = partner.place(side.across, width: share, screen: screen, options: options) else {
      _ = driving.putBack(before)
      return .failed
    }
    let shared = moved
    if moved.width > share + 2 {
      // The other window keeps more than its share: the driving window gives way.
      let left = available - moved.width
      guard left > 0, let again = driving.place(side, width: left, screen: screen, options: options),
        again.width <= left + 2
      else {
        _ = driving.putBack(before)
        _ = partner.putBack(other)
        return .crowded
      }
      settled = again
    }
    return .applied(driving: settled, partner: shared)
  }
}
