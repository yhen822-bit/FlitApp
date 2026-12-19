import AppKit

struct SelectionUIButton: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let symbol: String
}

enum SelectionUIResult: Equatable, Sendable {
  case idle, loading, image(Data), error(String), value(String, canReplace: Bool)
}

enum SelectionUICommand: Equatable, Sendable {
  case action(String), copy, replace, expand, more
}

struct SelectionUIState {
  var swatch: SelectionTools.Color?
  var actions: [SelectionUIButton]
  var result: SelectionUIResult = .idle
  var menu = false
  var expanded = false
  var index = 0
  var available: CGSize

  var text: String? {
    switch result {
    case .value(let text, _), .error(let text): text
    default: nil
    }
  }

  var controls: [SelectionUICommand] {
    var items: [SelectionUICommand] = []
    if case .image = result { items += [.expand, .copy] }
    if text != nil { items.append(.expand) }
    if case .value(_, let replace) = result {
      items.append(.copy)
      if replace { items.append(.replace) }
    }
    return items + actions.map { .action($0.id) }
  }

  var inlineWidth: CGFloat {
    switch result {
    case .idle: 0
    case .image: 0
    case .loading: min(86, available.width * 0.4)
    default: min(166, available.width * 0.40)
    }
  }

  var capacity: Int { max(1, min(8, Int((available.width - 8 - inlineWidth) / 32))) }
  var row: [SelectionUICommand] {
    let items = controls
    return items.count <= capacity ? items : Array(items.prefix(capacity - 1)) + [.more]
  }
  var overflow: [SelectionUICommand] { controls.count <= capacity ? [] : Array(controls.dropFirst(capacity - 1)) }
  var current: [SelectionUICommand] { menu ? overflow : row }

  var size: CGSize {
    let width = 8 + inlineWidth + CGFloat(row.count) * 32
    let detail: CGFloat = menu ? min(216, CGFloat(overflow.count) * 30 + 8) : expanded ? 186 : 0
    return CGSize(width: min(available.width, max(width, menu ? 186 : expanded ? 320 : 0)),
                  height: min(available.height, 36 + detail))
  }

  func frame(anchor: CGRect, visible: CGRect) -> CGRect {
    let above = anchor.maxY + 8
    let below = anchor.minY - 8 - size.height
    let y = above + size.height <= visible.maxY ||
      (below < visible.minY && visible.maxY - anchor.maxY >= anchor.minY - visible.minY) ? above : below
    return CGRect(x: min(max(visible.minX, anchor.midX - size.width / 2), visible.maxX - size.width),
                  y: min(max(visible.minY, y), visible.maxY - size.height), width: size.width, height: size.height)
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
