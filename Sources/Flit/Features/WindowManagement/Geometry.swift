import Foundation

enum WindowCommand: Int, CaseIterable, Sendable {
  case left, right, top, bottom, maximize, center, restore
  var id: String { "window." + String(describing: self) }
  var title: String { Strings.windowCommands[rawValue].0 }
  var row: ResultRow {
    ResultRow(
      id: id, title: title, subtitle: Strings.windowCommands[rawValue].1,
      symbol: "macwindow", group: Strings.commands)
  }
}

struct ScreenArea: Sendable {
  let frame: CGRect
  let visible: CGRect

  static func flip(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
  }

  static func best(_ screens: [Self], for rect: CGRect) -> Int? {
    func area(_ index: Int) -> CGFloat {
      let region = screens[index].frame.intersection(rect)
      return region.isNull ? 0 : region.width * region.height
    }
    return screens.indices.max { area($0) < area($1) }
  }

  func target(_ command: WindowCommand, original: CGRect, edge: CGFloat = 0, gap: CGFloat = 0)
    -> CGRect?
  {
    let region = visible.insetBy(dx: edge, dy: edge)
    guard region.width > gap, region.height > gap else { return nil }
    let width = floor((region.width - gap) / 2)
    let height = floor((region.height - gap) / 2)
    switch command {
    case .left: return CGRect(x: region.minX, y: region.minY, width: width, height: region.height)
    case .right:
      return CGRect(
        x: region.minX + width + gap, y: region.minY, width: region.width - width - gap,
        height: region.height)
    case .top: return CGRect(x: region.minX, y: region.minY, width: region.width, height: height)
    case .bottom:
      return CGRect(
        x: region.minX, y: region.minY + height + gap, width: region.width,
        height: region.height - height - gap)
    case .maximize: return region
    case .center:
      return CGRect(
        x: round(region.midX - original.width / 2), y: round(region.midY - original.height / 2),
        width: original.width, height: original.height)
    case .restore: return nil
    }
  }
}

struct UndoFrames<Key: Hashable> {
  private(set) var frames: [Key: CGRect] = [:]
  mutating func success(_ key: Key, original: CGRect, command: WindowCommand) {
    frames[key] = command == .restore ? nil : original
  }
  mutating func remove(_ key: Key) { frames.removeValue(forKey: key) }
}
