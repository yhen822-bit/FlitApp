import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

enum Capture {
  @MainActor static func snapshot(_ filter: SCContentFilter, size: CGSize) async throws -> ShotImage
  {
    let config = SCStreamConfiguration()
    config.width = Int(size.width.rounded())
    config.height = Int(size.height.rounded())
    config.showsCursor = false
    let image: CGImage = try await withCheckedThrowingContinuation { continuation in
      SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
        image, error in
        if let image {
          continuation.resume(returning: image)
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
        }
      }
    }
    return try await Task.detached(priority: .userInitiated) { try ShotImage(image) }.value
  }
}

private final class CapturePanel: NSPanel {
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, let view = contentView as? SelectionView,
      view.handle(event)
    {
      return
    }
    super.sendEvent(event)
  }
}

@MainActor
final class ScreenshotController: NSObject {
  private var panels: [CapturePanel] = []
  var capturing: Bool { selecting || !panels.isEmpty }
  private var selecting = false

  static func copy(_ data: Data) throws {
    let board = Board.current
    board.clearContents()
    guard board.setData(data, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
    Board.ownCount = board.changeCount
  }

  func openPrivacy() {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    {
      NSWorkspace.shared.open(url)
    }
  }

  func start() {
    guard !selecting, panels.isEmpty else { return }
    guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
      Dialog.message(Strings.capture, detail: Strings.captureAccess)
      openPrivacy()
      return
    }
    selecting = true
    Task {
      defer { selecting = false }
      do {
        try await Task.sleep(for: .milliseconds(180))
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
          prepare(image, frame: screen.frame, windows: windows)
        }
        guard !panels.isEmpty else { throw CocoaError(.fileReadUnknown) }
        present()
      } catch {
        finish()
        Dialog.message(Strings.shotFailed)
      }
    }
  }

  func openImage() {
    guard !selecting, panels.isEmpty else { return }
    let picker = NSOpenPanel()
    picker.allowedContentTypes = [.png]
    guard picker.runModal() == .OK, let url = picker.url, let screen = NSScreen.main else { return }
    selecting = true
    Task {
      defer { selecting = false }
      do {
        let image = try await Task.detached { try ShotImage.load(url) }.value
        prepare(image, frame: screen.frame, editing: true)
        present()
      } catch { Dialog.message(Strings.shotFailed) }
    }
  }

  @discardableResult
  func prepare(_ image: ShotImage, frame: CGRect, windows: [CGRect] = [], editing: Bool = false)
    -> NSWindow
  {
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
    let view = SelectionView(image: image, size: frame.size, windows: windows, editing: editing)
    view.controller = self
    panel.contentView = view
    panels.append(panel)
    return panel
  }

  func present() {
    for panel in panels { panel.orderFrontRegardless() }
    let active = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first
    active?.makeKey()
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

  func setHidden(_ hidden: Bool) {
    for panel in panels {
      if hidden { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
    }
  }

  @objc func finish() {
    NotificationCenter.default.removeObserver(
      self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
    for panel in panels {
      // Pending exports must not copy or close a subsequent session.
      (panel.contentView as? SelectionView)?.controller = nil
      panel.close()
    }
    panels.removeAll()
  }
}
