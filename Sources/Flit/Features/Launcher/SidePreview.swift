import AppKit

private final class PreviewPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

// Serialize large decodes separately from storage and drop superseded requests before decoding.
private actor PreviewDecoder {
  func load(_ id: String, from store: Storage) async throws -> CGImage {
    try Task.checkCancellation()
    guard let data = try await store.payload(id).imageData else { throw HistoryError.removed }
    try Task.checkCancellation()
    return try Media.decode(data, maxSize: 640)
  }
}

@MainActor
final class SidePreview {
  static func frame(beside list: CGRect, in area: CGRect) -> CGRect? {
    let y = max(area.minY, min(list.maxY, area.maxY) - 240)
    for x in [list.maxX + 12, list.minX - 332] {
      let rect = CGRect(x: x, y: y, width: 320, height: 240)
      if area.contains(rect) { return rect }
    }
    return nil
  }

  private static let coalescingDelay = Duration.milliseconds(30)
  private let window: NSPanel
  private let image = NSImageView()
  private let decoder = PreviewDecoder()
  private weak var parent: NSWindow?
  private var store: Storage?
  private var selected: String?
  private var hovered: String?
  private var blocked: CGPoint?
  private var delay: Task<Void, Never>?
  private var loading: Task<Void, Never>?
  private var requested: String?
  var displayed: String? { parent != nil && image.image != nil ? requested : nil }

  init(window: NSPanel = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: true)) {
    self.window = window
    window.ignoresMouseEvents = true
    window.sharingType = .none
    window.animationBehavior = .none
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.level = .floating
    window.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
    let background = NSBox()
    background.boxType = .custom
    background.fillColor = .windowBackgroundColor
    background.borderColor = .separatorColor
    background.borderWidth = 1
    background.cornerRadius = 16
    background.contentViewMargins = NSSize(width: 10, height: 10)
    image.imageScaling = .scaleProportionallyUpOrDown
    background.contentView = image
    window.contentView = background
  }

  func clear(whileFiltering: Bool = false) {
    delay?.cancel()
    hovered = nil
    if whileFiltering, requested != nil, requested == selected {
      // Keep only the current selection's in-flight or decoded image, never a hover.
      detach()
    } else {
      show(nil)
      selected = nil
    }
    parent = nil
    store = nil
  }

  func select(_ id: String?, parent: NSWindow, frame: CGRect, store: Storage) {
    delay?.cancel()
    hovered = nil
    blocked = NSEvent.mouseLocation
    selected = id
    self.parent = parent
    self.store = store
    window.appearance = parent.appearance
    window.setFrame(frame, display: true)
    show(id)
  }

  func hover(_ id: String, inside: Bool, at point: CGPoint) {
    guard parent != nil else { return }
    if inside {
      guard point != blocked, hovered != id else { return }
      blocked = nil
      delay?.cancel()
      hovered = id
      delay = Task {
        // Keep the current image until the hover and coalescing periods both expire.
        try? await Task.sleep(for: .milliseconds(250) + Self.coalescingDelay)
        guard !Task.isCancelled else { return }
        show(id, coalesce: false)
      }
    } else if hovered == id {
      delay?.cancel()
      hovered = nil
      if requested != selected { show(selected) }
    }
  }

  private func detach() {
    window.parent?.removeChildWindow(window)
    window.orderOut(nil)
  }

  private func present() {
    guard let parent, parent.isKeyWindow, image.image != nil, window.parent == nil else { return }
    parent.addChildWindow(window, ordered: .above)
    window.orderFront(nil)
  }

  private func show(_ id: String?, coalesce: Bool = true) {
    guard requested != id else { return present() }
    loading?.cancel()
    requested = id
    detach()
    image.image = nil
    guard let id, let store else { return }
    loading = Task {
      if coalesce { try? await Task.sleep(for: Self.coalescingDelay) }
      let cg = try? await decoder.load(id, from: store)
      guard !Task.isCancelled else { return }
      guard let cg else { requested = nil; return }
      image.image = NSImage(cgImage: cg, size: .zero)
      present()
    }
  }
}
