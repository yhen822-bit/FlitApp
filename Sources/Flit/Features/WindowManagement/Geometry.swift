import Foundation

enum WindowCommand: Int, CaseIterable, Sendable {
  case left, right, top, bottom, maximize, center, restore
  case maxHeight, maxWidth, thirdLeft, thirdMiddle, thirdRight
  case topLeft, topRight, bottomLeft, bottomRight, fullScreen, previous, next
  case sixthTL, sixthTC, sixthTR, sixthBL, sixthBC, sixthBR
  case reasonable, moveExact, resizeExact, minimizeAll
  var id: String { "window." + String(describing: self) }
  var title: String { Strings.windowCommands[rawValue].0 }
  var row: ResultRow {
    ResultRow(
      id: id, title: title, subtitle: Strings.windowCommands[rawValue].1,
      symbol: "macwindow", group: Strings.commands, windowCommand: self)
  }
}

struct ScreenArea: Sendable {
  let frame: CGRect
  let visible: CGRect

  static func flip(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
  }

  static func fromAppKit(frame: CGRect, visible: CGRect, primaryTop: CGFloat) -> Self {
    // AX clamps the lower edge one point above a bottom Dock, unlike NSWindow.setFrame.
    var usable = visible
    if visible.minY > frame.minY && visible.height > 1 {
      usable.origin.y += 1
      usable.size.height -= 1
    }
    return Self(
      frame: flip(frame, primaryTop: primaryTop), visible: flip(usable, primaryTop: primaryTop))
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
    case .maxHeight:
      return CGRect(x: original.minX, y: region.minY, width: original.width, height: region.height)
    case .maxWidth:
      return CGRect(x: region.minX, y: original.minY, width: region.width, height: original.height)
    case .thirdLeft, .thirdMiddle, .thirdRight:
      let column = CGFloat(command.rawValue - WindowCommand.thirdLeft.rawValue)
      let available = region.width - gap * 2
      guard available >= 3 else { return nil }
      let start = floor(available * column / 3)
      let end = floor(available * (column + 1) / 3)
      return CGRect(
        x: region.minX + start + column * gap, y: region.minY, width: end - start,
        height: region.height)
    case .topLeft, .topRight, .bottomLeft, .bottomRight:
      let left = command == .topLeft || command == .bottomLeft
      let top = command == .topLeft || command == .topRight
      return CGRect(
        x: left ? region.minX : region.minX + width + gap,
        y: top ? region.minY : region.minY + height + gap,
        width: left ? width : region.width - width - gap,
        height: top ? height : region.height - height - gap)
    case .sixthTL, .sixthTC, .sixthTR, .sixthBL, .sixthBC, .sixthBR:
      let index = command.rawValue - WindowCommand.sixthTL.rawValue
      let column: WindowCommand = [.thirdLeft, .thirdMiddle, .thirdRight][index % 3]
      guard let horizontal = target(column, original: original, edge: edge, gap: gap),
        let vertical = target(index < 3 ? .top : .bottom, original: original, edge: edge, gap: gap)
      else { return nil }
      return CGRect(
        x: horizontal.minX, y: vertical.minY, width: horizontal.width, height: vertical.height)
    case .reasonable:
      let width = min(1025, round(region.width * 0.6))
      let height = min(900, round(region.height * 0.6))
      return CGRect(
        x: round(region.midX - width / 2), y: round(region.midY - height / 2), width: width,
        height: height)
    case .restore, .fullScreen, .previous, .next, .moveExact, .resizeExact, .minimizeAll: return nil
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

extension ScreenArea {
  func move(_ rect: CGRect, to destination: ScreenArea, edge: CGFloat = 0) -> CGRect {
    let source = visible.insetBy(dx: edge, dy: edge)
    let target = destination.visible.insetBy(dx: edge, dy: edge)
    let scale = min(
      1, target.width / source.width, target.height / source.height,
      target.width / rect.width, target.height / rect.height)
    let width = max(1, floor(rect.width * scale))
    let height = max(1, floor(rect.height * scale))
    func fraction(_ offset: CGFloat, _ space: CGFloat) -> CGFloat {
      space > 0 ? min(1, max(0, offset / space)) : 0.5
    }
    let x = fraction(rect.minX - source.minX, source.width - rect.width)
    let y = fraction(rect.minY - source.minY, source.height - rect.height)
    return CGRect(
      x: target.minX + round(x * (target.width - width)),
      y: target.minY + round(y * (target.height - height)),
      width: width, height: height)
  }
}

struct WindowOptions: Sendable {
  var edge: CGFloat = 0
  var gap: CGFloat = 0
  var animate = false
}
