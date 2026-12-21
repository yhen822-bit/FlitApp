import AppKit

extension Strings {
  static let pinShot = "钉在桌面"
}

enum PinLayout {
  static func fit(_ rect: CGRect, in area: CGRect) -> CGRect {
    let ratio = min(1, area.width / rect.width, area.height / rect.height)
    // Set integral window edges explicitly so AppKit does not expand both
    // sides independently when the preview has fractional point dimensions.
    let width = max(1, (rect.width * ratio).rounded())
    let height = max(1, (rect.height * ratio).rounded())
    return CGRect(
      x: min(max(area.minX, (rect.midX - width / 2).rounded()), area.maxX - width),
      y: min(max(area.minY, (rect.midY - height / 2).rounded()), area.maxY - height),
      width: width, height: height)
  }
}

@MainActor
final class PinnedShots: NSObject {
  private(set) var panels: [PinPanel] = []
  private let areas: () -> [CGRect]
  var capturing = false
  var onCompare: ((CGImage, CGImage) -> Void)?
  let recovery = PinRecovery()

  init(areas: @escaping () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) }) {
    self.areas = areas
    super.init()
    NotificationCenter.default.addObserver(self, selector: #selector(refit),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  func place(_ rect: CGRect, near point: CGPoint) -> CGRect {
    let screens = areas().filter { !$0.isEmpty }
    func distance(_ area: CGRect) -> CGFloat {
      hypot(max(0, area.minX - point.x, point.x - area.maxX),
        max(0, area.minY - point.y, point.y - area.maxY))
    }
    guard let area = screens.min(by: { distance($0) < distance($1) }) else { return rect }
    return PinLayout.fit(rect, in: area)
  }

  @objc private func refit() {
    for panel in panels {
      let rect = panel.frame
      panel.setFrame(place(rect, near: CGPoint(x: rect.midX, y: rect.midY)), display: true)
    }
  }

  func show(_ image: CGImage, at rect: CGRect) {
    let frame = place(rect, near: CGPoint(x: rect.midX, y: rect.midY))
    let panel = PinPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.owner = self
    panel.originalSize = rect.size
    panel.isReleasedWhenClosed = false
    panel.isRestorable = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.contentView = PinView(image: image, size: frame.size)
    panels.append(panel)
    panel.orderFrontRegardless()
  }

  fileprivate func remove(_ panel: PinPanel) {
    panels.removeAll { $0 === panel }
  }
}

final class PinPanel: NSPanel {
  weak var owner: PinnedShots?
  var originalSize: CGSize = .zero
  var pendingZoom: CGFloat = 0
  var recoveryTask: Task<Void, Never>?
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
  override func sendEvent(_ event: NSEvent) {
    guard !ignoresMouseEvents, owner?.capturing != true else { return }
    // A nonactivating panel can consume the first click before it reaches
    // its sole content view. Keep the entire left-button gesture together.
    if let view = contentView as? PinView {
      switch event.type {
      case .leftMouseDown: view.mouseDown(with: event); return
      case .leftMouseDragged: view.mouseDragged(with: event); return
      case .leftMouseUp: view.mouseUp(with: event); return
      default: break
      }
    }
    super.sendEvent(event)
  }
  override func close() {
    restoreInteraction()
    owner?.remove(self)
    contentView = nil
    super.close()
  }
}

final class PinView: NSView {
  let image: CGImage
  private var press: (point: CGPoint, frame: CGRect)?
  private var dragging = false
  private var lastWasDrag = false

  init(image: CGImage, size: CGSize) {
    self.image = image
    super.init(frame: CGRect(origin: .zero, size: size))
  }
  required init?(coder: NSCoder) { nil }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  var imageRect: CGRect {
    let size = CGSize(width: image.width, height: image.height)
    let scale = min(bounds.width / size.width, bounds.height / size.height)
    let width = size.width * scale, height = size.height * scale
    return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
      width: width, height: height)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSGraphicsContext.current?.cgContext.draw(image, in: imageRect)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard press == nil else { return nil }
    return (window as? PinPanel)?.controls()
  }

  override func scrollWheel(with event: NSEvent) {
    guard press == nil, event.momentumPhase.isEmpty, let panel = window as? PinPanel else { return }
    panel.zoom(at: panel.convertPoint(toScreen: event.locationInWindow),
      delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas)
  }

  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    window.orderFrontRegardless()
    press = (window.convertPoint(toScreen: event.locationInWindow), window.frame)
    dragging = false
  }

  override func mouseDragged(with event: NSEvent) {
    guard let press, let panel = window as? PinPanel, let owner = panel.owner else { return }
    let point = panel.convertPoint(toScreen: event.locationInWindow)
    let dx = point.x - press.point.x, dy = point.y - press.point.y
    guard dragging || hypot(dx, dy) >= 4 else { return }
    dragging = true
    panel.setFrame(owner.place(press.frame.offsetBy(dx: dx, dy: dy), near: point), display: true)
  }

  override func mouseUp(with event: NSEvent) {
    guard press != nil else { return }
    mouseDragged(with: event)
    press = nil
    if event.clickCount == 2 && !dragging && !lastWasDrag { window?.close() }
    lastWasDrag = dragging
  }
}
