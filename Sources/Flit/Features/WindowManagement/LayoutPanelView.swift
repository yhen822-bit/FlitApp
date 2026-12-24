import AppKit
import SwiftUI

/// Sizes of the split layout panel, in points.
enum LayoutPanelMetrics {
  static let width: CGFloat = 560
  static let inset: CGFloat = 18
  static let previewHeight: CGFloat = 150
  static let chip: CGFloat = 26
  static let row: CGFloat = 30
  static let listRows = 5
  static let listSpacing: CGFloat = 2
  static let radius: CGFloat = 20
  /// The line over the list, as tall with the arrows that move the list as without.
  static let heading: CGFloat = 18

  /// The list, as tall with one line as with five. The panel is sized once, as it opens with
  /// its list still being read, and the list that arrives has to fit inside it.
  static let listHeight = row * CGFloat(listRows) + listSpacing * CGFloat(listRows - 1)

  /// The room between the picture and the list that the shares and the side of the split take.
  /// The other pages keep their controls to this room, so that the panel is one size on every
  /// page: it is measured once from the split, as it is drawn.
  @MainActor static let controls: CGFloat = {
    let usable = CGRect(x: 0, y: 30, width: 1920, height: 989)
    let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: usable)
    let choice = LayoutChoice<LayoutWindow>(
      before: CGRect(x: 140, y: 188, width: 760, height: 512), screen: screen, available: 1920,
      candidates: [], partner: nil)
    return NSHostingView(rootView: SplitControls(choice: choice, choose: { _, _, _ in })).fittingSize.height
  }()

  /// The first row of a list longer than the panel is tall: the entry chosen stays in view, near
  /// the middle, moved by as many lines as the arrows at the head of the list were used.
  static func firstRow(focused: Int, count: Int, moved: Int) -> Int {
    guard count > listRows else { return 0 }
    let middle = max(0, min(focused - listRows / 2, count - listRows))
    return max(0, min(middle + moved, count - listRows))
  }

  /// The lines of a list that the panel is tall enough to show.
  static func window<T>(_ rows: [T], focused: Int, moved: Int) -> ArraySlice<T> {
    let first = firstRow(focused: focused, count: rows.count, moved: moved)
    guard rows.count > listRows else { return rows[...] }
    return rows[first..<first + listRows]
  }
}

/// What the panel answers: a choice of the split, a layout saved, or a saved layout to place.
enum LayoutPanelResult: Equatable {
  case split(LayoutChoice<LayoutWindow>.Selection)
  /// The layout saved, and the windows it was saved with, a place each.
  case saved(LayoutPreset, [LayoutWindow])
  case place(LayoutPreset, [LayoutWindow])
}

/// What one key did on the page the panel is on.
enum LayoutPanelDecision: Equatable {
  case stay
  case done(LayoutPanelResult)
  /// A layout was deleted from the list; the panel stays open.
  case deleted(LayoutPreset)
  case cancel
}

/// What the split layout panel shows: a choice, the window it is about and the names seen while
/// the panel is open. None of it is kept once the panel closes, apart from a layout that is
/// saved, which keeps the applications and the places alone.
@MainActor @Observable
final class LayoutPanelModel {
  enum Page: Equatable, Sendable {
    /// A share, a side and a window for the other side.
    case split
    /// Saving the windows chosen as a layout.
    case save
    /// A saved layout, to be placed.
    case presets
  }

  var page: Page = .split
  var choice: LayoutChoice<LayoutWindow>
  /// The application of the window the command is run on.
  var current: String
  var before: CGRect
  var screen: ScreenArea
  /// The screens now, for the screen a saved layout goes to.
  var screens: [ScreenArea] = []
  /// The width the two sides share: the usable width less the gap between them.
  var available: CGFloat
  var edge: CGFloat
  /// The windows for the other side are still being read.
  var listing = true
  /// Something was chosen since the panel opened; a late list does not change that choice.
  var touched = false
  /// How far the window on the list was moved from the entry chosen, in lines.
  var scrolled = 0
  /// The layout being saved, on the page that saves one.
  var draft: PresetDraft?
  /// The saved layouts and, once one is opened, its places and the windows for them.
  var pick: PresetPick?
  /// How an application is named for its identifier, as far as the windows on the screen say.
  var names: [String: String] = [:]
  /// The text of the field of the name, read where it is typed: the keys that leave the field
  /// can come before the panel hears of the last of them.
  var readName: (() -> String?)?

  init(
    choice: LayoutChoice<LayoutWindow>, current: String, before: CGRect, screen: ScreenArea,
    available: CGFloat, edge: CGFloat
  ) {
    self.choice = choice
    self.current = current
    self.before = before
    self.screen = screen
    self.available = available
    self.edge = edge
  }

  /// The panel for saving the windows on a screen as a layout.
  static func saving(screen: ScreenArea, screens: [ScreenArea], presets: [LayoutPreset]) -> LayoutPanelModel {
    let model = LayoutPanelModel(
      choice: LayoutChoice(before: .zero, screen: screen, available: 0, candidates: [], partner: nil),
      current: "", before: .zero, screen: screen, available: 0, edge: 0)
    model.page = .save
    model.screens = screens
    model.draft = PresetDraft(candidates: [], screen: screen, existing: presets, current: .zero)
    return model
  }

  /// The panel for placing a saved layout.
  static func placing(
    screen: ScreenArea, screens: [ScreenArea], presets: [LayoutPreset],
    memories: [UUID: [Int: LayoutWindow]] = [:]
  ) -> LayoutPanelModel {
    let model = LayoutPanelModel(
      choice: LayoutChoice(before: .zero, screen: screen, available: 0, candidates: [], partner: nil),
      current: "", before: .zero, screen: screen, available: 0, edge: 0)
    model.page = .presets
    model.screens = screens
    model.pick = PresetPick(presets: presets, candidates: [], memories: memories)
    return model
  }

  /// The window chosen for the other side, as it was listed.
  var candidate: LayoutCandidate<LayoutWindow>? {
    guard let key = choice.other else { return nil }
    return choice.candidates.first { $0.key == key }
  }

  /// A click on a share, a side, or a window of the list.
  func choose(_ entry: LayoutChoice<LayoutWindow>.Entry, value: SplitRatio? = nil, side: WindowCommand? = nil) {
    touched = true
    scrolled = 0
    choice.choose(entry, value: value, side: side)
  }

  /// The applications with more than one window in the list; their windows say where they are.
  var named: Set<String> {
    Set(Dictionary(grouping: choice.candidates, by: \.application).filter { $0.value.count > 1 }.keys)
  }

  // MARK: The pages that save and place a layout

  /// Offers the windows read from the screen to the page that saves or places a layout.
  /// `confirmed` are those of the windows the layouts were given that the screen still knows
  /// for those windows; nil keeps every one of them had, as nothing has been read.
  func offer(_ candidates: [PresetCandidate], current: CGRect, confirmed: Set<LayoutWindow>? = nil) {
    var names: [String: String] = [:]
    for candidate in candidates {
      if let bundle = candidate.bundle, names[bundle] == nil { names[bundle] = candidate.window.application }
    }
    self.names = names
    switch page {
    case .split: break
    case .save:
      draft?.candidates = candidates
      draft?.focus = candidates.isEmpty ? .name : .list(0)
      if draft?.chosen.isEmpty == true, let mine = candidates.first(where: { $0.window.frame.isNear(current) && $0.bundle != nil }) {
        draft?.chosen = [mine.id]
      }
    case .presets:
      pick?.candidates = candidates
      // A window a layout was given is had for its place again only while it is still that
      // window. One that is gone, or that cannot be told from another under its number, leaves
      // the place to the user.
      guard let confirmed else { return }
      guard var pick else { return }
      pick.memories = pick.memories.mapValues { $0.filter { confirmed.contains($0.value) } }
      if let index = pick.placing { pick.remembered = pick.memories[pick.presets[index].id] ?? [:] }
      self.pick = pick
    }
  }

  /// The name of an application for the panel: the one its windows go by, or the last part of
  /// its identifier.
  func application(_ bundle: String) -> String {
    if let name = names[bundle] { return name }
    for name in bundle.split(separator: ".").reversed() where !name.hasPrefix("com") && name.count > 2 {
      return String(name)
    }
    return bundle
  }

  func toggle(_ window: LayoutWindow) {
    guard page == .save else { return }
    touched = true
    scrolled = 0
    draft?.toggle(window)
  }

  func typeName(_ text: String) { if page == .save { draft?.type(text) } }

  /// True while the field of the name is assembling characters for an input method: its keys
  /// are the input method's then, Return included.
  var nameAssembling: (() -> Bool)?

  /// The keys are in the field of the name, where Return, Escape and the arrows are the panel's.
  var keysInName: Bool {
    page == .save && draft?.focus == .name
  }

  /// The keys went into the field of the name.
  func toName() {
    guard page == .save else { return }
    touched = true
    draft?.focus = .name
  }

  /// The keys left the field of the name for the windows.
  func toList(_ step: Int) {
    guard page == .save else { return }
    if let text = readName?() { draft?.type(text) }
    _ = draft?.press(step > 0 ? .down : .up)
  }

  func open(_ index: Int) {
    guard page == .presets else { return }
    touched = true
    scrolled = 0
    pick?.open(index)
  }

  func askToDelete(_ index: Int) {
    guard page == .presets else { return }
    touched = true
    pick?.askToDelete(index)
  }

  func arrive(at row: PresetPick.Row) {
    guard page == .presets else { return }
    touched = true
    pick?.arrive(at: row)
  }

  // MARK: What the panel says

  var title: String {
    switch page {
    case .split: Strings.layoutTitle
    case .save: Strings.saveLayoutTitle
    case .presets: Strings.layoutPresetsTitle
    }
  }

  var hint: String {
    switch page {
    case .split: return Strings.layoutConfirmHint
    case .save: return Strings.presetSaveConfirmHint
    case .presets:
      // Asked whether a layout is to be deleted, the title line says what Return does there.
      if let pick, case .deleting(let index) = pick.stage, pick.presets.indices.contains(index) {
        return Strings.presetDeleting(pick.presets[index].name)
      }
      guard let pick else { return Strings.presetListHint }
      if pick.presets.isEmpty { return Strings.presetNoneKeys }
      return pick.stage.isPlacing ? Strings.presetPlaceHint : Strings.presetListHint
    }
  }

  /// The line at the foot of the panel: what to do, or what keeps it from being done.
  var status: (text: String, warning: Bool) {
    switch page {
    case .split: return (Strings.layoutChoose, false)
    case .save:
      if let problem = draft?.problem { return (problem, true) }
      return (Strings.presetChosen(draft?.chosen.count ?? 0), false)
    case .presets:
      guard let pick else { return ("", false) }
      switch pick.stage {
      case .list:
        return pick.presets.isEmpty ? (Strings.presetNone, false) : (Strings.presetSavedCount(pick.presets.count), false)
      case .deleting(let index):
        return pick.presets.indices.contains(index)
          ? (Strings.presetDeleting(pick.presets[index].name), true) : ("", false)
      case .placing:
        if let problem = pick.problem { return (problem, true) }
        return pick.settled ? (Strings.presetReady, false) : (Strings.presetUnsettled(pick.open), false)
      }
    }
  }

  var confirmTitle: String {
    switch page {
    case .split: return Strings.layoutApply
    case .save: return Strings.save
    case .presets:
      switch pick?.stage {
      case .deleting: return Strings.delete
      case .placing: return Strings.layoutApply
      case .list, .none: return Strings.presetLookIn
      }
    }
  }

  /// Esc goes back a level on these, rather than out of the panel.
  var goesBack: Bool {
    guard page == .presets else { return false }
    switch pick?.stage {
    case .deleting, .placing: return true
    case .list, .none: return false
    }
  }

  var canConfirm: Bool {
    switch page {
    case .split: return true
    case .save: return draft?.trouble == nil
    case .presets:
      guard let pick else { return false }
      switch pick.stage {
      case .list: return !pick.presets.isEmpty
      case .deleting: return true
      case .placing: return pick.settled
      }
    }
  }

  func press(_ key: LayoutPanelKey) -> LayoutPanelDecision {
    touched = true
    scrolled = 0
    switch page {
    case .split:
      guard let press = LayoutChoice<LayoutWindow>.Press(key) else { return .stay }
      switch choice.press(press) {
      case .confirm(let selection): return .done(.split(selection))
      case .cancel: return .cancel
      case .stay: return .stay
      }
    case .save:
      guard var draft else { return .stay }
      if key == .confirm, let typed = readName?() { draft.type(typed) }
      let decision = draft.press(key)
      self.draft = draft
      switch decision {
      case .save(let preset): return .done(.saved(preset, draft.chosen))
      case .cancel: return .cancel
      case .stay: return .stay
      }
    case .presets:
      guard var pick else { return .stay }
      let decision = pick.press(key)
      self.pick = pick
      switch decision {
      case .apply(let preset, let windows): return .done(.place(preset, windows))
      case .deleted(let preset): return .deleted(preset)
      case .cancel: return .cancel
      case .stay: return .stay
      }
    }
  }

  /// The names shown for a choice, for a window list that is the same every time.
  static func sample(_ choice: LayoutChoice<LayoutWindow>, current: String) -> LayoutPanelModel {
    let usable = CGRect(x: 0, y: 30, width: 1920, height: 989)
    return LayoutPanelModel(
      choice: choice, current: current, before: CGRect(x: 140, y: 188, width: 760, height: 512),
      screen: ScreenArea(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: usable),
      available: usable.width, edge: 0)
  }
}

/// One key of the pages of the panel.
func panelCaption(_ text: String) -> some View {
  Text(verbatim: text).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
}

/// The head of a list: its name, and the arrows that move a list longer than the panel is tall.
struct ListHead<Name: View>: View {
  @ViewBuilder let name: () -> Name
  let first: Int
  let count: Int
  let up: String
  let down: String
  let move: (Int) -> Void

  var body: some View {
    HStack(spacing: 4) {
      name()
      Spacer(minLength: 8)
      if first > 0 { pager("chevron.up", Strings.layoutMoreAbove, up) { move(-1) } }
      if first + LayoutPanelMetrics.listRows < count {
        pager("chevron.down", Strings.layoutMoreBelow, down) { move(1) }
      }
    }
    .frame(height: LayoutPanelMetrics.heading)
  }

  private func pager(_ symbol: String, _ label: String, _ id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 18)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
    .buttonStyle(PanelButtonStyle(radius: 5)).accessibilityLabel(Text(verbatim: label)).accessibilityIdentifier(id)
  }
}

/// One line of a list of the panel: a mark, a name, a detail, and where it is where that tells
/// one line from the next.
struct Line: View {
  let symbol: String
  let title: String
  var detail: String = ""
  var hint: String = ""
  var hintShown = false
  /// Indented under the line it belongs to.
  var indented = false
  let id: String
  /// Marked as the one taken.
  let taken: Bool
  /// The keys are on it.
  let focused: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Image(systemName: taken ? "largecircle.fill.circle" : symbol)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(taken ? Color.accentColor : Color.secondary)
          .frame(width: 16)
        Text(verbatim: title).font(.system(size: 12, weight: .medium)).lineLimit(1).layoutPriority(1)
        if !detail.isEmpty {
          Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if hintShown {
          Text(verbatim: hint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            .layoutPriority(1).padding(.leading, 8)
        }
      }
      .padding(.leading, indented ? 20 : 0)
      .padding(.horizontal, 8).frame(height: LayoutPanelMetrics.row)
      .background(ChoiceSurface(selected: taken, hovered: false, radius: 7, marker: false))
      .overlay(
        RoundedRectangle(cornerRadius: 7).strokeBorder(
          Color.accentColor.opacity(focused ? 0.9 : 0), lineWidth: 1.5)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelButtonStyle(radius: 7))
    .accessibilityLabel(
      Text(verbatim: detail.isEmpty ? title : title + "，" + detail + (hint.isEmpty ? "" : "，" + hint)))
    .accessibilityAddTraits(taken ? .isSelected : [])
    .accessibilityIdentifier(id)
  }
}

/// A line of a list that is not a choice: that the list is being read, or that it is empty.
struct EmptyLine: View {
  let text: String
  let searching: Bool

  var body: some View {
    HStack(spacing: 8) {
      if searching {
        Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 16)
          .foregroundStyle(.secondary).accessibilityHidden(true)
      }
      Text(verbatim: text).font(.system(size: 12)).foregroundStyle(.secondary)
    }
    .frame(height: LayoutPanelMetrics.row).padding(.horizontal, 8)
    .accessibilityElement(children: .combine)
  }
}

/// The screen as a picture: a rounded field with the proportions of the usable area.
struct ScreenPicture<Content: View>: View {
  let screen: ScreenArea
  @ViewBuilder let content: (CGSize, @escaping (CGRect) -> CGRect) -> Content

  var body: some View {
    let visible = screen.visible
    GeometryReader { proxy in
      let scale = max(0, min(proxy.size.width / visible.width, proxy.size.height / visible.height))
      let size = CGSize(width: visible.width * scale, height: visible.height * scale)
      let place: (CGRect) -> CGRect = { rect in
        CGRect(
          x: (rect.minX - visible.minX) * scale, y: (rect.minY - visible.minY) * scale,
          width: rect.width * scale, height: rect.height * scale)
      }
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(.primary.opacity(0.05))
          .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.12)))
          .frame(width: size.width, height: size.height)
        content(size, place)
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .frame(height: LayoutPanelMetrics.previewHeight)
  }
}

/// One place in the picture, named as far as its width allows.
struct PicturePlace: View {
  let rect: CGRect
  let fill: Color
  let line: Color
  let title: String
  let note: String

  var body: some View {
    VStack(spacing: 2) {
      Text(verbatim: title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
        .truncationMode(.tail).minimumScaleFactor(0.7)
      Text(verbatim: note).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
    }
    .padding(4)
    .frame(width: max(0, rect.width - 2), height: max(0, rect.height - 2))
    .background(RoundedRectangle(cornerRadius: 4).fill(fill))
    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(line.opacity(0.7), lineWidth: 1))
    .offset(x: rect.minX + 1, y: rect.minY + 1)
  }
}

/// The split layout panel: a picture of the screen with the choice as it stands, then the
/// shares, the side and the windows for the other side. It shows a choice and passes keys and
/// clicks on; it changes nothing itself. The pages that save a layout and place one share its
/// picture, its list and its foot.
struct LayoutPanelContent: View {
  let model: LayoutPanelModel
  let press: (LayoutPanelKey) -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: LayoutPanelMetrics.radius, style: .continuous)
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: model.title).font(.system(size: 16, weight: .semibold))
        Spacer(minLength: 12)
        Text(verbatim: model.hint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
      }
      switch model.page {
      case .split:
        LayoutPreview(
          choice: model.choice, current: model.current, before: model.before, screen: model.screen,
          available: model.available, edge: model.edge)
        SplitControls(choice: model.choice, choose: { model.choose($0, value: $1, side: $2) })
        list(model.choice)
      case .save:
        if let draft = model.draft {
          DraftPicture(draft: draft, screen: model.screen)
          NameRow(model: model, draft: draft)
            .frame(height: LayoutPanelMetrics.controls, alignment: .topLeading)
          draftList(draft)
        }
      case .presets:
        if let pick = model.pick {
          PresetPicture(pick: pick, screen: model.screen, application: { model.application($0) })
          PresetHead(pick: pick, application: { model.application($0) })
            .frame(height: LayoutPanelMetrics.controls, alignment: .topLeading)
          pickList(pick, model: model)
        }
      }
      HStack(spacing: 10) {
        Text(verbatim: model.status.text).font(.system(size: 11))
          .foregroundStyle(model.status.warning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
          .lineLimit(1)
          .accessibilityIdentifier("layout.status")
        Spacer(minLength: 8)
        Button(model.goesBack ? Strings.presetBack : Strings.cancel) { press(.cancel) }
          .buttonStyle(.bordered).accessibilityIdentifier("layout.cancel")
        Button(model.confirmTitle) { press(.confirm) }
          .buttonStyle(.borderedProminent).disabled(!model.canConfirm)
          .accessibilityIdentifier("layout.apply")
          .accessibilityHint(Text(verbatim: model.hint))
      }
    }
    .padding(LayoutPanelMetrics.inset)
    .frame(width: LayoutPanelMetrics.width)
    .background(Color(nsColor: .windowBackgroundColor), in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.1)))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: model.title))
  }

  private func caption(_ text: String) -> some View {
    Text(verbatim: text).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
  }

    /// The windows that may take the other side, under the entry that leaves it as it is. A
    /// list longer than the panel is tall is a window on the list that follows the entry
    /// chosen; the arrows at its head move that window by a line. No scroll view: the panel
    /// is also drawn off screen, where one shows nothing.
  private func list(_ choice: LayoutChoice<LayoutWindow>) -> some View {
    let entries: [LayoutChoice<LayoutWindow>.Entry] = [.keep] + choice.candidates.map { .window($0.key) }
    let focused = entries.firstIndex(of: choice.focus) ?? 0
    let first = LayoutPanelMetrics.firstRow(focused: focused, count: entries.count, moved: model.scrolled)
    let shown = entries.count > LayoutPanelMetrics.listRows
      ? Array(entries[first..<first + LayoutPanelMetrics.listRows]) : entries
    // With no window to offer, a line says so, or that the list is still being read.
    let status = choice.candidates.isEmpty
    return VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 4) {
        // The name of the list is on its caption: on the column of rows it would be the name
        // of every row, and a row is told from the next by its own.
        caption(Strings.layoutOther).accessibilityIdentifier("layout.other")
        Spacer(minLength: 8)
        if first > 0 {
          pager("chevron.up", Strings.layoutMoreAbove, "layout.other.up") { model.scrolled -= 1 }
        }
        if first + LayoutPanelMetrics.listRows < entries.count {
          pager("chevron.down", Strings.layoutMoreBelow, "layout.other.down") { model.scrolled += 1 }
        }
      }
      .frame(height: LayoutPanelMetrics.heading)
      VStack(alignment: .leading, spacing: LayoutPanelMetrics.listSpacing) {
        ForEach(Array(shown.enumerated()), id: \.offset) { index, item in
          self.entry(item, choice: choice, number: first + index)
        }
        if model.listing && status {
          EmptyLine(text: Strings.layoutSearching, searching: true)
        } else if status {
          EmptyLine(text: Strings.layoutNone, searching: false)
        }
      }
      .frame(height: LayoutPanelMetrics.listHeight, alignment: .topLeading)
    }
  }

  private func pager(_ symbol: String, _ label: String, _ id: String, move: @escaping () -> Void) -> some View {
    Button(action: move) {
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 18)
        .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
    .buttonStyle(PanelButtonStyle(radius: 5)).accessibilityLabel(Text(verbatim: label)).accessibilityIdentifier(id)
  }

  /// One line of the list for the other side. To be on a line is to have chosen it.
  private func entry(
    _ item: LayoutChoice<LayoutWindow>.Entry, choice: LayoutChoice<LayoutWindow>, number: Int
  ) -> some View {
    let candidate = number > 0 && number <= choice.candidates.count ? choice.candidates[number - 1] : nil
    let named = candidate.map { model.named.contains($0.application) } ?? false
    return self.entry(
      item, symbol: candidate == nil ? "circle" : "macwindow",
      title: candidate?.application ?? Strings.layoutKeep, detail: candidate?.title ?? "",
      hint: candidate.map { Strings.layoutPosition + $0.position(in: model.screen.visible) } ?? "",
      id: candidate.map { "layout.other.\($0.windowID)" } ?? "layout.other.keep",
      chosen: candidate.map { choice.other == $0.key } ?? (choice.other == nil),
      hintShown: named, choice: choice)
  }

    /// One line of the list for the other side. To be on a line is to have chosen it.
  private func entry(
    _ entry: LayoutChoice<LayoutWindow>.Entry, symbol: String, title: String, detail: String, hint: String,
    id: String, chosen: Bool, hintShown: Bool, choice: LayoutChoice<LayoutWindow>
  ) -> some View {
    let selected = chosen
    let focused = choice.focus == entry
    return Button { model.choose(entry) } label: {
      HStack(spacing: 8) {
        Image(systemName: selected ? "largecircle.fill.circle" : symbol)
          .font(.system(size: 12, weight: .medium)).foregroundStyle(selected ? Color.accentColor : Color.secondary)
          .frame(width: 16)
        Text(verbatim: title).font(.system(size: 12, weight: .medium)).lineLimit(1).layoutPriority(1)
        if !detail.isEmpty {
          Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if hintShown {
          Text(verbatim: hint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            .layoutPriority(1).padding(.leading, 8)
        }
      }
      .padding(.horizontal, 8).frame(height: LayoutPanelMetrics.row)
      .background(ChoiceSurface(selected: selected, hovered: false, radius: 7, marker: false))
      .overlay(
        RoundedRectangle(cornerRadius: 7).strokeBorder(
          Color.accentColor.opacity(focused ? 0.9 : 0), lineWidth: 1.5)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelButtonStyle(radius: 7))
    .accessibilityLabel(Text(verbatim: detail.isEmpty ? title : title + "，" + detail + (hint.isEmpty ? "" : "，" + hint)))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier(id)
  }

  // MARK: The page that saves a layout

  /// The lines of the windows, each marked or not for the layout.
  private func draftList(_ draft: PresetDraft) -> some View {
    let count = draft.candidates.count
    func on(_ index: Int) -> Bool {
      if case .list(let at) = draft.focus { return at == index }
      return false
    }
    // The applications with more than one window in the list; their windows say where they are.
    let named = Set(Dictionary(grouping: draft.candidates, by: \.window.application).filter { $0.value.count > 1 }.keys)
    let focused = (0..<max(count, 1)).first(where: on) ?? 0
    let shown = LayoutPanelMetrics.window(Array(draft.candidates.enumerated()), focused: focused, moved: model.scrolled)
    return VStack(alignment: .leading, spacing: 5) {
      ListHead(
        name: {
          panelCaption(Strings.presetWindows(LayoutPreset.least, LayoutPreset.most)).accessibilityIdentifier("layout.draft")
        },
        first: shown.first?.offset ?? 0, count: count, up: "layout.draft.up", down: "layout.draft.down"
      ) { model.scrolled += $0 }
      VStack(alignment: .leading, spacing: LayoutPanelMetrics.listSpacing) {
        ForEach(Array(shown), id: \.offset) { index, candidate in
          let unmarked = candidate.bundle == nil
          Line(
            symbol: "circle", title: candidate.window.application, detail: candidate.window.title,
            hint: unmarked
              ? Strings.presetNoIdentifier
              : Strings.layoutPosition + candidate.window.position(in: model.screen.visible),
            hintShown: unmarked || named.contains(candidate.window.application),
            id: "layout.draft.\(candidate.window.windowID)", taken: draft.chosen.contains(candidate.id),
            focused: on(index)) { model.toggle(candidate.id) }
        }
        if count == 0 {
          EmptyLine(text: model.listing ? Strings.layoutSearching : Strings.layoutNone, searching: model.listing)
        }
      }
      .frame(height: LayoutPanelMetrics.listHeight, alignment: .topLeading)
    }
  }
}

/// The shares and the side of the split.
struct SplitControls: View {
  let choice: LayoutChoice<LayoutWindow>
  let choose: (LayoutChoice<LayoutWindow>.Entry, SplitRatio?, WindowCommand?) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 5) {
        panelCaption(Strings.layoutRatio)
        HStack(spacing: 5) {
          ForEach(choice.ratios) { ratio in
            chip(
              "\(ratio.share):\(ratio.rest)", id: "layout.ratio.\(ratio.share)",
              label: Strings.layoutShare(ratio.share) + "，" + Strings.layoutOther + " \(ratio.rest)%",
              selected: choice.ratio == ratio, focused: choice.focus == .ratio && choice.ratio == ratio
            ) { choose(.ratio, ratio, nil) }
          }
        }
      }
      VStack(alignment: .leading, spacing: 5) {
        panelCaption(Strings.layoutSide)
        HStack(spacing: 5) {
          side(.left, "rectangle.lefthalf.inset.filled")
          side(.right, "rectangle.righthalf.inset.filled")
        }
      }
    }
  }

  /// One share of the ratio row: filled while it is the choice, outlined while it is where the
  /// value keys act.
  private func chip(
    _ title: String, id: String, label: String, selected: Bool, focused: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(.system(size: 12, weight: .medium)).monospacedDigit()
        .frame(maxWidth: .infinity).frame(height: LayoutPanelMetrics.chip)
        .background(ChoiceSurface(selected: selected, hovered: false, radius: 7, marker: false))
        .overlay(
          RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(focused ? 0.9 : 0), lineWidth: 1.5)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(PanelButtonStyle(radius: 7))
    .accessibilityLabel(Text(verbatim: label))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier(id)
  }

  private func side(_ side: WindowCommand, _ symbol: String) -> some View {
    let title = side == .left ? Strings.layoutLeft : Strings.layoutRight
    return Button { choose(.side, nil, side) } label: {
      HStack(spacing: 6) {
        Image(systemName: symbol).font(.system(size: 12, weight: .medium))
        Text(verbatim: title).font(.system(size: 12, weight: .medium))
      }
      .frame(width: 124).frame(height: LayoutPanelMetrics.chip)
      .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
      .background(
        ChoiceSurface(selected: choice.side == side, hovered: false, radius: 7, marker: false))
      .overlay(
        RoundedRectangle(cornerRadius: 7).strokeBorder(
          Color.accentColor.opacity(choice.focus == .side && choice.side == side ? 0.9 : 0), lineWidth: 1.5)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(PanelButtonStyle(radius: 7))
    .accessibilityLabel(Text(verbatim: Strings.layoutSideChoice(title)))
    .accessibilityAddTraits(choice.side == side ? .isSelected : [])
    .accessibilityIdentifier("layout.side." + (side == .left ? "left" : "right"))
  }
}

/// The screen as a picture, with where each window chosen for the layout stands now, numbered
/// as the layout will have them.
private struct DraftPicture: View {
  let draft: PresetDraft
  let screen: ScreenArea

  var body: some View {
    let chosen = draft.chosen.compactMap { key in draft.candidates.first { $0.id == key } }
    ScreenPicture(screen: screen) { _, place in
      ForEach(Array(chosen.enumerated()), id: \.offset) { index, candidate in
        PicturePlace(
          rect: place(candidate.window.frame), fill: Color.accentColor.opacity(0.26), line: Color.accentColor,
          title: "\(index + 1). " + candidate.window.application, note: "")
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(verbatim: Strings.presetChosen(chosen.count) + " " + chosen.map { $0.window.application }.joined(separator: "、")))
    .accessibilityIdentifier("layout.preview")
  }
}

/// The field of the name, over how many windows are chosen.
private struct NameRow: View {
  let model: LayoutPanelModel
  let draft: PresetDraft

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      panelCaption(Strings.presetName)
      NameField(
        text: Binding(get: { draft.name }, set: { model.typeName($0) }), focused: draft.focus == .name,
        onReturn: { _ = model.press(.confirm) }, onCancel: { _ = model.press(.cancel) },
        onMove: { model.toList($0) },
        onBegin: { model.toName() },
        install: { read, assembling in
          model.readName = read
          model.nameAssembling = assembling
        })
        .frame(height: 22)
      Text(verbatim: Strings.presetSaveHint).font(.system(size: 11)).foregroundStyle(.secondary)
      Text(verbatim: Strings.presetKept).font(.system(size: 11)).foregroundStyle(.secondary)
    }
  }
}

/// A single line of text that takes the keys itself, as a field does. It is an AppKit field: in
/// a panel that does not activate its application, a SwiftUI field may not take the keyboard.
private struct NameField: NSViewRepresentable {
  @Binding var text: String
  /// Whether the keys are to be in the field.
  let focused: Bool
  let onReturn: () -> Void
  let onCancel: () -> Void
  /// The keys left the field for the windows: down, or up.
  let onMove: (Int) -> Void
  /// Clicked in.
  let onBegin: () -> Void
  /// Given the way to read the name where it is typed, and to know whether an input method is
  /// assembling characters in it.
  let install: (_ read: @escaping () -> String?, _ assembling: @escaping () -> Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(string: text)
    field.isEditable = true
    field.isSelectable = true
    field.placeholderString = Strings.presetNamePlaceholder
    field.font = .systemFont(ofSize: 13)
    field.bezelStyle = .roundedBezel
    field.usesSingleLineMode = true
    field.lineBreakMode = .byTruncatingTail
    field.delegate = context.coordinator
    field.setAccessibilityLabel(Strings.presetName)
    field.setAccessibilityIdentifier("layout.name")
    context.coordinator.field = field
    install(
      { [weak field] in field?.stringValue },
      { [weak field] in (field?.currentEditor() as? NSTextInputClient)?.hasMarkedText() ?? false })
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.parent = self
    // Not while it is being typed in: the text is the field's own then.
    if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    context.coordinator.follow(focused)
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: NameField
    weak var field: NSTextField?

    init(parent: NameField) { self.parent = parent }

    /// The panel model reads the name where it is typed.
    var text: String? { field?.stringValue }

    /// Takes the keyboard for the field, or gives it back to the panel's view.
    func follow(_ focused: Bool) {
      guard let field, let window = field.window else { return }
      if focused {
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
      } else if field.currentEditor() != nil {
        var view = field.superview
        while let current = view, !(current is LayoutPanelHost) { view = current.superview }
        if let host = view as? LayoutPanelHost { window.makeFirstResponder(host) }
      }
    }

    func controlTextDidChange(_ notification: Notification) {
      parent.text = field?.stringValue ?? ""
    }

    func controlTextDidBeginEditing(_ notification: Notification) { parent.onBegin() }

    /// The keys the field would otherwise keep: Return, Escape, the tabs and the arrows.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)): parent.onReturn()
      case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
      case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.moveDown(_:)): parent.onMove(1)
      case #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
      default: return false
      }
      return true
    }
  }
}

/// The page that places a saved layout: the screen with the places of the layout as they stand.
private struct PresetPicture: View {
  let pick: PresetPick
  let screen: ScreenArea
  let application: (String) -> String

  private var preset: LayoutPreset? { pick.inView }

  var body: some View {
    // The screen is drawn with no layout in view as well: the page is one size whether there
    // is a layout or none. Nothing is settled while the list is in view; the places are shown
    // as the layout has them.
    let preset = pick.inView
    let states: [PresetResolution.State] = pick.placing == nil || preset == nil ? [] : pick.resolution
    ScreenPicture(screen: screen) { _, place in
      ForEach(Array((preset?.slots ?? []).enumerated()), id: \.offset) { index, slot in
        let state: PresetResolution.State? = states.indices.contains(index) ? states[index] : nil
        let window = state.flatMap(\.placed).flatMap { key in pick.candidates.first { $0.id == key } }
        PicturePlace(
          rect: place(slot.frame(in: screen.visible)),
          fill: state == nil || window != nil ? Color.accentColor.opacity(0.26) : Color.primary.opacity(0.09),
          line: state == nil || window != nil ? Color.accentColor : Color.orange,
          title: application(slot.application),
          // While the list is in view nothing is being chosen: the place has no note.
          note: window.map { $0.window.title }
            ?? (state.map { $0.candidates.isEmpty ? Strings.presetMissingShort : Strings.presetChooseShort } ?? ""))
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      Text(verbatim: preset.map { Strings.presetSummary($0.name, $0.slots.map { application($0.application) }) } ?? Strings.presetEmpty))
    .accessibilityIdentifier("layout.preview")
  }
}

/// Over the list: the layout in view and what it holds, and what the keys do with it.
private struct PresetHead: View {
  let pick: PresetPick
  let application: (String) -> String

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(verbatim: pick.inView.map { Strings.presetSummary($0.name, $0.slots.map { application($0.application) }) } ?? Strings.presetEmpty)
        .font(.system(size: 12, weight: .medium)).lineLimit(1)
      Text(verbatim: pick.placing == nil ? (pick.presets.isEmpty ? Strings.presetNoneHow : Strings.presetDeleteHint) : Strings.presetApplyHint)
        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("layout.preset.brief")
  }
}

/// The lines of the page under their head: the layouts saved, or, while one is placed, its
/// places and the windows for them. The head carries the name of the list, the way to delete a
/// layout and the arrows that move a list longer than the panel is tall.
@MainActor
private func pickList(_ pick: PresetPick, model: LayoutPanelModel) -> some View {
  let placing = pick.placing != nil
  let rows = pick.rows
  let count = placing ? rows.count : pick.presets.count
  let focused = placing ? (rows.firstIndex(of: pick.row) ?? 0) : pick.focused
  let first = LayoutPanelMetrics.firstRow(focused: focused, count: count, moved: model.scrolled)
  let shown = placing
    ? LayoutPanelMetrics.window(Array(rows.enumerated()), focused: focused, moved: model.scrolled).map(\.element)
    : []
  let presets = LayoutPanelMetrics.window(Array(pick.presets.enumerated()), focused: focused, moved: model.scrolled)
  let head = ListHead(name: {
    panelCaption(placing ? Strings.presetPlaces : Strings.presetSavedList)
      .accessibilityIdentifier(placing ? "layout.places" : "layout.presets")
    if !placing, pick.presets.indices.contains(pick.focused) {
      Button(Strings.delete) { model.askToDelete(pick.focused) }
        .buttonStyle(PanelButtonStyle(radius: 5)).controlSize(.small)
        .accessibilityIdentifier("layout.preset.delete")
    }
  }, first: first, count: count, up: "layout.preset.up", down: "layout.preset.down",
    move: { model.scrolled += $0 })
  return VStack(alignment: .leading, spacing: 5) {
    head
    VStack(alignment: .leading, spacing: LayoutPanelMetrics.listSpacing) {
      if placing {
        ForEach(Array(shown.enumerated()), id: \.offset) { _, row in placeRow(row, pick: pick, model: model) }
      } else {
        ForEach(Array(presets), id: \.offset) { index, preset in
          let deleting: Bool = { if case .deleting(let at) = pick.stage { return at == index }; return false }()
          Line(
            symbol: "circle", title: preset.name,
            detail: Strings.presetHas(preset.slots.count) + " · " + preset.slots.map { model.application($0.application) }.joined(separator: "、"),
            id: "layout.preset.\(index + 1)", taken: pick.focused == index, focused: deleting || pick.focused == index
          ) { model.open(index) }
        }
        if pick.presets.isEmpty { EmptyLine(text: Strings.presetNoneRow, searching: false) }
      }
    }
    .frame(height: LayoutPanelMetrics.listHeight, alignment: .topLeading)
  }
}

/// One line while placing: a place, or a window under it. Coming to a line is choosing it.
@MainActor
private func placeRow(_ row: PresetPick.Row, pick: PresetPick, model: LayoutPanelModel) -> some View {
  let index: Int
  switch row {
  case .slot(let slot), .candidate(let slot, _): index = slot
  }
  let named = pick.preset.flatMap { $0.slots.indices.contains(index) ? model.application($0.slots[index].application) : nil } ?? ""
  let state: PresetResolution.State? = pick.resolution.indices.contains(index) ? pick.resolution[index] : nil
  let window = state.flatMap(\.placed).flatMap { key in pick.candidates.first { $0.id == key } }
  let taken = window != nil
  let on = pick.row == row
  switch row {
  case .slot:
    let detail: String
    switch state {
    case .some(.taken(let key)), .some(.chosen(let key)):
      detail = pick.candidates.first { $0.id == key }.map { $0.window.application + "，" + $0.window.title } ?? ""
    case .some(.ambiguous(let windows)): detail = Strings.presetAmbiguous(windows.count)
    case .some(.missing): detail = Strings.presetMissing
    case nil: detail = ""
    }
    return Line(
      symbol: "circle", title: Strings.presetPlace(index + 1) + " · " + named, detail: detail,
      id: PresetPick.line(of: index, had: state?.placed), taken: taken, focused: on) { model.arrive(at: row) }
  case .candidate(_, let key):
    let candidate = pick.candidates.first { $0.id == key }
    let same = pick.candidates.filter { $0.bundle == candidate?.bundle }.count > 1
    return Line(
      symbol: "macwindow", title: candidate?.window.application ?? "", detail: candidate?.window.title ?? "",
      hint: Strings.layoutPosition + (candidate.map { $0.window.position(in: model.screen.visible) } ?? ""),
      hintShown: same, indented: true, id: "layout.place.\(index + 1).\(key.id)", taken: pick.named[index] == key,
      focused: on) { model.arrive(at: row) }
  }
}

/// The screen as a picture, with where the current window is now, where the choice puts it, and
/// what stands on the other side.
private struct LayoutPreview: View {
  let choice: LayoutChoice<LayoutWindow>
  let current: String
  let before: CGRect
  let screen: ScreenArea
  let available: CGFloat
  let edge: CGFloat

  var body: some View {
    let visible = screen.visible
    let frames = choice.frames(available: available, edge: edge, screen: screen)
    let otherName = choice.other.flatMap { key in choice.candidates.first { $0.key == key }?.application }
    let side = choice.side == .left ? Strings.layoutLeft : Strings.layoutRight
    let summary = Strings.layoutSummary(
      current: current, side: side, share: choice.ratio.share, other: otherName, rest: choice.ratio.rest)
    GeometryReader { proxy in
      let scale = max(0, min(proxy.size.width / visible.width, proxy.size.height / visible.height))
      let place: (CGRect) -> CGRect = { rect in
        CGRect(
          x: (rect.minX - visible.minX) * scale, y: (rect.minY - visible.minY) * scale,
          width: rect.width * scale, height: rect.height * scale)
      }
      let size = CGSize(width: visible.width * scale, height: visible.height * scale)
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(.primary.opacity(0.05))
          .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.12)))
          .frame(width: size.width, height: size.height)
        if before.width > 0, before.height > 0 {
          RoundedRectangle(cornerRadius: 3)
            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .foregroundStyle(.primary.opacity(0.4))
            .frame(width: place(before).width, height: place(before).height)
            .offset(x: place(before).minX, y: place(before).minY)
        }
        if let other = frames.other {
          slot(
            other, in: place, fill: .primary.opacity(0.09), line: .primary.opacity(0.25),
            title: otherName ?? Strings.layoutUnchanged, note: "\(choice.ratio.rest)%")
        }
        if let mine = frames.current {
          slot(
            mine, in: place, fill: Color.accentColor.opacity(0.26), line: Color.accentColor,
            title: current.isEmpty ? Strings.layoutCurrent : current,
            note: (current.isEmpty ? "" : Strings.layoutCurrent + " ") + "\(choice.ratio.share)%")
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .frame(height: LayoutPanelMetrics.previewHeight)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: summary))
    .accessibilityIdentifier("layout.preview")
  }

    /// One side of the screen in the picture, named as far as its width allows.
  private func slot(
    _ rect: CGRect, in place: (CGRect) -> CGRect, fill: Color, line: Color, title: String, note: String
  ) -> some View {
    PicturePlace(rect: place(rect), fill: fill, line: line, title: title, note: note)
  }
}

/// A choice of the panel under the pointer: lit while hovered, as the rows of the launcher are.
/// What it shows of being chosen it draws itself.
struct PanelButtonStyle: ButtonStyle {
  var radius: CGFloat
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(
        RoundedRectangle(cornerRadius: radius, style: .continuous)
          .fill(.primary.opacity(hovered ? 0.06 : 0)))
      .opacity(configuration.isPressed ? 0.75 : 1)
      .onHover { hovered = $0 }
  }
}
