import SwiftUI

struct ResultRow: Identifiable, Sendable {
  let id: String
  let title: String
  var subtitle: String
  let symbol: String
  let group: String
  var terms: [String] = []
  var iconPath: String?
  var sortIndex: Int?
  var alias: String?
  var site: URL?
  var rgba: UInt32?
  var clipImage = false
  var windowCommand: WindowCommand?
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
  var history = false
  var filter: ClipKind?
  var filterChanged: ((ClipKind?) -> Void)?
  var preview: Clip?
  var storage: Storage?
  var message: String?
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
      if let clip = model.preview {
        if clip.kind == .color, let rgba = Clip.rgba(clip.text) {
          swatch(rgba).padding()
          Text(clip.text).monospaced().textSelection(.enabled).padding(.bottom)
        } else if let store = model.storage, clip.kind == .image {
          ClipImage(store: store, id: clip.id, large: true).padding()
        } else {
          ScrollView {
            Text(clip.paths.isEmpty ? clip.text : clip.paths.joined(separator: "\n")).textSelection(
              .enabled
            ).frame(maxWidth: .infinity, alignment: .leading)
              .padding()
          }
        }
      } else if model.rows.isEmpty {
        Text(Strings.empty).foregroundStyle(.secondary).frame(
          maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
              let snapshot = model.rows
              ForEach(snapshot.indices, id: \.self) { i in
                // Keep one structural child per item so SwiftUI can skip off-screen rows.
                VStack(spacing: 0) {
                  if i == 0 || snapshot[i].group != snapshot[i - 1].group {
                    Text(snapshot[i].group).font(.caption.weight(.medium))
                      .foregroundStyle(.secondary)
                      .frame(maxWidth: .infinity, alignment: .leading)
                      .padding(.horizontal, 12).frame(height: 24)
                  }
                  row(snapshot[i], selected: model.selection.index == i)
                    .onTapGesture { model.execute?(i) }
                }
              }
            }.padding(8)
          }
          .onChange(of: model.selection.index) { _, index in proxy.scrollTo(index) }
          .onChange(of: model.rows.first?.id) { _, _ in
            proxy.scrollTo(model.selection.index, anchor: .top)
          }
        }
      }
      Divider()
      HStack(spacing: 8) {
        Image(systemName: "bolt.fill").foregroundStyle(Color.accentColor)
        if model.history {
          Menu(model.filter?.title ?? Strings.all) {
            Button(Strings.all) { model.filterChanged?(nil) }
            ForEach(ClipKind.allCases, id: \.self) { kind in
              Button(kind.title) { model.filterChanged?(kind) }
            }
          }.fixedSize()
          if let message = model.message { Text(message).foregroundStyle(.orange).lineLimit(1) }
        } else {
          Text("Flit").fontWeight(.medium)
        }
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
        Text((model.history && !model.actionMode ? Strings.paste : Strings.run) + "  ↵")
      }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 18).frame(
        height: 36)
    }
  }

  private func swatch(_ rgba: UInt32) -> some View {
    func channel(_ shift: Int) -> Double { Double((rgba >> shift) & 255) / 255 }
    return RoundedRectangle(cornerRadius: 6)
      .fill(
        Color(.sRGB, red: channel(24), green: channel(16), blue: channel(8), opacity: channel(0))
      )
      .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary))
  }

  private func row(_ item: ResultRow, selected: Bool) -> some View {
    HStack(spacing: 12) {
      if let command = item.windowCommand {
        WindowGlyph(command: command).frame(width: 28, height: 22)
      } else if let rgba = item.rgba {
        swatch(rgba).frame(width: 28, height: 28)
      } else if item.clipImage, let store = model.storage {
        ClipImage(store: store, id: item.id, large: false).frame(width: 32, height: 32)
      } else if let url = item.site {
        SiteIcon(url: url)
      } else if let path = item.iconPath {
        Image(nsImage: AppIcons.icon(path)).resizable().frame(width: 28, height: 28)
      } else {
        Image(systemName: item.symbol).font(.system(size: 19)).frame(width: 28)
      }
      Text(item.title).font(.system(size: 14, weight: .medium)).lineLimit(model.history ? 2 : 1)
      Spacer()
      Text(item.subtitle).foregroundStyle(.secondary).font(.callout)
    }.lineLimit(1).padding(.horizontal, 12).frame(height: 44)
      .background(
        selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 9)
      )
      .contentShape(Rectangle())
  }
}

private struct WindowGlyph: View {
  let command: WindowCommand
  var body: some View {
    let bounds = CGRect(x: 0, y: 0, width: 24, height: 18)
    let area = ScreenArea(frame: bounds, visible: bounds)
    if let fill = area.target(command, original: bounds.insetBy(dx: 5, dy: 4)) {
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary, lineWidth: 1.5)
        RoundedRectangle(cornerRadius: 2).fill(Color.accentColor)
          .frame(width: fill.width, height: fill.height).offset(x: fill.minX + 2, y: fill.minY + 2)
      }
    } else {
      Image(systemName: symbol).font(.system(size: 18))
    }
  }
  var symbol: String {
    switch command {
    case .minimizeAll: "minus.rectangle"
    case .moveExact: "arrow.up.and.down.and.arrow.left.and.right"
    case .previous: "arrow.left.to.line"
    case .next: "arrow.right.to.line"
    case .restore: "arrow.uturn.backward"
    default: "arrow.up.left.and.arrow.down.right"
    }
  }
}
