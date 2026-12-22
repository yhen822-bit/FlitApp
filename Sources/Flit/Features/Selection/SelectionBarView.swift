import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Sizes and placement of the bar, in points on one screen.
enum SelectionBarLayout {
  static let height: CGFloat = 36
  static let cell: CGFloat = 30
  static let inset: CGFloat = 3
  static let radius: CGFloat = 12
  static let row: CGFloat = 28
  static let mostText: CGFloat = 200
  static let inputWidth: CGFloat = 340
  static let inputHeight: CGFloat = 80
  static let fontSize: CGFloat = 13

  /// Width of a result capsule: room for its symbol, the text at the bar's font
  /// and the padding, between fixed limits.
  @MainActor static func capsule(_ text: String) -> CGFloat {
    min(mostText, max(64, ceil(measure(text).width) + 52))
  }

  @MainActor static func measure(_ text: String, size: CGFloat = fontSize) -> CGSize {
    (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)])
  }

  @MainActor static func size(_ content: SelectionBarController.Content) -> CGSize {
    switch content {
    case .bar(let model):
      // Copy, the content cells and More.
      let width = 2 * inset + 2 * cell + model.slots.reduce(CGFloat(0)) { $0 + capsule($1.title) }
      guard model.more else { return CGSize(width: width, height: height) }
      // Each menu row and the paste entry add one line under the bar.
      return CGSize(
        width: max(width, 224), height: height + CGFloat(model.menu.count + 1) * Self.row + 8)
    case .hint(let hint):
      var buttons: CGFloat = 0
      switch hint {
      case .permission: buttons = ceil(measure(Strings.selectionOpenSettings, size: 12).width) + 38
      case .nothing, .unsupported, .unverified:
        buttons = ceil(measure(Strings.selectionPaste, size: 12).width) + 38
      case .reading: buttons = 22
      }
      return CGSize(
        width: min(440, 2 * inset + 20 + 12 + 20 + 8 + ceil(measure(hint.text).width) + 10 + buttons + 10),
        height: height)
    case .input:
      return CGSize(width: inputWidth, height: inputHeight)
    }
  }

  /// Above a selection, centered on it, or below it when the top has no room.
  /// Around a point, the bar sits to its upper right. `keep` pins the origin.
  static func frame(
    size: CGSize, anchor: CGRect, bounds: CGRect?, visible: CGRect, keep: CGPoint?
  ) -> CGRect {
    let area = visible.insetBy(dx: 6, dy: 6)
    func clamp(_ origin: CGPoint) -> CGRect {
      CGRect(
        x: min(max(area.minX, origin.x), area.maxX - size.width),
        y: min(max(area.minY, origin.y), area.maxY - size.height),
        width: size.width, height: size.height)
    }
    if let keep { return clamp(keep) }
    if let bounds, bounds.width > 0, bounds.height > 0, bounds.maxX.isFinite, bounds.maxY.isFinite {
      let above = bounds.maxY + 8
      let below = bounds.minY - 8 - size.height
      let fitsAbove = above + size.height <= area.maxY
        || (below < area.minY && area.maxY - bounds.maxY >= bounds.minY - area.minY)
      return clamp(CGPoint(x: bounds.midX - size.width / 2, y: fitsAbove ? above : below))
    }
    return clamp(CGPoint(x: anchor.minX + 12, y: anchor.minY + 12))
  }
}

// Takes the keyboard only for the temporary input, without activating Flit, so
// Escape arrives here and nowhere else. No hot key is registered for it.
final class SelectionBarPanel: NSPanel {
  var acceptsKey = false
  override var canBecomeKey: Bool { acceptsKey }
  override var canBecomeMain: Bool { false }
  var onEscape: (() -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == kVK_Escape {
      onEscape?()
      return
    }
    super.sendEvent(event)
  }
}

final class SelectionBarHost: NSHostingView<SelectionBarContent> {
  // The source application stays active; the first click on a cell counts.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Copy fixed at the left, up to two cells that depend on the text, More at the right.
struct SelectionBarContent: View {
  let content: SelectionBarController.Content
  let copy: () -> Void
  let run: (SelectionBarModel.Item) -> Void
  let more: () -> Void
  let input: () -> Void
  let settings: () -> Void
  let paste: () -> Void
  let changed: (String) -> Void

  @State private var hovered: String?
  // The temporary input lives here so that typing keeps the same field editor.
  @State private var value: String

  init(
    content: SelectionBarController.Content, copy: @escaping () -> Void,
    run: @escaping (SelectionBarModel.Item) -> Void, more: @escaping () -> Void,
    input: @escaping () -> Void, settings: @escaping () -> Void, paste: @escaping () -> Void,
    changed: @escaping (String) -> Void
  ) {
    self.content = content
    self.copy = copy
    self.run = run
    self.more = more
    self.input = input
    self.settings = settings
    self.paste = paste
    self.changed = changed
    // A preview starts with text in the field; a new session starts empty.
    if case .input(let text, _) = content { _value = State(initialValue: text) } else {
      _value = State(initialValue: "")
    }
  }

  var body: some View {
    Group {
      switch content {
      case .bar(let model):
        VStack(spacing: 0) {
          row(model.slots, expanded: model.more, enabled: true)
          if model.more { menu(model.menu) }
        }
      case .hint(let hint):
        hintView(hint)
      case .input:
        VStack(spacing: 0) {
          fieldRow
          row(value.isEmpty ? [] : SelectionBarModel.make(text: value).slots, expanded: false, enabled: !value.isEmpty)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .clipShape(RoundedRectangle(cornerRadius: SelectionBarLayout.radius, style: .continuous))
    .flitGlass(radius: SelectionBarLayout.radius, anchored: true)
  }

  private func row(_ slots: [SelectionBarModel.Item], expanded: Bool, enabled: Bool) -> some View {
    HStack(spacing: 2) {
      cell("doc.on.doc", Strings.selectionCopy, "selection.copy", disabled: !enabled, action: copy)
      ForEach(slots) { item in
        Button { run(item) } label: {
          HStack(spacing: 5) {
            if let color = item.color {
              Circle()
                .fill(Color(red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255))
                .frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
            } else {
              Image(systemName: item.symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            }
            Text(verbatim: item.title).font(.system(size: SelectionBarLayout.fontSize))
              .lineLimit(1).truncationMode(.middle)
          }
          .padding(.horizontal, 9).frame(height: SelectionBarLayout.row)
          .background(
            .primary.opacity(hovered == item.id ? 0.13 : 0.07), in: RoundedRectangle(cornerRadius: 8))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: SelectionBarLayout.capsule(item.title), height: SelectionBarLayout.cell)
        .disabled(!enabled)
        .accessibilityLabel(Text(verbatim: item.hint))
        .accessibilityIdentifier("selection.slot." + item.id)
        .hoverTip(item.hint, id: item.id, hovered: $hovered)
      }
      cell(expanded ? "chevron.up" : "ellipsis", Strings.selectionMore, "selection.more", disabled: false, action: more)
    }
    .padding(SelectionBarLayout.inset)
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: SelectionBarLayout.height)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func cell(
    _ symbol: String, _ title: String, _ id: String, disabled: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 14, weight: .medium))
        .frame(width: SelectionBarLayout.row, height: SelectionBarLayout.row)
        .background(
          .primary.opacity(hovered == id ? 0.13 : 0), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).frame(width: SelectionBarLayout.cell, height: SelectionBarLayout.cell)
    .disabled(disabled)
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityHint(Text(verbatim: Strings.selectionCopyHint))
    .accessibilityIdentifier(id)
    .hoverTip(title, id: id, hovered: $hovered)
  }

  private func menu(_ items: [SelectionBarModel.Item]) -> some View {
    VStack(spacing: 0) {
      Divider()
      ForEach(items) { item in
        menuItem(item.symbol, item.title, item.hint, "selection.menu." + item.id) { run(item) }
      }
      menuItem("doc.on.clipboard", Strings.selectionPaste, Strings.selectionPasteHint, "selection.menu.paste", action: input)
    }
    .padding(.horizontal, SelectionBarLayout.inset).padding(.vertical, 4)
    .frame(maxWidth: .infinity)
  }

  private func menuItem(
    _ symbol: String, _ title: String, _ tip: String, _ id: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: symbol).font(.system(size: 12, weight: .medium))
          .foregroundStyle(.secondary).frame(width: 18)
        Text(verbatim: title).font(.system(size: SelectionBarLayout.fontSize))
          .lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 10)
        Image(systemName: "doc.on.doc").font(.system(size: 10)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 8).frame(height: SelectionBarLayout.row)
      .background(
        .primary.opacity(hovered == id ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 7))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(verbatim: tip))
    .accessibilityIdentifier(id)
    .hoverTip(tip, id: id, hovered: $hovered)
  }

  private func hintView(_ hint: SelectionHint) -> some View {
    HStack(spacing: 8) {
      if hint == .reading {
        ProgressView().controlSize(.small).frame(width: 20)
      } else {
        Image(systemName: hint.symbol).font(.system(size: 14, weight: .medium))
          .foregroundStyle(.secondary).frame(width: 20)
      }
      Text(verbatim: hint.text).font(.system(size: SelectionBarLayout.fontSize)).lineLimit(1)
      Spacer(minLength: 4)
      switch hint {
      case .permission:
        small(Strings.selectionOpenSettings, "selection.settings", action: settings)
      case .nothing, .unsupported, .unverified:
        small(Strings.selectionPaste, "selection.paste.open", action: input)
      case .reading:
        EmptyView()
      }
    }
    .padding(.horizontal, 10)
    .frame(height: SelectionBarLayout.height)
    .accessibilityElement(children: .contain).accessibilityIdentifier("selection.hint")
  }

  private func small(_ title: String, _ id: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action).buttonStyle(.bordered).controlSize(.small)
      .font(.system(size: 12)).fixedSize().accessibilityIdentifier(id)
  }

  private var fieldRow: some View {
    HStack(spacing: 6) {
      SelectionField(text: $value)
      Button(Strings.selectionPasteButton, action: paste).buttonStyle(.bordered).controlSize(.small)
        .accessibilityIdentifier("selection.paste.button")
    }
    .padding(.horizontal, 8).padding(.top, 7).padding(.bottom, 3)
    .frame(height: SelectionBarLayout.height + 6)
    .onChange(of: value) { _, new in changed(new) }
  }
}

/// A single-line field that takes the keyboard as soon as it is on screen.
private struct SelectionField: NSViewRepresentable {
  @Binding var text: String

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField()
    field.placeholderString = Strings.selectionInputPlaceholder
    field.font = .systemFont(ofSize: SelectionBarLayout.fontSize)
    field.bezelStyle = .roundedBezel
    field.focusRingType = .none
    field.lineBreakMode = .byTruncatingTail
    field.usesSingleLineMode = true
    field.delegate = context.coordinator
    field.setAccessibilityIdentifier("selection.input")
    // The view is in a window only after the hosting view is placed.
    DispatchQueue.main.async { [weak field] in
      guard let field, let window = field.window, window.isVisible else { return }
      window.makeFirstResponder(field)
    }
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.text = $text
    if field.stringValue != text { field.stringValue = text }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var text: Binding<String>
    init(text: Binding<String>) { self.text = text }
    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      text.wrappedValue = field.stringValue
    }
    // The field handles ⌘V and composition itself; nothing here reads the pasteboard.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      false
    }
  }
}

private struct HoverTip: ViewModifier {
  let text: String
  let id: String
  @Binding var hovered: String?

  func body(content: Content) -> some View {
    content.background(TipTarget(text: text, id: id, hovered: $hovered))
  }
}

extension View {
  /// The name of a cell while the pointer rests on it. A panel of its own keeps
  /// its brightness over windows of either appearance, and the source keeps the focus.
  func hoverTip(_ text: String, id: String, hovered: Binding<String?>) -> some View {
    modifier(HoverTip(text: text, id: id, hovered: hovered))
  }
}

private struct TipTarget: NSViewRepresentable {
  let text: String
  let id: String
  @Binding var hovered: String?

  func makeNSView(context: Context) -> TipView { TipView() }

  func updateNSView(_ view: TipView, context: Context) {
    view.text = text
    let binding = self.$hovered
    view.onHover = { inside in
      binding.wrappedValue = inside ? id : (binding.wrappedValue == id ? nil : binding.wrappedValue)
    }
  }

  static func dismantleNSView(_ view: TipView, coordinator: ()) { view.hide() }
}

final class TipView: NSView {
  var text = "" {
    didSet { if text != oldValue { hide() } }
  }
  var onHover: ((Bool) -> Void)?
  private var pending: Task<Void, Never>?
  private var tip: SelectionBarPanel?

  override init(frame: NSRect) {
    super.init(frame: frame)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
  }

  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func mouseEntered(with event: NSEvent) {
    onHover?(true)
    hide()
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      self?.show()
    }
  }

  override func mouseExited(with event: NSEvent) {
    onHover?(false)
    hide()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    hide()
    super.viewWillMove(toWindow: newWindow)
  }

  func hide() {
    pending?.cancel()
    pending = nil
    if let tip {
      tip.parent?.removeChildWindow(tip)
      tip.orderOut(nil)
    }
    tip = nil
  }

  private func show() {
    guard !text.isEmpty, let window, window.isVisible, let screen = window.screen,
      visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    else { return }
    let panel = Self.makePanel(text, appearance: effectiveAppearance)
    let target = window.convertToScreen(convert(visibleRect, to: nil))
    let bounds = screen.visibleFrame
    let size = panel.frame.size
    let x = min(max(bounds.minX, target.midX - size.width / 2), bounds.maxX - size.width)
    let above = window.frame.maxY + 6
    let y = above + size.height <= bounds.maxY ? above : window.frame.minY - size.height - 6
    panel.setFrameOrigin(NSPoint(x: x, y: max(bounds.minY, y)))
    tip = panel
    window.addChildWindow(panel, ordered: .above)
    panel.orderFrontRegardless()
  }

  static func makePanel(_ text: String, appearance: NSAppearance) -> SelectionBarPanel {
    let label = NSHostingView(
      rootView: Text(verbatim: text).font(.callout).lineLimit(1).padding(.horizontal, 10)
        .padding(.vertical, 6).fixedSize()
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true))
    label.appearance = appearance
    let panel = SelectionBarPanel(
      contentRect: CGRect(origin: .zero, size: label.fittingSize),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.contentView = label
    return panel
  }
}
