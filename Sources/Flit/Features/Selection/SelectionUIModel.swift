import AppKit

struct SelectionUIButton: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let symbol: String
}

enum SelectionUIResult: Equatable, Sendable {
  case idle, loading, image(Data), error(String), value(String, canReplace: Bool)
  /// A short label for the most useful action, run when its text area is pressed.
  case hint(String, SelectionUICommand)
}

enum SelectionUICommand: Equatable, Sendable {
  case action(String), copy, replace, expand, more

  var actionID: String? {
    switch self {
    case .action(let id): id
    default: nil
    }
  }
}

/// First row, left to right: 复制原文 first, then the result capsule with its
/// copy and replace cells, up to three actions tied to the selection, and 更多
/// last. The keyboard walks the row in this visual order; everything else
/// stays in the 更多 menu.
struct SelectionUIState {
  static let original = "original"
  static let maxFeatured = 3
  /// The result area hugs short text and truncates long text between these widths.
  static let leastText: CGFloat = 40
  static let mostText: CGFloat = 200

  struct Layout {
    let row: [SelectionUICommand]
    /// The 更多 menu: result controls that did not fit, then the session actions.
    let menu: [SelectionUICommand]
    let showsText: Bool
    /// Text area width after giving room to the cells.
    let text: CGFloat
    /// The row item that is rendered as the text area rather than as a cell.
    let textItem: SelectionUICommand?
    /// Row items before the result area. A pending result is shown in that place.
    let leading: Int

    /// Width of the 32 point cells, the text area and the trailing margin.
    var width: CGFloat { (showsText ? text : 0) + 8 + CGFloat(row.count - (textItem != nil ? 1 : 0)) * 32 }
  }

  var swatch: SelectionTools.Color? = nil
  /// Offered this session, available, in the user's order.
  var actions: [SelectionUIButton]
  /// Ids of actions tied to the selection, most useful first.
  var featured: [String] = []
  var result: SelectionUIResult = .idle
  /// The source accepts replacement, so the capsule reserves that cell.
  var editable = false
  var menu = false
  var expanded = false
  var index = 0
  var available: CGSize

  init(
    swatch: SelectionTools.Color? = nil, actions: [SelectionUIButton], featured: [String] = [],
    result: SelectionUIResult = .idle, editable: Bool = false, menu: Bool = false, expanded: Bool = false,
    index: Int = 0, available: CGSize
  ) {
    self.swatch = swatch
    self.actions = actions
    self.featured = featured
    self.result = result
    self.editable = editable
    self.menu = menu
    self.expanded = expanded
    self.index = index
    self.available = available
  }

  var text: String? {
    switch result {
    case .value(let text, _), .error(let text), .hint(let text, _): text
    default: nil
    }
  }

  /// What pressing the text area does. Nothing while a result is pending.
  var textCommand: SelectionUICommand? {
    switch result {
    case .value, .error: .expand
    case .hint(_, let command): command
    default: nil
    }
  }

  /// Cells inside the capsule. A result copies; an editable source may replace.
  var glyphs: [SelectionUICommand] {
    if case .value(_, let canReplace) = result { return canReplace ? [.copy, .replace] : [.copy] }
    return []
  }

  /// Width of the result area: the text measured at the bar's font with room for
  /// its swatch, symbol and chevron. A long value is truncated inside this width
  /// instead of widening the row without end; a short one leaves no blank space.
  var textWidth: CGFloat {
    let limit = min(Self.mostText, available.width * 0.40)
    if result == .loading { return min(96, limit) }
    guard textCommand != nil else { return 0 }
    let line = text?.split(separator: "\n", omittingEmptySubsequences: false).first
    let measured = ((line?.isEmpty == false ? String(line!) : "…") as NSString)
      .size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
    var room: CGFloat = 18
    if swatch != nil, case .value = result { room += 19 }
    if case .hint = result { room += 20 }
    if textCommand == .expand { room += 14 }
    return min(max(ceil(measured) + room, Self.leastText), max(Self.leastText, limit))
  }

  private func offered(_ id: String) -> SelectionUICommand? {
    actions.contains { $0.id == id } ? .action(id) : nil
  }

  var originalButton: SelectionUICommand? { offered(Self.original) }

  /// Contextual actions on the row, never repeating 复制原文 or the capsule.
  var featuredButtons: [SelectionUICommand] {
    var seen = Set<String>()
    if case .action(let capsule) = textCommand { seen.insert(capsule) }
    return Array(featured.compactMap { id -> SelectionUICommand? in
      guard seen.insert(id).inserted, id != Self.original else { return nil }
      return offered(id)
    }.prefix(Self.maxFeatured))
  }

  private var overflowActions: [SelectionUIButton] {
    actions.filter { $0.id != Self.original }
  }

  /// Lays out the first row for the available width. Contextual cells go to 更多
  /// first; then the text area narrows to its least width, and the result
  /// controls follow into 更多.
  private func makeLayout() -> Layout {
    let overflow = overflowActions
    var kept = featuredButtons
    var capsule: [SelectionUICommand] = []
    if case .image = result { capsule = [.expand, .copy] } else if let textCommand { capsule = [textCommand] + glyphs }
    var original = originalButton
    var dropped: [SelectionUICommand] = []
    while true {
      let item = textCommand.flatMap { capsule.contains($0) ? $0 : nil }
      let placed = capsule + kept
      let menu = overflow.filter { button in !placed.contains(.action(button.id)) }
      let showsMore = !(menu.isEmpty && dropped.isEmpty)
      let items = [original].compactMap { $0 } + capsule + kept + (showsMore ? [.more] : [])
      let cells = CGFloat(items.count - (item != nil ? 1 : 0))
      let wanted = item != nil || result == .loading ? textWidth : 0
      let text = min(wanted, max(0, available.width - 8 - cells * 32))
      // Short text needs its own width; anything longer keeps at least the least width.
      let fits = text >= min(wanted, Self.leastText) && 8 + cells * 32 + text <= available.width
      let layout = Layout(
        row: items, menu: dropped + menu.map { .action($0.id) }, showsText: wanted > 0 && fits,
        text: fits ? text : 0, textItem: fits ? item : nil, leading: original != nil ? 1 : 0)
      if fits || items.allSatisfy({ $0 == .more }) { return layout }
      if !kept.isEmpty {
        kept.removeLast()
      } else if let index = capsule.firstIndex(of: .replace) {
        dropped.insert(capsule.remove(at: index), at: 0)
      } else if let index = capsule.firstIndex(of: .copy) {
        dropped.insert(capsule.remove(at: index), at: 0)
      } else if let item {
        dropped.insert(item, at: 0)
        if let index = capsule.firstIndex(of: item) { capsule.remove(at: index) }
      } else if let last = original {
        dropped.insert(last, at: 0)
        original = nil
      } else {
        return layout
      }
    }
  }

  var layout: Layout { makeLayout() }

  /// The row in visual order, which is also the keyboard order.
  var row: [SelectionUICommand] { layout.row }
  /// Session actions waiting in the 更多 menu.
  var overflow: [SelectionUIButton] { overflowActions.filter { button in !row.contains(.action(button.id)) } }
  /// Cells drawn as 32 point buttons, in visual order.
  var rowCells: [SelectionUICommand] { row.filter { $0 != textCommand } }
  var current: [SelectionUICommand] { menu ? layout.menu : row }
  /// Everything reachable: the row followed by the 更多 menu.
  var controls: [SelectionUICommand] { row + layout.menu }

  /// Return starts on something without side effects: showing a result, or 复制原文.
  var defaultIndex: Int {
    if textCommand == .expand, let position = row.firstIndex(of: .expand) { return position }
    let safe: [SelectionUICommand] = [originalButton, row.last].compactMap { $0 }
    if let first = safe.first, let position = row.firstIndex(of: first) { return position }
    return 0
  }

  var size: CGSize {
    let layout = layout
    let detail: CGFloat = menu ? min(216, CGFloat(layout.menu.count) * 30 + 8) : expanded ? 186 : 0
    return CGSize(
      width: min(available.width, max(layout.width, menu ? 186 : expanded ? 320 : 0)),
      height: min(available.height, 36 + detail))
  }

  func frame(anchor: CGRect, visible: CGRect) -> CGRect {
    frame(anchor: anchor, visible: visible, left: nil).frame
  }

  /// The first layout centers the row on the selection. Later layouts pass the
  /// `left` they received, so 复制原文 keeps its place while the result capsule,
  /// menu or expanded text changes the width to its right. `left` is the screen
  /// position of the row's left edge.
  func frame(anchor: CGRect, visible: CGRect, left known: CGFloat?) -> (frame: CGRect, left: CGFloat) {
    let width = layout.width
    let left = known ?? min(max(visible.minX, anchor.midX - width / 2), visible.maxX - width)
    let size = size
    let x = min(max(visible.minX, left), visible.maxX - size.width)
    let above = anchor.maxY + 8
    let below = anchor.minY - 8 - size.height
    let y = above + size.height <= visible.maxY ||
      (below < visible.minY && visible.maxY - anchor.maxY >= anchor.minY - visible.minY) ? above : below
    return (
      CGRect(x: x, y: min(max(visible.minY, y), visible.maxY - size.height), width: size.width, height: size.height),
      left)
  }

  mutating func step(_ delta: Int) {
    let count = current.count
    if count > 0 { index = (index + delta + count) % count }
  }

  func label(_ item: SelectionUICommand) -> (String, String) {
    switch item {
    case .action(let id):
      let action = actions.first { $0.id == id }
      return (action?.title ?? id, action?.symbol ?? "questionmark")
    case .copy: return ("复制结果", "doc.on.doc")
    case .replace: return ("替换选中文字", "arrow.left.arrow.right")
    case .more: return ("更多操作", "ellipsis")
    case .expand: return expanded ? ("收起结果", "chevron.up") : ("展开结果", "chevron.down")
    }
  }
}
