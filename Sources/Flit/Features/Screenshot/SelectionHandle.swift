import AppKit

enum SelectionHandle: CaseIterable {
  case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

  static let minimum: CGFloat = 2

  // Work in the unflipped selection view, never in global screen coordinates.
  func anchor(in rect: CGRect) -> CGPoint {
    switch self {
    case .topLeft: CGPoint(x: rect.minX, y: rect.maxY)
    case .top: CGPoint(x: rect.midX, y: rect.maxY)
    case .topRight: CGPoint(x: rect.maxX, y: rect.maxY)
    case .right: CGPoint(x: rect.maxX, y: rect.midY)
    case .bottomRight: CGPoint(x: rect.maxX, y: rect.minY)
    case .bottom: CGPoint(x: rect.midX, y: rect.minY)
    case .bottomLeft: CGPoint(x: rect.minX, y: rect.minY)
    case .left: CGPoint(x: rect.minX, y: rect.midY)
    }
  }

  static func hit(_ point: CGPoint, in rect: CGRect) -> Self? {
    // Each edge extends farther into the mask than into the drawing area.
    // Reserve the middle half of a narrow selection for its interior.
    let dx = min(point.x - rect.minX, rect.maxX - point.x)
    let dy = min(point.y - rect.minY, rect.maxY - point.y)
    let reach: CGFloat = 10
    guard !rect.isEmpty, dx >= -reach, dy >= -reach else { return nil }
    let left = point.x < rect.midX
    let top = point.y > rect.midY
    let vertical = dx <= min(reach, rect.width / 4)
    let horizontal = dy <= min(reach, rect.height / 4)
    if vertical && horizontal {
      if top { return left ? .topLeft : .topRight }
      return left ? .bottomLeft : .bottomRight
    }
    if vertical && dx <= 5 { return left ? .left : .right }
    if horizontal && dy <= 5 { return top ? .top : .bottom }
    return nil
  }

  static func draw(in context: CGContext, selection: CGRect, bounds: CGRect, active: Self?) {
    let radius = min(4.5, selection.width / 6, selection.height / 6)
    let limits = bounds.insetBy(dx: radius, dy: radius)
    let blue = CGColor(srgbRed: 0.04, green: 0.44, blue: 0.95, alpha: 1)
    let white = CGColor(gray: 1, alpha: 1)
    context.saveGState()
    defer { context.restoreGState() }
    context.setShadow(offset: .zero, blur: 2, color: CGColor(gray: 0, alpha: 0.45))
    for handle in allCases {
      let point = handle.anchor(in: selection)
      let x = max(limits.minX, min(limits.maxX, point.x))
      let y = max(limits.minY, min(limits.maxY, point.y))
      let dot = CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
      context.setFillColor(handle == active ? white : blue)
      context.fillEllipse(in: dot)
      let ring = min(1.5, radius / 2)
      context.setFillColor(handle == active ? blue : white)
      context.fillEllipse(in: dot.insetBy(dx: ring, dy: ring))
    }
  }
}

struct SelectionResize {
  let handle: SelectionHandle
  let original: CGRect
  let press: CGPoint

  func rect(at point: CGPoint, in bounds: CGRect) -> CGRect {
    // Measure every move from the original press so an off-center grab never
    // jumps and reversing a drag after hitting a limit preserves the anchor.
    let anchor = handle.anchor(in: original)
    let minimum = SelectionHandle.minimum
    var left = original.minX, right = original.maxX
    var bottom = original.minY, top = original.maxY
    // A grab on the mask must still be able to reach the last display point.
    let dx = point.x - press.x, dy = point.y - press.y
    if anchor.x == left {
      left = dx < 0 && point.x <= bounds.minX ? bounds.minX
        : max(bounds.minX, min(left + dx, right - minimum))
    } else if anchor.x == right {
      right = dx > 0 && point.x >= bounds.maxX - 1 ? bounds.maxX
        : min(bounds.maxX, max(right + dx, left + minimum))
    }
    if anchor.y == bottom {
      bottom = dy < 0 && point.y <= bounds.minY ? bounds.minY
        : max(bounds.minY, min(bottom + dy, top - minimum))
    } else if anchor.y == top {
      top = dy > 0 && point.y >= bounds.maxY - 1 ? bounds.maxY
        : min(bounds.maxY, max(top + dy, bottom + minimum))
    }
    return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
  }
}
