import Carbon.HIToolbox
import SwiftUI

extension Strings {
  static let shotText = "识别结果"
  static let copyShotText = "拷贝文字"
  static let closeShotText = "关闭"
  static let shotTextHint = "仅在本机识别，不会自动拷贝。Esc 关闭。"
}

/// Size and placement of a read-only result, in points on one screen.
enum ShotTextLayout {
  static let width: CGFloat = 420
  static let inset: CGFloat = 14
  static let bodyLimit: CGFloat = 260
  static let fontSize: CGFloat = 13
  static let lifetime: Duration = .seconds(30)

  /// Height that shows `text` in a column `width` points wide without scrolling.
  static func bodyHeight(_ text: String, width: CGFloat) -> CGFloat {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    let attributed = NSAttributedString(
      string: text, attributes: [.font: NSFont.systemFont(ofSize: fontSize), .paragraphStyle: paragraph])
    let bounds = attributed.boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading])
    return ceil(bounds.height)
  }

  /// Height of the title row, the hint and the padding around the text at `width`.
  @MainActor
  static func chrome(width: CGFloat) -> CGFloat {
    // This view keeps the size of its content; the one on screen has a fixed frame and,
    // without a size of its own, would measure as zero.
    let host = NSHostingView(
      rootView: ShotTextContent(text: "", width: width, bodyHeight: 0, copy: {}, close: {}))
    return ceil(host.fittingSize.height)
  }

  /// The result's frame beside `anchor`, whole inside `visible`. Nil when the
  /// screen cannot hold the controls and a few lines of text.
  static func frame(text: String, chrome: CGFloat, anchor: CGRect, visible: CGRect) -> CGRect? {
    let area = visible.insetBy(dx: 8, dy: 8)
    let width = min(Self.width, area.width)
    let room = min(bodyLimit, area.height - chrome)
    guard width >= 120, room >= 44 else { return nil }
    let body = min(bodyHeight(text, width: max(1, width - 2 * inset)), room)
    return ShotLayout.toolbar(
      CGSize(width: width, height: body + chrome), selection: anchor, bounds: visible)
  }
}

/// Text recognized from a screenshot, shown read-only beside the captured area.
/// Nothing reaches the clipboard until the user copies. Escape, the close button,
/// an outside click, losing the keyboard and a timeout only dismiss it.
@MainActor
final class ShotTextController {
  // Unit tests render the result offscreen. The user's session, a smoke run and
  // an inspection show it and hand it the keyboard.
  static var live: Bool { !Preferences.unitTesting }

  let panel = ShotTextPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
    backing: .buffered, defer: false)
  private var monitors: [Any] = []
  private var expiry: Task<Void, Never>?
  private var onClose: (() -> Void)?
  private(set) var text: String?
  var visible: Bool { text != nil }

  init() {
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    panel.isMovable = false
    panel.isRestorable = false
    panel.collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
    panel.onEscape = { [weak self] in self?.dismiss() }
    panel.onCopy = { [weak self] in self?.copy() }
  }

  isolated deinit {
    monitors.forEach { NSEvent.removeMonitor($0) }
    panel.orderOut(nil)
  }

  @discardableResult
  func show(_ value: String, at anchor: CGRect, visibleFrame: CGRect, onClose: @escaping () -> Void)
    -> Bool
  {
    dismiss()
    let width = min(ShotTextLayout.width, visibleFrame.insetBy(dx: 8, dy: 8).width)
    let chrome = ShotTextLayout.chrome(width: width)
    guard let frame = ShotTextLayout.frame(text: value, chrome: chrome, anchor: anchor, visible: visibleFrame)
    else { return false }
    let host = content(value, width: frame.width, body: frame.height - chrome)
    host.frame = CGRect(origin: .zero, size: frame.size)
    panel.contentView = host
    panel.setFrame(frame, display: false)
    text = value
    self.onClose = onClose
    // Another window or application taking the keyboard ends the result.
    NotificationCenter.default.addObserver(
      self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification, object: panel)
    if Self.live {
      panel.orderFrontRegardless()
      panel.makeKey()
      monitorClicks()
      expiry = Task { [weak self] in
        do { try await Task.sleep(for: ShotTextLayout.lifetime) } catch { return }
        self?.dismiss()
      }
    }
    return true
  }

  private func content(_ value: String, width: CGFloat, body: CGFloat) -> NSHostingView<ShotTextContent> {
    let host = NSHostingView(
      rootView: ShotTextContent(
        text: value, width: width, bodyHeight: body, copy: { [weak self] in self?.copy() },
        close: { [weak self] in self?.dismiss() }))
    host.sizingOptions = []
    return host
  }

  func copy() {
    guard let text else { return }
    Board.copy(text)
    dismiss()
  }

  func dismiss() {
    guard text != nil else { return }
    text = nil
    expiry?.cancel()
    expiry = nil
    NotificationCenter.default.removeObserver(self)
    monitors.forEach { NSEvent.removeMonitor($0) }
    monitors.removeAll()
    panel.orderOut(nil)
    panel.contentView = nil
    let close = onClose
    onClose = nil
    close?()
  }

  @objc private func resignedKey() { dismiss() }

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

// Takes the keyboard without activating Flit, so Escape and ⌘C arrive here and
// nowhere else. No hot key is registered for it.
final class ShotTextPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  var onEscape: (() -> Void)?
  var onCopy: (() -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == kVK_Escape {
      onEscape?()
      return
    }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    // A selection inside the text copies itself; otherwise ⌘C copies everything.
    if super.performKeyEquivalent(with: event) { return true }
    guard event.type == .keyDown, event.keyCode == kVK_ANSI_C,
      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
    else { return false }
    onCopy?()
    return true
  }
}

struct ShotTextContent: View {
  let text: String
  let width: CGFloat
  let bodyHeight: CGFloat
  let copy: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Label(Strings.shotText, systemImage: "text.viewfinder").font(.system(size: 13, weight: .semibold))
        Spacer(minLength: 12)
        Button(Strings.copyShotText, systemImage: "doc.on.doc", action: copy)
          .buttonStyle(.borderedProminent).controlSize(.small)
          .accessibilityIdentifier("shot.text.copy")
        Button {
          close()
        } label: {
          Image(systemName: "xmark").frame(width: 18, height: 18)
        }
        .buttonStyle(.borderless).help(Strings.closeShotText)
        .accessibilityLabel(Strings.closeShotText).accessibilityIdentifier("shot.text.close")
      }
      ScrollView(.vertical) {
        Text(verbatim: text)
          .font(.system(size: ShotTextLayout.fontSize))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .fixedSize(horizontal: false, vertical: true)
      }.frame(height: bodyHeight).accessibilityIdentifier("shot.text.body")
      Text(Strings.shotTextHint).font(.caption).foregroundStyle(.secondary)
    }
    .padding(ShotTextLayout.inset)
    .frame(width: width)
    .flitGlass(radius: 16, anchored: true)
  }
}
