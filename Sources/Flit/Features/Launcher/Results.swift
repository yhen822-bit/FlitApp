import SwiftUI

struct ResultRow: Identifiable, Sendable {
  let id: String
  let title: String
  var subtitle: String
  let symbol: String
  let group: String
  var instantInput: String?
  var terms: [String] = []
  var iconPath: String?
  var sortIndex: Int?
  var alias: String?
  var site: URL?
  var rgba: UInt32?
  var clipImage = false
  var copiedAt: Date?
  var windowCommand: WindowCommand?
  var awake: AwakeRequest?
  static let capture = ResultRow(
    id: "capture", title: Strings.takeShot, subtitle: "Screenshot",
    symbol: "viewfinder", group: Strings.commands, terms: [Strings.takeShot, Strings.capture, "screenshot"])
  static let settings = ResultRow(
    id: "settings", title: Strings.settings, subtitle: "Settings",
    symbol: "gearshape", group: Strings.commands)
}

struct Selection {
  var index = 0

  mutating func move(_ step: Int, groups: some RandomAccessCollection<String>, jump: Bool) {
    let limit = max(0, groups.count - 1)
    index = min(limit, max(0, index))
    guard limit > 0 else { return }
    guard jump else {
      index = min(limit, max(0, index + step))
      return
    }
    func startsGroup(_ offset: Int) -> Bool {
      let i = groups.index(groups.startIndex, offsetBy: offset)
      return offset == 0 || groups[i] != groups[groups.index(before: i)]
    }
    if step > 0 {
      index = ((index + 1)..<groups.count).first(where: startsGroup) ?? index
    } else {
      let current = (0...index).last(where: startsGroup) ?? 0
      index = (0..<current).last(where: startsGroup) ?? 0
    }
  }
}

@MainActor @Observable
final class Results {
  private(set) var scrollRevision = 0
  var rows: [ResultRow] = [] {
    didSet {
      // A new search can keep the first ID and selection after a manual scroll.
      if mainSearch || rows.first?.id != oldValue.first?.id { scrollRevision += 1 }
    }
  }
  var selection = Selection()
  var parameterShortcut: (query: String, item: Quicklink, template: Template)?
  var enteringParameter = false
  var hasHistory = false
  var actionMode = false
  var targetTitle = ""
  var renaming = false
  var history = false
  var mainSearch: Bool { !history && !actionMode && !enteringParameter && !renaming }
  var rowHeight: CGFloat { mainSearch ? LauncherLayout.row : PanelMetrics.row }
  static let filterHeight: CGFloat = 48
  var showsFilters: Bool { history && !actionMode && !renaming }
  var filter = HistoryFilter.all
  var filterChanged: ((HistoryFilter) -> Void)?

  func applyHistory(_ matches: [ResultRow], entries: [Clip], restoring index: Int, keeping id: String?) -> Bool {
    rows = matches
    let kept = id.flatMap { selected in matches.firstIndex { $0.id == selected } }
    selection.index = kept ?? min(index, max(0, matches.count - 1))
    if preview != nil { preview = entries.first { $0.id == current?.id } }
    return kept != nil
  }
  var hoverImage: ((String, Bool) -> Void)?
  var closePreview: (() -> Void)?
  var preview: Clip?
  var storage: Storage?
  /// Set once by the launcher; bookmark rows ask it for their site icons.
  var icons: BookmarkIcons?
  var message: String?
  var execute: ((Int) -> Void)?
  func activate(_ item: ResultRow, at index: Int) {
    guard rows.indices.contains(index), rows[index].id == item.id,
      rows[index].awake == item.awake else { return }
    execute?(index)
  }

  var actions: (() -> Void)?
  var current: ResultRow? {
    rows.indices.contains(selection.index) ? rows[selection.index] : nil
  }
}

struct ResultsView: View {
  let model: Results
  @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
  @Environment(\.colorScheme) private var scheme
  private var detailInk: Color {
    if contrast == .increased { return .primary }
    return .primary.opacity(scheme == .dark ? 0.88 : 0.78)
  }
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovering: Int?

  var body: some View {
    VStack(spacing: 0) {
      line
      if model.showsFilters {
        HStack(spacing: 4) {
          ForEach(HistoryFilter.allCases, id: \.self) { filter in
            let selected = model.filter == filter
            Button {
              model.filterChanged?(filter)
            } label: {
              Label(filter.title, systemImage: filter.symbol)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .frame(maxWidth: .infinity).frame(height: 30)
                .lineLimit(1)
                .contentShape(Rectangle())
            }.buttonStyle(HoverButton(selected: selected)).focusable(false)
              .help("\(filter.title)  ⌥⌘\(filter.rawValue + 1)")
              .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }.padding(3)
          .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
          .padding(.horizontal, PanelMetrics.inset).frame(height: Results.filterHeight)
      }
      Group {
        if let clip = model.preview {
          preview(clip)
        } else if model.rows.isEmpty {
          let empty = model.history && !model.hasHistory
          EmptyResults(
            symbol: empty ? "clipboard" : "magnifyingglass",
            title: empty ? Strings.emptyHistory : Strings.empty)
        } else {
          resultsList
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      line
      footer
    }
  }

  private var line: some View {
    Rectangle().fill(.primary.opacity(0.1)).frame(height: 0.5).padding(.horizontal, 20)
  }

  private var resultsList: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          let snapshot = model.rows
          ForEach(snapshot.indices, id: \.self) { i in
            VStack(spacing: 0) {
              if i == 0 || snapshot[i].group != snapshot[i - 1].group {
                Text(model.actionMode ? model.targetTitle : snapshot[i].group).font(
                  .system(size: 12, weight: .semibold)
                )
                .foregroundStyle(detailInk).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).frame(height: PanelMetrics.section)
              }
              row(snapshot[i], index: i)
            }
          }
        }.padding(.horizontal, PanelMetrics.inset)
      }.padding(.vertical, PanelMetrics.inset).onChange(of: model.selection.index) { _, index in
        proxy.scrollTo(index)
      }
      .onChange(of: model.scrollRevision) { _, _ in
        hovering = nil
        proxy.scrollTo(model.selection.index, anchor: .top)
      }
    }
  }

  private func preview(_ clip: Clip) -> some View {
    VStack(spacing: 12) {
      HStack {
        Label(clip.name.isEmpty ? clip.kind.title : clip.name, systemImage: clip.kind.symbol)
          .font(.headline).lineLimit(1)
        if clip.kind == .files { Text(Strings.fileCount(clip.paths.count)) }
        if let dimensions = clip.dimensions { Text(dimensions) }
        Spacer()
        Text(clip.date, style: .date)
        Text(clip.date, style: .time)
      }.foregroundStyle(detailInk)
      if clip.kind == .color, let rgba = Clip.rgba(clip.text) {
        swatch(rgba)
        Text(clip.text).monospaced().textSelection(.enabled)
      } else if let store = model.storage, clip.kind == .image {
        ClipImage(store: store, id: clip.id, large: true).clipShape(
          RoundedRectangle(cornerRadius: 14))
      } else {
        ScrollView {
          if clip.kind == .files {
            LazyVStack(alignment: .leading, spacing: 12) {
              ForEach(clip.paths.indices, id: \.self) { i in
                let path = clip.paths[i]
                HStack {
                  Image(nsImage: AppIcons.icon(path)).resizable().frame(width: 32, height: 32)
                  VStack(alignment: .leading) {
                    Text((path as NSString).lastPathComponent).font(.headline)
                    Text(path).font(.caption).foregroundStyle(detailInk)
                  }.textSelection(.enabled)
                }
              }
            }.padding()
          } else {
            Text(clip.text)
              .textSelection(.enabled).font(.system(size: 15)).lineSpacing(4)
              .frame(maxWidth: .infinity, alignment: .leading).padding()
          }
        }.insetSurface()
      }
    }.padding(20)
  }

  private var primaryAction: String {
    if model.renaming { return Strings.save }
    if model.actionMode || model.enteringParameter { return Strings.run }
    if model.history { return Strings.paste }
    if model.current?.awake != nil { return Strings.run }
    if model.current?.instantInput != nil { return Strings.copyAnswer }
    if model.parameterShortcut != nil { return Strings.enterArguments }
    return model.current?.windowCommand == nil ? Strings.openItem : Strings.run
  }

  private var footer: some View {
    HStack(spacing: 7) {
      if model.history && !model.actionMode && !model.renaming {
        KeyCap("⌘F")
        Text(model.filter.title)
        if let message = model.message {
          Text(message).foregroundStyle(.primary).fontWeight(.semibold).lineLimit(1).help(message)
        }
      } else {
        if model.current != nil {
          Text("\(model.selection.index + 1) / \(model.rows.count)").monospacedDigit().lineLimit(1)
        }
      }
      Spacer(minLength: 4)
      if model.preview != nil {
        Button {
          model.closePreview?()
        } label: {
          HStack {
            Text(Strings.back)
            KeyCap("⌘Y")
          }
        }.buttonStyle(.plain)
      } else if model.current != nil, model.current?.awake != .invalid {
        if !model.actionMode && !model.enteringParameter && !model.renaming,
          model.current?.instantInput == nil
        {
          Button {
            model.actions?()
          } label: {
            HStack(spacing: 5) {
              Text(Strings.actions)
              KeyCap("⌘K")
            }
            .padding(5).contentShape(Rectangle())
          }.buttonStyle(HoverButton())
          Divider().frame(height: 14).padding(.horizontal, 6)
        }
        Button {
          model.execute?(model.selection.index)
        } label: {
          HStack(spacing: 6) {
            Text(primaryAction)
            if model.mainSearch && model.parameterShortcut != nil { KeyCap(Strings.spaceKey) }
            KeyCap("↵")
          }.foregroundStyle(.primary).padding(5).contentShape(Rectangle())
        }.buttonStyle(HoverButton())
      }
    }.font(.system(size: 12, weight: .medium)).foregroundStyle(detailInk)
      .padding(.horizontal, 21).frame(height: PanelMetrics.footer - 1)
  }

  private func swatch(_ rgba: UInt32) -> some View {
    func channel(_ shift: Int) -> Double { Double((rgba >> shift) & 255) / 255 }
    return RoundedRectangle(cornerRadius: 9)
      .fill(
        Color(.sRGB, red: channel(24), green: channel(16), blue: channel(8), opacity: channel(0))
      )
      .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.2)))
  }

  @ViewBuilder private func icon(_ item: ResultRow) -> some View {
    if let command = item.windowCommand {
      WindowGlyph(command: command).frame(width: 28, height: 22)
    } else if let rgba = item.rgba {
      swatch(rgba).frame(width: 30, height: 30)
    } else if item.clipImage, let store = model.storage {
      ClipImage(store: store, id: item.id, large: false).frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    } else if let url = item.site {
      SiteIcon(url: url)
    } else if let path = item.iconPath {
      LauncherAppIcon(path: path)
    } else if item.id.hasPrefix(BookmarkIndex.prefix), let icons = model.icons,
      let request = icons.request(for: item.id)
    {
      BookmarkIcon(icons: icons, request: request)
    } else if model.actionMode || model.enteringParameter {
      Image(systemName: item.symbol).font(.system(size: 17, weight: .medium))
        .foregroundStyle(detailInk)
    } else {
      SymbolTile(
        symbol: item.symbol,
        color: item.id == "settings"
          ? .gray : item.id == "history" || model.history ? .teal
          : item.id.hasPrefix(BookmarkIndex.prefix) ? .blue : .indigo)
    }
  }

  private func instantAnswer(_ item: ResultRow) -> some View {
    func labeled(_ size: CGFloat) -> some View {
      HStack(spacing: 8) {
        Text(verbatim: item.title).font(.system(size: size, weight: .semibold))
        Spacer(minLength: 0)
        Text(verbatim: item.subtitle).font(.system(size: 12)).foregroundStyle(detailInk)
      }
    }

    // Drop the visual caption before sacrificing digits. Keep both in help and VoiceOver.
    return ViewThatFits(in: .horizontal) {
      labeled(21)
      labeled(15)
      Text(verbatim: item.title).font(.system(size: 16, weight: .semibold))
        .minimumScaleFactor(0.75)
    }
    .lineLimit(1).monospacedDigit()
    .frame(maxWidth: .infinity, alignment: .leading)
    .help(Text(verbatim: item.title + "\n" + item.subtitle))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: item.subtitle))
    .accessibilityValue(Text(verbatim: item.title))
  }

  private func row(_ item: ResultRow, index: Int) -> some View {
    let selected = model.selection.index == index
    return HStack(spacing: 12) {
      icon(item).frame(width: 34)
      if item.instantInput != nil {
        instantAnswer(item)
      } else {
        Text(item.title).font(.system(size: 15, weight: selected ? .semibold : .medium))
          .lineLimit(model.history ? 2 : 1).layoutPriority(1)
        Spacer(minLength: 4)
        if let alias = item.alias, !alias.isEmpty { KeyCap(alias).help(alias) }
        if let date = item.copiedAt {
          Text(date, style: .time).font(.caption).foregroundStyle(detailInk).lineLimit(1)
            .layoutPriority(2)
        }
        if model.actionMode && model.history && !item.subtitle.isEmpty {
          KeyCap(item.subtitle)
        } else if !model.actionMode && !item.subtitle.isEmpty
          && (!item.id.hasPrefix("app:") || selected || hovering == index)
        {
          Text(item.subtitle).foregroundStyle(detailInk).font(.system(size: 12))
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: model.history ? 100 : (item.awake == nil ? 190 : 360), alignment: .trailing)
            .layoutPriority(model.history ? 2 : 0)
        }
      }
      if selected && differentiate { Image(systemName: "checkmark") }
    }.padding(.horizontal, 12).frame(height: model.rowHeight - 2)
      .background(ChoiceSurface(selected: selected, hovered: hovering == index))
      .padding(.vertical, 1).contentShape(Rectangle())
      .onContinuousHover { phase in
        let inside = phase != .ended
        if item.clipImage { model.hoverImage?(item.id, inside) }
        if inside { hovering = index } else if hovering == index { hovering = nil }
      }
      .onTapGesture { model.activate(item, at: index) }
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
      .accessibilityAction { model.activate(item, at: index) }
  }
}

private struct WindowGlyph: View {
  let command: WindowCommand
  var body: some View {
    let bounds = CGRect(x: 0, y: 0, width: 24, height: 18)
    let area = ScreenArea(frame: bounds, visible: bounds)
    if let fill = area.target(command, original: bounds.insetBy(dx: 5, dy: 4)) {
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 4).strokeBorder(.primary.opacity(0.64), lineWidth: 1.5)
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
    case .splitLayout: "rectangle.split.2x1"
    default: "arrow.up.left.and.arrow.down.right"
    }
  }
}

enum LauncherFeature: String, CaseIterable {
  case settings, links, clipboard, capture, windows, awake

  private static let windowRows = WindowCommand.allCases.map(\.row)
  private var definition: (title: String, rows: [ResultRow]) {
    switch self {
    case .settings: (Strings.settingsTitle, [.settings])
    case .links: (Strings.linkCommands, [.create])
    case .clipboard: (Strings.clips, [.history])
    case .capture: (Strings.capture, [.capture])
    case .windows: (Strings.window, Self.windowRows)
    case .awake: (AwakeRequest.start, AwakeRequest.rows)
    }
  }

  var title: String { definition.title }
  var rows: [ResultRow] { definition.rows }
}

@MainActor @Observable
final class LauncherCommands {
  enum Visibility { case shown, hidden, mixed }

  private static let key = "launcherFeatureVisibility"
  private let defaults: UserDefaults
  private let legacyHidden: Set<String>
  private var overrides: [String: Bool]
  var changed: (() -> Void)?

  init(defaults: UserDefaults = Preferences.current) {
    self.defaults = defaults
    let hidden = Set(defaults.stringArray(forKey: "hiddenLauncherCommands") ?? [])
    legacyHidden = hidden
    var choices = defaults.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
    // Remember fully hidden groups even if a later version adds more commands.
    for feature in LauncherFeature.allCases where choices[feature.rawValue] == nil {
      if !feature.rows.isEmpty && feature.rows.allSatisfy({ hidden.contains($0.id) }) {
        choices[feature.rawValue] = false
      }
    }
    overrides = choices
    visible = LauncherFeature.allCases.flatMap(visibleRows)
    if !choices.isEmpty { defaults.set(choices, forKey: Self.key) }
  }

  private func visibleRows(_ feature: LauncherFeature) -> [ResultRow] {
    if let enabled = overrides[feature.rawValue] { return enabled ? feature.rows : [] }
    return feature.rows.filter { !legacyHidden.contains($0.id) }
  }

  private(set) var visible: [ResultRow] = []

  func isVisible(_ row: ResultRow) -> Bool {
    row.group != Strings.commands || visible.contains { $0.id == row.id }
  }

  func visibility(_ feature: LauncherFeature) -> Visibility {
    let count = visibleRows(feature).count
    if count == 0 { return .hidden }
    return count == feature.rows.count ? .shown : .mixed
  }

  func setVisible(_ visible: Bool, for feature: LauncherFeature) {
    guard visibility(feature) != (visible ? .shown : .hidden) else { return }
    overrides[feature.rawValue] = visible
    self.visible = LauncherFeature.allCases.flatMap(visibleRows)
    defaults.set(overrides, forKey: Self.key)
    changed?()
  }
}

private struct LauncherAppIcon: View {
  let path: String
  @State private var loaded: (path: String, image: CGImage)?

  var body: some View {
    Group {
      if let loaded, loaded.path == path {
        Image(decorative: loaded.image, scale: 2).resizable().scaledToFit()
      } else {
        Image(systemName: "app")
      }
    }
    .frame(width: 34, height: 34)
    .task(id: path) {
      let image = await LauncherIcons.shared.image(for: path)
      guard !Task.isCancelled else { return }
      loaded = image.map { (path, $0) }
    }
  }
}
