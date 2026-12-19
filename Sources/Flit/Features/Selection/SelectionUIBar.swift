import SwiftUI

struct SelectionUIBar: View {
  let state: SelectionUIState
  var request: SelectionServicesTranslation?
  var receive: @MainActor (UUID, Result<String, SelectionServicesError>) -> Void = { _, _ in }
  let perform: (SelectionUICommand) -> Void
  @State private var hovered: SelectionUICommand?

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        if state.result == .loading {
          HStack(spacing: 5) {
            ProgressView().controlSize(.small)
            Text("处理中").font(.callout)
          }.frame(width: state.inlineWidth).lineLimit(1)
        } else if let text = state.text {
          Button {
            perform(.expand)
          } label: {
            HStack(spacing: 4) {
              if let color = state.swatch, !isError {
                Circle().fill(
                  Color(
                    red: Double(color.red) / 255, green: Double(color.green) / 255,
                    blue: Double(color.blue) / 255)
                ).frame(width: 15, height: 15)
              }
              Text(verbatim: text).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(isError ? Color.red : Color.primary)
            }.padding(.horizontal, 6).frame(width: state.inlineWidth, alignment: .leading)
          }.buttonStyle(.plain).help(state.label(.expand).0)
        }
        ForEach(state.row.indices, id: \.self) { i in
          button(
            state.row[i], selected: state.menu ? state.row[i] == .more : i == state.index,
            menu: false)
        }
      }.frame(height: 36)
      if state.menu {
        Divider()
        let items = state.overflow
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
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).flitGlass(radius: 12)
  }

  private var isError: Bool {
    if case .error = state.result { return true }
    return false
  }

  private func button(_ item: SelectionUICommand, selected: Bool, menu: Bool) -> some View {
    let (title, symbol) = state.label(item)
    return Button {
      perform(item)
    } label: {
      HStack(spacing: 7) {
        Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: 20)
        if menu {
          Text(title).lineLimit(1)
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
    .accessibilityLabel(title).help(title)
    .onHover { inside in
      if inside { hovered = item } else if hovered == item { hovered = nil }
    }
  }
}
