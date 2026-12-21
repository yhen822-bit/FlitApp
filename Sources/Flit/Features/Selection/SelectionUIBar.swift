import SwiftUI

struct SelectionUIBar: View {
  let state: SelectionUIState
  var request: SelectionServicesTranslation?
  var receive: @MainActor (UUID, Result<String, SelectionServicesError>) -> Void = { _, _ in }
  let perform: (SelectionUICommand) -> Void
  @Environment(\.isEnabled) private var enabled
  @State private var hovered: SelectionUICommand?

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        // Visual order is keyboard order: 复制原文, the result area, contextual cells, 更多.
        ForEach(state.row.indices, id: \.self) { i in
          let item = state.row[i]
          if item == state.layout.textItem, let text = state.text, let command = state.textCommand {
            textArea(text, command)
          } else {
            if i == state.layout.leading, state.result == .loading, state.layout.showsText {
              HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text("处理中").lineLimit(1)
              }.frame(width: state.layout.text, alignment: .leading).padding(.leading, 6)
            }
            cell(item)
          }
        }
      }.frame(height: 36)
      if state.menu {
        Divider()
        let items = state.current
        ScrollViewReader { proxy in
          ScrollView {
            VStack(spacing: 0) {
              ForEach(items.indices, id: \.self) { i in
                button(items[i], selected: i == state.index, menu: true).id(i)
              }
            }.padding(3)
          }.onChange(of: state.index) { _, index in proxy.scrollTo(index) }
        }
      } else if state.expanded, case .image(let png) = state.result, let image = NSImage(data: png)
      {
        Image(nsImage: image).interpolation(.none).resizable().scaledToFit().padding(6)
      } else if state.expanded, let text = state.text {
        Divider()
        ScrollView {
          Text(verbatim: text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
      }
    }
    .frame(width: state.size.width, height: state.size.height, alignment: .top)
    .background {
      if let request { SelectionServicesTranslationHost(request: request, receive: receive) }
    }
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).flitGlass(radius: 12, anchored: true)
  }

  private var isError: Bool {
    if case .error = state.result { return true }
    return false
  }

  private func cell(_ item: SelectionUICommand) -> some View {
    let selected = state.menu ? item == .more : state.row.firstIndex(of: item) == state.index
    return button(item, selected: selected, menu: false)
  }

  /// The result capsule's text area: a value to expand, or the label of the
  /// most useful action when no value is known yet.
  private func textArea(_ text: String, _ command: SelectionUICommand) -> some View {
    let hint = SelectionHint(command, state: state, enabled: enabled)
    let selected = state.row.firstIndex(of: command) == state.index
    return Button {
      perform(command)
    } label: {
      HStack(spacing: 4) {
        if let color = state.swatch, !isError {
          Circle().fill(
            Color(
              red: Double(color.red) / 255, green: Double(color.green) / 255,
              blue: Double(color.blue) / 255)
          ).frame(width: 15, height: 15)
        } else if case .hint = state.result {
          Image(systemName: state.label(command).1).font(.system(size: 13, weight: .medium)).frame(width: 16)
            .foregroundStyle(.secondary)
        }
        Text(verbatim: text).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(isError ? Color.red : Color.primary)
        if command == .expand {
          Image(systemName: state.label(.expand).1).font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary).padding(.leading, 2)
        }
      }.padding(.horizontal, 6).frame(width: state.layout.text, alignment: .leading)
      .background(
        selected || hovered == command
          ? Color.accentColor.opacity(selected ? 0.22 : 0.10) : Color.clear,
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(Text(verbatim: hint.title))
      .accessibilityValue(Text(verbatim: text))
      .accessibilityHint(Text(verbatim: hint.spokenHelp))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .background(SelectionHoverTarget(hint: hint, index: state.index))
      .onHover { inside in
        if inside { hovered = command } else if hovered == command { hovered = nil }
      }
  }

  private func button(_ item: SelectionUICommand, selected: Bool, menu: Bool) -> some View {
    let hint = SelectionHint(item, state: state, enabled: enabled)
    return Button {
      perform(item)
    } label: {
      HStack(spacing: 7) {
        Image(systemName: hint.symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
        if menu {
          Text(verbatim: hint.title).lineLimit(1)
          Spacer(minLength: 0)
        }
      }
      .padding(.horizontal, menu ? 8 : 0)
      .frame(width: menu ? nil : 30, height: 28)
      .background(
        selected
          ? Color.accentColor.opacity(0.22) : Color.primary.opacity(hovered == item ? 0.10 : 0),
        in: RoundedRectangle(cornerRadius: 8)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).frame(width: menu ? nil : 32, height: 30)
    .accessibilityLabel(Text(verbatim: hint.title))
    .accessibilityHint(Text(verbatim: hint.spokenHelp))
    .accessibilityAddTraits(hint.selected ? .isSelected : [])
    .background(SelectionHoverTarget(hint: hint, index: state.index))
    .onHover { inside in
      if inside { hovered = item } else if hovered == item { hovered = nil }
    }
  }
}

struct SelectionHint: Equatable {
  let title: String
  let symbol: String
  let selected: Bool
  let help: String
  let spokenHelp: String

  init(_ item: SelectionUICommand, state: SelectionUIState, enabled: Bool = true) {
    let label = state.label(item)
    title = item == .more && state.menu ? "收起更多操作" : label.0
    symbol = label.1
    let position = state.current.firstIndex(of: item)
    selected = position == state.index
    if !enabled {
      help = state.result == .loading ? "正在处理，请稍候" : "当前操作已停用"
      spokenHelp = help
    } else if position == nil {
      // Return targets the menu while it is open, even when hovering the top row.
      help = "点击执行"
      spokenHelp = help
    } else if selected {
      help = "↩ 执行"
      spokenHelp = "按回车键执行"
    } else {
      help = state.menu ? "↑↓ 选择后按 ↩" : "←→ 选择后按 ↩"
      spokenHelp = state.menu ? "用上下方向键选择，按回车键执行" : "用左右方向键选择，按回车键执行"
    }
  }
}

private struct SelectionHoverTarget: NSViewRepresentable {
  let hint: SelectionHint
  let index: Int

  func makeNSView(context: Context) -> SelectionTrackingView { SelectionTrackingView() }

  func updateNSView(_ view: SelectionTrackingView, context: Context) {
    if view.hint != hint || view.index != index {
      view.hide()
      view.hint = hint
      view.index = index
    }
  }

  static func dismantleNSView(_ view: SelectionTrackingView, coordinator: ()) {
    view.hide()
  }
}

final class SelectionTrackingView: NSView {
  var hint: SelectionHint?
  var index = 0
  private var pending: Task<Void, Never>?
  private var tip: SelectionUIPanel?

  override init(frame: NSRect) {
    super.init(frame: frame)
    // The source application remains active throughout the selection session.
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
  }

  required init?(coder: NSCoder) { return nil }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func mouseEntered(with event: NSEvent) {
    hide()
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      self?.show()
    }
  }

  override func mouseExited(with event: NSEvent) { hide() }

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
    guard let hint, let window, window.isVisible, let screen = window.screen,
      visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    else { return }
    let panel = Self.makePanel(hint, appearance: effectiveAppearance)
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

  static func makePanel(_ hint: SelectionHint, appearance: NSAppearance) -> SelectionUIPanel {
    let label = NSHostingView(rootView:
      HStack(spacing: 10) {
        Text(verbatim: hint.title).fontWeight(.medium).truncationMode(.middle)
        Text(verbatim: hint.help).foregroundStyle(.secondary).fixedSize()
      }
      .font(.callout).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 6)
      .frame(maxWidth: 360)
      .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
      .accessibilityHidden(true))
    label.appearance = appearance
    let panel = SelectionUIPanel(contentRect: CGRect(origin: .zero, size: label.fittingSize),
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
