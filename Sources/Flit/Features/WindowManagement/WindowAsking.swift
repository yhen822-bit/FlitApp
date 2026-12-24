import Foundation

/// A window as a frame is asked of it: written one, and read back where it is.
@AXWorker protocol SettlingPane {
  /// Writes a frame to the window; whether the writing was taken.
  func write(_ rect: CGRect, resize: Bool) -> Bool
  /// Where the window is now; nil when it cannot be read.
  func frame() -> CGRect?
}

/// How long a window is given to take a frame written to it, how long its frame has to stand
/// still first, and how long it is asked again for a frame it keeps falling short of.
@AXWorker enum Asking {
  static let settling: Duration = .milliseconds(300)
  static let still: Duration = .milliseconds(150)
  static let limit: Duration = .milliseconds(600)
  /// How long lies between two readings of a frame that is still moving.
  static let between: Duration = .milliseconds(15)
  /// How far a window may stand from where it was asked and be had as there: an application
  /// may keep its window on a grid of its own, and stand as near as that grid allows.
  static let onGrid: CGFloat = 4

  /// The frame of the window once it has had time to take what was written to it, from `from`.
  /// Changed by the first reading, it takes what it is written at once, and that frame is had.
  /// Otherwise it is read again while it is not where `done` has it, until it is, until its
  /// frame has not changed for a while, or until no time is left; then the frame it has. Nil
  /// when it cannot be read. Time is `now`, and passes by `pace`.
  static func resting(
    _ pane: some SettlingPane, from: CGRect?, until done: (CGRect) -> Bool,
    now: () -> ContinuousClock.Instant = { .now }, pace: (Duration) -> Void = wait
  ) -> CGRect? {
    read(pane, from: from, until: done, now: now, pace: pace)?.frame
  }

  /// A reading as `resting` has it, and whether the frame was still moving when no time was
  /// left: a window is not asked again while it is moving, as one being dragged by hand is.
  private static func read(
    _ pane: some SettlingPane, from: CGRect?, until done: (CGRect) -> Bool,
    now: () -> ContinuousClock.Instant, pace: (Duration) -> Void
  ) -> (frame: CGRect, moving: Bool)? {
    let start = now()
    var since = start
    var current = pane.frame()
    if let reading = current, let from, reading != from { return current.map { ($0, false) } }
    while let frame = current, !done(frame), now() - start < settling, now() - since < still {
      pace(between)
      let next = pane.frame()
      if next != current { since = now() }
      current = next
    }
    return current.map { ($0, !done($0) && now() - since < still) }
  }

  /// Writes a frame and reads the window once it has come to rest. Asked for it again while it
  /// came to rest elsewhere, not still moving, and that was a change from before: an
  /// application that takes a frame on a later turn of its own has each of the writes composed
  /// with the frame from before any of them, so that what it takes is cut to the room below or
  /// right of where it stood. Before each asking again there is a `pause`, and `again` is had.
  /// The frame it came to rest at last, or nil when the window cannot be written or read.
  static func asking(
    _ pane: some SettlingPane, _ rect: CGRect, resize: Bool, until done: (CGRect) -> Bool,
    pause: Duration = .zero, again: () -> Bool = { true },
    now: () -> ContinuousClock.Instant = { .now }, pace: (Duration) -> Void = wait
  ) -> CGRect? {
    let deadline = now() + limit
    var before = pane.frame()
    for round in 1...4 {
      if round > 1, pause > .zero { pace(pause) }
      guard pane.write(rect, resize: resize),
        let rest = read(pane, from: before, until: done, now: now, pace: pace)
      else { return nil }
      if done(rest.frame) || rest.frame == before || rest.moving || now() >= deadline {
        return rest.frame
      }
      guard again() else { return rest.frame }
      before = rest.frame
    }
    return before
  }

  nonisolated static func wait(_ duration: Duration) {
    Thread.sleep(forTimeInterval: TimeInterval(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
  }
}

extension WindowTarget: SettlingPane {}
