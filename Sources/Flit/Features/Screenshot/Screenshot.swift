import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum Capture {
  @MainActor static func snapshot(_ filter: SCContentFilter, size: CGSize) async throws -> ShotImage {
    let image = try await pixels(filter, size: size)
    return try await Task.detached(priority: .userInitiated) { try ShotImage(image) }.value
  }

  @MainActor static func pixels(_ filter: SCContentFilter, size: CGSize, source: CGRect? = nil)
    async throws -> CGImage
  {
    let config = SCStreamConfiguration()
    config.width = Int(size.width.rounded())
    config.height = Int(size.height.rounded())
    config.showsCursor = false
    if let source { config.sourceRect = source }
    return try await withCheckedThrowingContinuation { continuation in
      SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
        image, error in
        if let image {
          continuation.resume(returning: image)
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
        }
      }
    }
  }
}

private final class CapturePanel: NSPanel {
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
  var cancelScroll: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if let view = contentView as? SelectionView, let active = view.controller?.reviewing {
      guard view === active else { return }
      if event.type == .keyDown && event.keyCode == 53 { active.dismissReview() }
      else { super.sendEvent(event) }
      return
    }
    if event.type == .keyDown, event.keyCode == 53, let cancelScroll {
      cancelScroll()
      return
    }
    if event.type == .keyDown, let view = contentView as? SelectionView,
      view.handle(event)
    {
      return
    }
    if let view = contentView as? SelectionView {
      switch event.type {
      case .mouseMoved: view.updateHint(at: event.locationInWindow)
      case .leftMouseDown, .leftMouseDragged, .keyDown: view.updateHint(at: nil)
      default: break
      }
    }
    super.sendEvent(event)
    if event.type == .leftMouseUp || event.type == .leftMouseDragged {
      (contentView as? SelectionView)?.refreshPointer(at: event.locationInWindow)
    }
  }
}

@MainActor
final class ScreenshotController: NSObject {
  weak var launcher: Launcher?
  weak var reviewing: SelectionView?
  // The bar gives way to a capture and to a recognized result.
  weak var selectionBar: SelectionBarController?
  var readShot: ShotOCR.Reader?
  let text = ShotTextController()
  var exports = 0
  var blocksRestart: Bool { capturing || exports > 0 || !pins.panels.isEmpty || text.visible }
  let pins: PinnedShots
  private var panels: [CapturePanel] = []
  private var previousPointer: NSCursor?
  private(set) var capturing = false
  private var targets: [ScrollTarget] = []
  private(set) var scrollTask: Task<Void, Never>?
  private var stopRequested = false
  private(set) weak var scrollPreview: SelectionView?
  typealias SourceFactory = @MainActor (NSScreen, CGRect, [ScrollTarget]) async throws -> any ScrollSource
  private let makeSource: SourceFactory
  private let reportFailure: @MainActor (String) -> Void

  init(pins: PinnedShots = PinnedShots(), makeSource: @escaping SourceFactory = {
    try await ScrollCapture(screen: $0, selection: $1, windows: $2)
  }, reportFailure: @escaping @MainActor (String) -> Void = {
    Dialog.message(Strings.scrollShot, detail: $0)
  }) {
    self.pins = pins
    self.makeSource = makeSource
    self.reportFailure = reportFailure
  }

  static func copy(_ data: Data) throws {
    let board = Board.current
    board.clearContents()
    guard board.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
    Board.ownCount = board.changeCount
    Board.history?.copiedScreenshot(data)
  }

  func openPrivacy() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    {
      NSWorkspace.shared.open(url)
    }
  }

  private func beginCapture() {
    guard !capturing else { return }
    text.dismiss()
    selectionBar?.dismiss()
    capturing = true
    pins.capturing = true
    launcher?.beginCapture()
  }

  private var onExport: (() -> Void)?

  func completeExport() {
    let success = onExport
    finish()
    success?()
  }

  // Ends the capture with a read-only result beside the region. The result keeps the
  // launcher's input protected and owns the keyboard until it closes. The region and the
  // visible frame come in screen coordinates, origin at the bottom-left, so the shared
  // placement tries the side under the region first.
  func completeExport(withText value: String, at anchor: CGRect) {
    let success = onExport
    onExport = nil
    closePanels()
    capturing = false
    pins.capturing = false
    let shown: Bool
    if let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) })
      ?? NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main
    {
      selectionBar?.dismiss()
      shown = text.show(value, at: anchor, visibleFrame: screen.visibleFrame) { [weak self] in
        self?.launcher?.endCapture()
      }
    } else {
      shown = false
    }
    if !shown { launcher?.endCapture() }
    success?()
  }

  func start(success: (() -> Void)? = nil) {
    guard !capturing else { return }
    onExport = success
    beginCapture()
    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
      Dialog.message(Strings.capture, detail: Strings.captureAccess)
      finish()
      openPrivacy()
      return
    }
    Task {
      do {
        try await Task.sleep(for: .milliseconds(180))
        targets = ScrollTarget.visible()
        let content = try await SCShareableContent.excludingDesktopWindows(
          true, onScreenWindowsOnly: true)
        for screen in NSScreen.screens {
          guard
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32,
            let display = content.displays.first(where: { $0.displayID == id })
          else { continue }
          let filter = SCContentFilter(display: display, excludingWindows: [])
          let size = screen.frame.size.applying(
            CGAffineTransform(scaleX: screen.backingScaleFactor, y: screen.backingScaleFactor))
          let image = try await Capture.snapshot(filter, size: size)
          let windows = content.windows.compactMap { item -> CGRect? in
            guard item.windowLayer == 0, item.frame.intersects(display.frame) else { return nil }
            return CGRect(
              x: item.frame.minX - display.frame.minX, y: display.frame.maxY - item.frame.maxY,
              width: item.frame.width, height: item.frame.height)
          }
          prepare(image, frame: screen.frame, windows: windows,
            usable: ShotLayout.usableArea(screen: screen.frame, visible: screen.visibleFrame,
              topInset: screen.safeAreaInsets.top))
        }
        guard !panels.isEmpty else { throw CocoaError(.fileReadUnknown) }
        present()
      } catch {
        closePanels()
        Dialog.message(Strings.shotFailed)
        finish()
      }
    }
  }

  func openImage() {
    guard !capturing else { return }
    let picker = NSOpenPanel()
    picker.allowedContentTypes = [.png]
    guard picker.runModal() == .OK, let url = picker.url, let screen = NSScreen.main else { return }
    beginCapture()
    Task {
      do {
        let image = try await Task.detached { try ShotImage.load(url) }.value
        prepare(image, frame: screen.frame, editing: true)
        present()
      } catch {
        Dialog.message(Strings.shotFailed)
        finish()
      }
    }
  }

  @discardableResult
  func prepare(_ image: ShotImage, frame: CGRect, windows: [CGRect] = [], editing: Bool = false,
    usable: CGRect? = nil)
    -> NSWindow
  {
    beginCapture()
    let panel = CapturePanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.hasShadow = false
    panel.level = .screenSaver
    panel.collectionBehavior = [
      .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    panel.acceptsMouseMovedEvents = true
    panel.title = Strings.screenshotTitle
    let view = SelectionView(image: image, size: frame.size, windows: windows, editing: editing, usable: usable)
    view.controller = self
    panel.contentView = view
    panels.append(panel)
    return panel
  }

  func present() {
    setHidden(false)
    let active = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first
    active?.makeKey()
    refreshPointer()
    NotificationCenter.default.addObserver(
      self, selector: #selector(finish),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  func choose(_ view: SelectionView) {
    for panel in panels where panel.contentView !== view {
      (panel.contentView as? SelectionView)?.reset()
    }
    view.window?.makeKey()
  }

  private func refreshPointer() {
    let point = NSEvent.mouseLocation
    guard let panel = panels.first(where: { $0.frame.contains(point) && $0.isVisible }),
      let view = panel.contentView as? SelectionView else { return }
    view.refreshPointer(at: panel.convertPoint(fromScreen: point))
  }

  private func releasePointer() {
    previousPointer?.set()
    previousPointer = nil
  }

  func setHidden(_ hidden: Bool) {
    if !hidden, previousPointer == nil { previousPointer = NSCursor.current }
    for panel in panels {
      if hidden { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }
    if hidden { releasePointer() } else { refreshPointer() }
  }

  func setScrolling(_ enabled: Bool) {
    for panel in panels { (panel.contentView as? SelectionView)?.setScrolling(enabled) }
  }

  func startScroll(_ view: SelectionView) {
    guard view.controller === self, view.scrolling, scrollTask == nil else { return }
    guard let panel = view.window as? CapturePanel, let screen = panel.screen,
      screen.frame == panel.frame else {
      closePanels()
      reportFailure(Strings.scrollTarget)
      finish()
      return
    }
    let selection = view.selection
    let frame = screen.frame
    setHidden(true)
    for item in panels { (item.contentView as? SelectionView)?.controller = nil }
    let cancel = { [weak self, weak panel] in
      guard let self, let panel, self.panels.contains(panel) else { return }
      self.finish()
    }
    panel.cancelScroll = cancel
    let controls = NSHostingView(rootView: HStack {
      Text(Strings.scrolling)
      Button(Strings.scrollStop) { [weak self, weak panel] in
        guard let self, let panel, self.panels.contains(panel) else { return }
        self.stopScrolling()
      }.help(Strings.scrollStop)
      Button(Strings.cancel, action: cancel).help(Strings.cancel)
    }.padding())
    panel.contentView = controls
    let bar = ShotLayout.toolbar(CGSize(width: 320, height: 52), selection: selection,
      bounds: CGRect(origin: .zero, size: frame.size))
    panel.setFrame(bar.offsetBy(dx: frame.minX, dy: frame.minY), display: true)
    panel.orderFrontRegardless()
    panel.makeKey()
    scrollTask = Task {
      do {
        try Task.checkCancellation()
        let capture = try await makeSource(screen, selection, targets)
        try Task.checkCancellation()
        let image = try await ScrollLoop.run(snapshot: { try await capture.snapshot() },
          scroll: {
            try Task.checkCancellation()
            guard !self.stopRequested else { return false }
            try capture.scroll()
            return true
          })
        try Task.checkCancellation()
        scrollTask = nil
        closePanels()
        let preview = prepare(image, frame: frame, editing: true)
        scrollPreview = preview.contentView as? SelectionView
        scrollPreview?.review = true
        present()
      } catch {
        guard !Task.isCancelled else { return }
        closePanels()
        let detail: String
        switch error as? ScrollFailure {
        case .permission: detail = Strings.scrollAccess
        case .dimensions: detail = Strings.scrollSize
        case .unstable: detail = Strings.scrollUnstable
        case .ambiguous: detail = Strings.scrollRepeated
        case .edges(let sides):
          let names = ScrollEdge.allCases.filter { sides.contains($0) }.map { Strings.scrollEdgeNames[$0]! }
          detail = String(format: Strings.scrollEdges, names.joined(separator: "、"))
        case .alignment: detail = Strings.scrollMismatch
        case .limit: detail = Strings.scrollLimit
        case .stationary: detail = Strings.scrollStill
        case .target: detail = Strings.scrollTarget
        case nil: detail = Strings.shotFailed
        }
        reportFailure(detail)
        finish()
      }
    }
  }

  static var activeScrollControls: CGWindowID? {
    guard let panel = NSApp.keyWindow as? CapturePanel, panel.isVisible,
      panel.cancelScroll != nil else { return nil }
    return CGWindowID(exactly: panel.windowNumber)
  }

  func stopScrolling() {
    if scrollTask != nil { stopRequested = true }
  }

  @objc func finish() {
    onExport = nil
    closePanels()
    text.dismiss()
    capturing = false
    pins.capturing = false
    launcher?.endCapture()
  }

  private func closePanels() {
    reviewing?.dismissReview()
    scrollTask?.cancel()
    scrollTask = nil
    scrollPreview = nil
    stopRequested = false
    targets = []
    NotificationCenter.default.removeObserver(
      self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
    for panel in panels {
      // Pending exports must not copy or close a subsequent session.
      (panel.contentView as? SelectionView)?.controller = nil
      panel.close()
    }
    panels.removeAll()
    releasePointer()
  }
}
