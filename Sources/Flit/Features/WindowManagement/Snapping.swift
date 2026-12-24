import CoreGraphics
import Foundation

/// Where a window dragged to an edge of a screen would go: the command whose layout it takes,
/// as at the first step of its cycle, and the screen.
struct SnapTarget: Equatable, Sendable {
  let command: WindowCommand
  let screen: ScreenArea

  /// The frame the window is asked for, as the command would place it: the first step of the
  /// cycle, inside the edge margin, leaving the window gap.
  func frame(edge: CGFloat, gap: CGFloat, widths: WindowWidths?) -> CGRect? {
    screen.target(command, original: .zero, edge: edge, gap: gap, step: 0, widths: widths)
  }
}

enum Snapping {
  /// How near an edge of a screen, in points, the pointer must be.
  static let reach: CGFloat = 20

  /// The zone the pointer is in, on the screen it is on. A corner comes before the edges it is
  /// on. An edge with another screen beside it is a way across, not an edge of the desk, and
  /// has no zone: a window on its way to that screen is left alone. The bottom has none either.
  static func target(at point: CGPoint, screens: [ScreenArea]) -> SnapTarget? {
    guard let screen = screens.first(where: { $0.frame.contains(point) }) else { return nil }
    let left = point.x - screen.frame.minX < reach
    let right = screen.frame.maxX - point.x < reach
    let top = point.y - screen.frame.minY < reach
    // Just outside the screen, beside the pointer: is any other screen there?
    func beside(_ probe: CGRect) -> Bool {
      screens.contains { !$0.frame.equalTo(screen.frame) && $0.frame.intersects(probe) }
    }
    let besideLeft = !beside(CGRect(x: screen.frame.minX - 2, y: point.y - 2, width: 2, height: 4))
    let besideRight = !beside(CGRect(x: screen.frame.maxX, y: point.y - 2, width: 2, height: 4))
    let above = !beside(CGRect(x: point.x - 2, y: screen.frame.minY - 2, width: 4, height: 2))
    if left && top && besideLeft && above { return SnapTarget(command: .topLeft, screen: screen) }
    if right && top && besideRight && above { return SnapTarget(command: .topRight, screen: screen) }
    if top && above { return SnapTarget(command: .maximize, screen: screen) }
    if left && besideLeft { return SnapTarget(command: .left, screen: screen) }
    if right && besideRight { return SnapTarget(command: .right, screen: screen) }
    return nil
  }
}

/// Whether a window is being dragged, told from how its frame follows the pointer. A click, a
/// drag of text or of a file inside a window and a resize all leave it other than a drag by
/// the title bar does; none of them is to show a preview.
struct DragProof: Equatable, Sendable {
  /// The window and the pointer at one moment.
  struct Sample: Equatable, Sendable {
    var frame: CGRect
    var pointer: CGPoint
  }
  enum Verdict: Equatable, Sendable {
    /// Nothing decided yet: the pointer has hardly moved, or the window has not been seen to
    /// go with it.
    case wait
    /// The window goes with the pointer: it is being dragged.
    case follows
    /// The window changed shape, or the pointer has gone a good way and the window has not
    /// gone with it over a number of readings.
    case other
  }

  /// The pointer must move this far, in points, from the first reading before any is counted.
  static let least: CGFloat = 4
  /// The pointer has gone this far, in points, before a window that stays is given up.
  static let far: CGFloat = 24
  /// Readings of a window that does not follow before the drag is given up.
  static let mostReadings = 5

  /// The first reading: every later one is measured from it, so that a window a few moments
  /// behind the pointer is still seen to go with it.
  private(set) var first: Sample?
  private(set) var readings = 0

  var pending: Bool { first != nil }

  mutating func begin(_ sample: Sample) {
    first = sample
    readings = 0
  }

  mutating func end() {
    first = nil
    readings = 0
  }

  mutating func check(_ next: Sample) -> Verdict {
    guard let first else { return .wait }
    // A window that changes shape is being resized, wherever its corner goes.
    guard abs(next.frame.width - first.frame.width) <= 1, abs(next.frame.height - first.frame.height) <= 1 else {
      return .other
    }
    let by = CGVector(dx: next.pointer.x - first.pointer.x, dy: next.pointer.y - first.pointer.y)
    guard hypot(by.dx, by.dy) >= Self.least else { return .wait }
    readings += 1
    if Self.follows(from: first.frame, to: next.frame, by: by) { return .follows }
    // A window being dragged follows the pointer a moment behind: until it has had a few
    // readings, nothing is held against it.
    return readings >= Self.mostReadings && hypot(by.dx, by.dy) >= Self.far ? .other : .wait
  }

  /// Whether the window went with the pointer, the same way, keeping its size. It is a moment
  /// behind it, and one held at an edge of the screen is short on that axis only: it has gone
  /// a third of the way at least. One that does not go, as when its text is being selected,
  /// one that goes another way, and one that changes shape do not.
  static func follows(from: CGRect, to: CGRect, by pointer: CGVector) -> Bool {
    guard abs(from.width - to.width) <= 1, abs(from.height - to.height) <= 1 else { return false }
    let dx = to.minX - from.minX, dy = to.minY - from.minY
    let moved = hypot(dx, dy), asked = hypot(pointer.dx, pointer.dy)
    guard moved * 3 >= asked, moved > 0 else { return false }
    // Not against the pointer on either axis; on an axis the pointer hardly moved, the
    // window may go a little either way.
    return dx * pointer.dx >= -1 && dy * pointer.dy >= -1
  }
}
