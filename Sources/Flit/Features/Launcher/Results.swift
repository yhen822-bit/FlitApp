import SwiftUI

struct ResultRow: Identifiable, Sendable {
  let id: String
  let title: String
  var subtitle: String
  let symbol: String
  let group: String
  var terms: [String] = []
  var iconPath: String?
  var alias: String?
  var site: URL?
  static let settings = ResultRow(
    id: "settings", title: Strings.settings, subtitle: "Settings",
    symbol: "gearshape", group: Strings.commands)
}

struct Selection {
  var index = 0

  mutating func move(_ step: Int, groups: [String], jump: Bool) {
    guard !groups.isEmpty else {
      index = 0
      return
    }
    let limit = groups.count - 1
    index = min(limit, max(0, index))
    if !jump {
      index = min(limit, max(0, index + step))
      return
    }
    let starts = groups.indices.filter { $0 == 0 || groups[$0] != groups[$0 - 1] }
    if step > 0 {
      if let next = starts.first(where: { $0 > index }) { index = next }
    } else {
      let current = starts.last(where: { $0 <= index }) ?? 0
      index = starts.last(where: { $0 < current }) ?? 0
    }
  }
}

@MainActor @Observable
final class Results {
  var rows: [ResultRow] = []
  var selection = Selection()
  var actionMode = false
  var execute: ((Int) -> Void)?
  var actions: (() -> Void)?
  var current: ResultRow? {
    rows.indices.contains(selection.index) ? rows[selection.index] : nil
  }
}

struct ResultsView: View {
  let model: Results

  var body: some View {
    VStack(spacing: 0) {
      Divider()
      if model.rows.isEmpty {
        Text(Strings.empty).foregroundStyle(.secondary).frame(
          maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(model.rows.indices, id: \.self) { i in
                if i == 0 || model.rows[i].group != model.rows[i - 1].group {
                  Text(model.rows[i].group).font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).frame(height: 24)
                }
                row(model.rows[i], selected: model.selection.index == i)
                  .id(i).onTapGesture { model.execute?(i) }
              }
            }.padding(8)
          }
          .onChange(of: model.selection.index) { _, index in proxy.scrollTo(index) }
          .onChange(of: model.rows.first?.id) { _, _ in proxy.scrollTo(0, anchor: .top) }
        }
      }
      Divider()
      HStack(spacing: 8) {
        Image(systemName: "bolt.fill").foregroundStyle(Color.accentColor)
        Text("Flit").fontWeight(.medium)
        Spacer()
        if !model.actionMode {
          Button {
            model.actions?()
          } label: {
            Text(Strings.actions + "  ⌘K")
          }
          .buttonStyle(.plain)
          Divider().frame(height: 13)
        }
        Text(Strings.run + "  ↵")
      }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 18).frame(
        height: 36)
    }
  }

  private func row(_ item: ResultRow, selected: Bool) -> some View {
    HStack(spacing: 12) {
      if let url = item.site {
        SiteIcon(url: url)
      } else if let path = item.iconPath {
        Image(nsImage: AppIcons.icon(path)).resizable().frame(width: 28, height: 28)
      } else {
        Image(systemName: item.symbol).font(.system(size: 19)).frame(width: 28)
      }
      Text(item.title).font(.system(size: 14, weight: .medium))
      Spacer()
      Text(item.subtitle).foregroundStyle(.secondary).font(.callout)
    }.lineLimit(1).padding(.horizontal, 12).frame(height: 44)
      .background(
        selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 9)
      )
      .contentShape(Rectangle())
  }
}
