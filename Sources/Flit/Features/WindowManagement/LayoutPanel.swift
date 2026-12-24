import AppKit
import SwiftUI

extension LayoutChoice {
  /// The key of the split an event stands for. None for any other key, and for these with the
  /// command, option or control key held: those belong to the system or to the application.
  static func press(of event: NSEvent) -> Press? {
    LayoutPanelKey.key(of: event).flatMap(Press.init)
  }
}

/// The view of the layout panel. There is no field on the page of the split: the keys are the
/// choice, and the view takes them itself.
final class LayoutPanelHost: NSHostingView<LayoutPanelContent> {
  var onKey: ((LayoutPanelKey) -> Void)?
  var onCancel: (() -> Void)?
  override var acceptsFirstResponder: Bool { true }
  // The application in front stays active; the first click on a choice counts.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  // The keys of the panel are all it answers; any other ends here, not along the responder chain.
  override func keyDown(with event: NSEvent) {
    if let key = LayoutPanelKey.key(of: event) { onKey?(key) }
  }

  override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Like the launcher, it takes the keyboard without activating Flit, so the window it is about
/// stays in front and keeps its place.
final class LayoutPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

/// Shows the layout panel, on one of its pages, and answers what was decided there, or nil when
/// it was dismissed. In the window of the launcher that asked for it, the same key window
/// carries the panel: trading two nonactivating panels can briefly route typing back to the
/// source document.
@MainActor
final class LayoutPanelController {
  private(set) var model: LayoutPanelModel?
  private var window: NSPanel?
  private var saved: (content: NSView, responder: NSView?, frame: CGRect)?
  private var continuation: CheckedContinuation<LayoutPanelResult?, Never>?
  private var observer: NSObjectProtocol?
  /// A layout deleted from the list of the panel; the panel stays open after it.
  var deleted: ((LayoutPreset) -> Void)?
  private var keys: Any?

  var showing: Bool { continuation != nil }

  /// Shows the panel on a screen and waits until a choice is confirmed or the panel is dismissed.
  func choose(_ model: LayoutPanelModel, on screen: ScreenArea, in launcher: NSPanel?) async
    -> LayoutPanelResult?
  {
    guard continuation == nil else { return nil }
    self.model = model
    let host = LayoutPanelHost(rootView: LayoutPanelContent(model: model, press: { [weak self] in self?.press($0) }))
    host.onKey = { [weak self] in self?.press($0) }
    host.onCancel = { [weak self] in self?.press(.cancel) }
    let size = host.fittingSize
    let panel: NSPanel
    if let launcher {
      saved = (launcher.contentView ?? host, launcher.initialFirstResponder, launcher.frame)
      launcher.contentView = host
      launcher.setContentSize(size)
      panel = launcher
    } else {
      let own = LayoutPanel(
        contentRect: CGRect(origin: .zero, size: size),
        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
      own.isReleasedWhenClosed = false
      own.isRestorable = false
      own.isOpaque = false
      own.backgroundColor = .clear
      own.hasShadow = true
      own.level = .floating
      own.isFloatingPanel = true
      own.hidesOnDeactivate = false
      own.animationBehavior = .none
      own.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      own.contentView = host
      panel = own
    }
    window = panel
    place(panel, size: size, on: screen)
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(host)
    // A click elsewhere, a switch of application: the panel goes, and nothing changes.
    observer = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
    ) { [weak self] _ in
      // On the main queue, which is the main actor.
      MainActor.assumeIsolated { self?.finish(nil) }
    }
    // In the field of the name, Return, Escape and the arrows are the panel's, whoever else
    // would read them first: the field's editor need not pass them on. An input method
    // assembling characters keeps its keys, and the field keeps all the others.
    keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      // Called on the main thread, which is the main actor.
      let taken: Bool = MainActor.assumeIsolated {
        guard let self, event.window === self.window, self.model?.keysInName == true,
          !(self.model?.nameAssembling?() ?? false), let key = LayoutPanelKey.key(of: event),
          [.confirm, .cancel, .up, .down].contains(key)
        else { return false }
        self.press(key)
        return true
      }
      return taken ? nil : event
    }
    return await withCheckedContinuation { continuation = $0 }
  }

  /// Centered across the usable width of a screen, a little above its middle.
  static func origin(size: CGSize, in visible: CGRect) -> CGPoint {
    let x = visible.minX + ((visible.width - size.width) / 2).rounded(.down)
    let y = visible.minY + ((visible.height - size.height) * 0.4).rounded(.down)
    return CGPoint(
      x: min(max(visible.minX, x), visible.maxX - size.width),
      y: min(max(visible.minY, y), visible.maxY - size.height))
  }

  private func place(_ panel: NSPanel, size: CGSize, on screen: ScreenArea) {
    guard let top = NSScreen.screens.first?.frame.maxY else { return }
    panel.setFrameOrigin(
      Self.origin(size: size, in: ScreenArea.flip(screen.visible, primaryTop: top)))
  }

  func press(_ key: LayoutPanelKey) {
    guard let model, continuation != nil else { return }
    switch model.press(key) {
    case .stay: break
    case .done(let result): finish(result)
    case .deleted(let preset): deleted?(preset)
    case .cancel: finish(nil)
    }
  }

  /// Closes the panel, giving the launcher its window back as it was, and answers the caller.
  func finish(_ result: LayoutPanelResult?) {
    guard let continuation else { return }
    self.continuation = nil
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    if let keys { NSEvent.removeMonitor(keys) }
    keys = nil
    model?.readName = nil
    model?.nameAssembling = nil
    model = nil
    if let window {
      window.orderOut(nil)
      if let saved {
        window.contentView = saved.content
        window.initialFirstResponder = saved.responder
        window.setFrame(saved.frame, display: false)
      }
    }
    window = nil
    saved = nil
    continuation.resume(returning: result)
  }
}
