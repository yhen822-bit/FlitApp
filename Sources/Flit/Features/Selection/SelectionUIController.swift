import Carbon.HIToolbox
import SwiftUI

final class SelectionUIPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

private final class SelectionUIHost: NSHostingView<SelectionUIBar> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class SelectionToolbarController {
  private let panel = SelectionUIPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: true)
  private var monitors: [Any] = []
  private var anchor = CGRect.zero
  private var visible = CGRect.zero
  var request: SelectionServicesTranslation? { didSet { render() } }
  var receive: @MainActor (UUID, Result<String, SelectionServicesError>) -> Void = { _, _ in }
  private(set) var state: SelectionUIState?
  private var callback: ((SelectionUICommand) -> Void)?
  private(set) var session: UUID?
  var onDismiss: (() -> Void)?

  init() {
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    panel.isMovable = false
    panel.isRestorable = false
    panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
  }

  isolated deinit {
    monitors.forEach { NSEvent.removeMonitor($0) }
    panel.orderOut(nil)
  }

  // Anchor and visible frame use AppKit global screen coordinates in points.
  @discardableResult
  func show(
    anchor: CGRect, visibleFrame: CGRect, actions: [SelectionUIButton],
    swatch: SelectionTools.Color? = nil, result: SelectionUIResult = .idle,
    perform: @escaping (SelectionUICommand) -> Void
  ) -> UUID? {
    dismiss()
    guard visibleFrame.width >= 80, visibleFrame.height >= 36,
      !actions.isEmpty || result != .idle
    else { return nil }
    self.anchor = anchor
    visible = visibleFrame
    callback = perform
    session = UUID()
    state = SelectionUIState(
      swatch: swatch, actions: actions, result: result, available: visibleFrame.size)
    expandLongResult()
    render()
    if Preferences.testSuite == nil {
      panel.orderFrontRegardless()
      monitorClicks()
    }
    return session
  }

  func update(_ result: SelectionUIResult, session token: UUID) {
    guard token == session, let state else { return }
    if result == .idle && state.actions.isEmpty {
      dismiss()
      return
    }
    self.state = SelectionUIState(
      swatch: state.swatch, actions: state.actions, result: result, available: visible.size)
    expandLongResult()
    render()
  }

  private func expandLongResult() {
    if case .image = state?.result { state?.expanded = true }
    if let text = state?.text, text.contains("\n") || text.count > 24 { state?.expanded = true }
  }

  func dismiss() {
    guard session != nil else { return }
    session = nil
    monitors.forEach { NSEvent.removeMonitor($0) }
    monitors.removeAll()
    panel.orderOut(nil)
    panel.contentView = nil
    state = nil
    request = nil
    callback = nil
    onDismiss?()
  }

  // Forward unmodified keys from the owner's event router. Never make the panel key.
  func handleKey(_ code: UInt16) -> Bool {
    guard var state else { return false }
    switch Int(code) {
    case kVK_Escape:
      dismiss()
      return true
    case kVK_LeftArrow, kVK_UpArrow: state.step(-1)
    case kVK_RightArrow, kVK_DownArrow: state.step(1)
    case kVK_Return, kVK_ANSI_KeypadEnter:
      guard state.current.indices.contains(state.index) else { return false }
      perform(state.current[state.index])
      return true
    default: return false
    }
    self.state = state
    render()
    return true
  }

  private func perform(_ command: SelectionUICommand) {
    guard var state else { return }
    switch command {
    case .more:
      state.menu.toggle()
      state.index = state.menu ? 0 : state.row.count - 1
    case .expand:
      state.menu = false
      state.expanded.toggle()
      state.index = 0
    default:
      if state.menu {
        state.menu = false
        state.index = 0
        self.state = state
        render()
      }
      callback?(command)
      return
    }
    self.state = state
    render()
  }

  private func render() {
    guard let state else { return }
    let view = SelectionUIBar(state: state, request: request, receive: receive) { [weak self] in
      self?.perform($0)
    }
    if let host = panel.contentView as? SelectionUIHost {
      host.rootView = view
    } else {
      let host = SelectionUIHost(rootView: view)
      host.sizingOptions = []
      panel.contentView = host
    }
    panel.setFrame(state.frame(anchor: anchor, visible: visible), display: true)
  }

  private func monitorClicks() {
    let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: mask,
      handler: { [weak self] event in
        if let self, event.window !== self.panel { self.dismiss() }
        return event
      })
    {
      monitors.append(local)
    }
    if let global = NSEvent.addGlobalMonitorForEvents(
      matching: mask,
      handler: { [weak self] _ in
        self?.dismiss()
      })
    {
      monitors.append(global)
    }
  }
}
