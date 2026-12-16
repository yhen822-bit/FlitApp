import AppKit

extension ShotLayout {
  static func usableArea(screen: CGRect, visible: CGRect, topInset: CGFloat) -> CGRect {
    var area = screen.intersection(visible)
    area.size.height = max(0, min(area.maxY, screen.maxY - topInset) - area.minY)
    return area.offsetBy(dx: -screen.minX, dy: -screen.minY)
  }

  static func modeBar(in area: CGRect, origin: CGPoint? = nil) -> CGRect {
    let margin = min(12, min(area.width, area.height) / 8)
    let limits = area.insetBy(dx: margin, dy: margin)
    let width = min(344, limits.width), height = min(60, limits.height)
    let gap = min(112, max(72, area.height * 0.12))
    let proposed = origin ?? CGPoint(x: area.midX - width / 2, y: area.maxY - gap - height)
    return CGRect(
      x: min(max(proposed.x.rounded(), limits.minX), limits.maxX - width),
      y: min(max(proposed.y.rounded(), limits.minY), limits.maxY - height),
      width: width, height: height)
  }
}

final class ShotModeBar: NSView {
  let area: CGRect
  private let buttons = [NSButton(), NSButton()]
  private var press: (point: CGPoint, origin: CGPoint, index: Int?)?
  private var dragging = false
  var select: ((Bool) -> Void)?
  var scrolling = false {
    didSet { updateButtons() }
  }

  init(area: CGRect) {
    self.area = area
    super.init(frame: ShotLayout.modeBar(in: area))
    let grip = min(34, bounds.width / 8)
    let pad = min(6, bounds.height / 8, bounds.width / 16)
    let width = (bounds.width - grip - 3 * pad) / 2
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(x: grip + pad + CGFloat(index) * (width + pad), y: pad,
        width: width, height: bounds.height - 2 * pad)
      button.isBordered = false
      button.setButtonType(.toggle)
      button.title = index == 0 ? Strings.regionShot : Strings.scrollShot
      button.target = self
      button.action = #selector(activate(_:))
      button.tag = index
      addSubview(button)
    }
    updateButtons()
  }

  required init?(coder: NSCoder) { nil }

  private func updateButtons() {
    for button in buttons {
      let selected = (button.tag == 1) == scrolling
      button.state = selected ? .on : .off
      let size = min(17, button.bounds.width / 5, button.bounds.height / 2)
      button.attributedTitle = NSAttributedString(string: button.title, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: selected ? .bold : .medium),
        .foregroundColor: NSColor.white,
      ])
    }
    needsDisplay = true
  }

  @objc private func activate(_ button: NSButton) {
    select?(button.tag == 1)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor(white: 0.105, alpha: 0.98).setFill()
    let shell = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
    shell.fill()
    NSColor.white.withAlphaComponent(0.25).setStroke()
    shell.stroke()
    NSColor(white: 0.82, alpha: 1).setFill()
    for x in [-3, 3] {
      for y in [-7, 0, 7] {
        let center = CGPoint(x: buttons[0].frame.minX / 2 + CGFloat(x), y: bounds.midY + CGFloat(y))
        NSBezierPath(ovalIn: CGRect(x: center.x - 1.75, y: center.y - 1.75, width: 3.5, height: 3.5)).fill()
      }
    }
    NSColor(srgbRed: 0.09, green: 0.37, blue: 0.86, alpha: 1).setFill()
    NSBezierPath(roundedRect: buttons[scrolling ? 1 : 0].frame, xRadius: 13, yRadius: 13).fill()
  }

  // Keep native buttons for accessibility, but own the pointer sequence from
  // mouse-down through mouse-up, even when it starts over a label.
  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) == nil ? nil : self
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func pointer(at point: CGPoint) -> NSCursor {
    if dragging { return .closedHand }
    return buttons.contains { $0.frame.contains(point) } ? .pointingHand : .openHand
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .openHand)
    for button in buttons { addCursorRect(button.frame, cursor: .pointingHand) }
  }

  private func index(at point: CGPoint) -> Int? {
    let local = convert(point, from: nil)
    return buttons.firstIndex { $0.frame.contains(local) }
  }

  override func mouseDown(with event: NSEvent) {
    let point = event.locationInWindow
    press = (point, frame.origin, index(at: point))
    dragging = false
  }

  override func mouseDragged(with event: NSEvent) {
    guard let press else { return }
    let dx = event.locationInWindow.x - press.point.x
    let dy = event.locationInWindow.y - press.point.y
    guard dragging || hypot(dx, dy) >= 5 else { return }
    dragging = true
    let origin = CGPoint(x: press.origin.x + dx, y: press.origin.y + dy)
    setFrameOrigin(ShotLayout.modeBar(in: area, origin: origin).origin)
    superview?.needsDisplay = true
    window?.invalidateCursorRects(for: self)
  }

  override func mouseUp(with event: NSEvent) {
    mouseDragged(with: event)
    defer { press = nil; dragging = false }
    guard !dragging, let index = press?.index, index == self.index(at: event.locationInWindow) else { return }
    activate(buttons[index])
  }
}
