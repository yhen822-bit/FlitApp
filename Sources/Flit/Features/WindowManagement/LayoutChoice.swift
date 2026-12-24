import CoreGraphics
import Foundation

/// How two windows share the width of a screen: the share of the window the command is run on,
/// in percent. The other side takes the rest.
struct SplitRatio: Equatable, Sendable, Identifiable {
  /// The shares offered, widest for the current window first. Each has its mirror in the list.
  static let all: [Self] = [70, 67, 60, 50, 40, 33, 30].map(Self.init)
  let share: Int
  var id: Int { share }
  /// What the other side gets.
  var rest: Int { 100 - share }
  /// The width of the current window's side; the other side takes what remains.
  func width(of available: CGFloat) -> CGFloat {
    max(0, available) > 0 ? floor(max(0, available) * CGFloat(share) / 100) : 0
  }
  /// The offered share closest to one measured.
  static func nearest(to share: CGFloat) -> Self {
    all.min {
      abs(CGFloat($0.share) - share) < abs(CGFloat($1.share) - share)
    } ?? all[3]
  }
}

/// A window that may take the other side, as it stood when it was listed. The name is shown to
/// tell windows apart while the panel is open; nothing of it is kept.
struct LayoutCandidate<Key: Hashable & Sendable>: Equatable, Sendable, Identifiable {
  let key: Key
  let windowID: CGWindowID
  var id: CGWindowID { windowID }
  let pid: pid_t
  let application: String
  let title: String
  let frame: CGRect
  init(key: Key, windowID: CGWindowID, pid: pid_t, application: String, title: String, frame: CGRect) {
    self.key = key
    self.windowID = windowID
    self.pid = pid
    self.application = application
    self.title = title
    self.frame = frame
  }
  /// Where the window stands on its screen, for two windows of one application with one name.
  func position(in visible: CGRect) -> String {
    guard visible.width > 0, visible.height > 0 else { return "" }
    let column = Int(((frame.midX - visible.minX) / visible.width * 3).rounded(.down))
    let row = Int(((frame.midY - visible.minY) / visible.height * 3).rounded(.down))
    return parts[min(2, max(0, row))][min(2, max(0, column))]
  }
}

/// Names of the nine parts of a screen, by row then column.
private let parts = [
  ["左上", "中上", "右上"],
  ["左中", "正中", "右中"],
  ["左下", "中下", "右下"],
]

/// What the split layout panel offers and what it has chosen. Nothing here moves a window: the
/// panel is a picture of this, and a decision is carried out only once it is confirmed.
struct LayoutChoice<Key: Hashable & Sendable>: Equatable, Sendable {
  /// A key of the panel.
  enum Press: Equatable, Sendable {
    case up, down, left, right, confirm, cancel

    /// The key of the pages that an event stands for, as far as it is one of the split: the
    /// space bar and the delete key belong to the other pages.
    init?(_ key: LayoutPanelKey) {
      switch key {
      case .up: self = .up
      case .down: self = .down
      case .left: self = .left
      case .right: self = .right
      case .confirm: self = .confirm
      case .cancel: self = .cancel
      case .space, .delete: return nil
      }
    }
  }
  enum Decision: Equatable {
    /// The keys did their work inside the panel.
    case stay
    case confirm(Selection)
    case cancel
  }
  /// Which entry of the panel takes the arrow keys that change a value.
  enum Entry: Hashable, Sendable {
    case ratio, side, keep, window(Key)
  }
  struct Selection: Equatable, Sendable {
    var ratio: SplitRatio
    /// The side the current window goes to; the other window, if any, takes the other one.
    var side: WindowCommand
    /// The window for the other side; nil leaves that side as it is.
    var other: Key?
  }

  var ratios: [SplitRatio]
  var ratio: SplitRatio
  var side: WindowCommand
  var candidates: [LayoutCandidate<Key>]
  /// The window chosen for the other side; nil leaves that side as it is.
  var other: Key?
  /// The entry the arrow keys are on. Coming to a line of the list is choosing it.
  var focus: Entry

  /// A choice as it opens: on the side the window is on, or where Flit left it; with the window
  /// Flit knows as its partner, or the only other window, or none. When a window Flit put on
  /// the other side is gone (`lost`), the only other window is not chosen in its place: the
  /// user comes to one.
  init(
    ratios: [SplitRatio] = SplitRatio.all, before: CGRect, screen: ScreenArea, available: CGFloat,
    candidates: [LayoutCandidate<Key>], partner: Key?, side known: WindowCommand? = nil, lost: Bool = false
  ) {
    self.ratios = ratios.isEmpty ? SplitRatio.all : ratios
    side = known ?? (before.midX < screen.visible.midX ? .left : .right)
    ratio = partner == nil
      ? (self.ratios.contains(SplitRatio(share: 50)) ? SplitRatio(share: 50) : self.ratios[0])
      : SplitRatio.nearest(to: available > 0 ? before.width / available * 100 : 50)
    if !self.ratios.contains(ratio) { ratio = self.ratios[0] }
    self.candidates = candidates
    other = partner.flatMap { key in candidates.first { $0.key == key }?.key }
      ?? (lost || candidates.count != 1 ? nil : candidates[0].key)
    // The keys start at the share; a window already chosen for the other side stays chosen.
    focus = .ratio
  }

  init(
    ratios: [SplitRatio] = SplitRatio.all, ratio: SplitRatio, side: WindowCommand,
    candidates: [LayoutCandidate<Key>], other: Key?, focus: Entry
  ) {
    self.ratios = ratios
    self.ratio = ratio
    self.side = side
    self.candidates = candidates
    self.other = other
    self.focus = focus
  }

  /// The entries in the order the up and down keys pass them.
  var entries: [Entry] { [.ratio, .side, .keep] + candidates.map { .window($0.key) } }

  var selection: Selection { Selection(ratio: ratio, side: side, other: other) }

  /// The frames the choice asks for, before any window has had its say. `available` is the
  /// width the two sides share, the usable width less the gap between them.
  func frames(available: CGFloat, edge: CGFloat, screen: ScreenArea) -> (current: CGRect?, other: CGRect?) {
    let width = ratio.width(of: available)
    let height = screen.visible.height - 2 * edge
    return (
      screen.anchored(side, size: CGSize(width: width, height: height), edge: edge),
      screen.anchored(side.across, size: CGSize(width: available - width, height: height), edge: edge)
    )
  }

  /// One key of the panel. Up and down pass from entry to entry; left and right change the
  /// entry they are on: a share, the side, or which window takes the other side.
  mutating func press(_ key: Press) -> Decision {
    let entries = self.entries
    let index = entries.firstIndex(of: focus) ?? 0
    switch key {
    case .cancel:
      return .cancel
    case .confirm:
      return .confirm(selection)
    case .up:
      focus = entries[(index + entries.count - 1) % entries.count]
      takeFocus()
    case .down:
      focus = entries[(index + 1) % entries.count]
      takeFocus()
    case .left, .right:
      let step = key == .left ? -1 : 1
      switch focus {
      case .ratio:
        let at = ratios.firstIndex(of: ratio) ?? 0
        ratio = ratios[(at + step + ratios.count) % ratios.count]
      case .side:
        side = step < 0 ? .left : .right
      case .keep, .window:
        // The list runs top to bottom: left and right move in it like up and down.
        let list = Array(entries.dropFirst(2))
        let at = list.firstIndex(of: focus) ?? 0
        focus = list[(at + step + list.count) % list.count]
        takeFocus()
      }
    }
    return .stay
  }

  /// A line of the list that has the keys has the choice of the other side.
  mutating func takeFocus() {
    if case .window(let key) = focus { other = key } else if focus == .keep { other = nil }
  }

  /// A click on one share, one side, or one window of the list.
  mutating func choose(_ entry: Entry, value: SplitRatio? = nil, side chosen: WindowCommand? = nil) {
    switch entry {
    case .ratio:
      if let value, ratios.contains(value) { ratio = value }
    case .side:
      if let chosen { side = chosen }
    case .keep, .window:
      break
    }
    focus = entry
    takeFocus()
  }
}
