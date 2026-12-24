import Combine
import SwiftUI

@MainActor @Observable
final class AppState {
  let awake: AwakeSession
  let commands = LauncherCommands()
  // A test or preview supplies an updater on private preferences.
  var updates = Updates()
  // Re-selecting either destination must scroll even when the page is already open.
  var settingsPage = SettingsPage.general {
    didSet { settingsRequest = UUID() }
  }
  private(set) var settingsRequest = UUID()
  var storage: Storage?
  var storageFailed = false
  /// Starts or stops the watcher of drags; set once the launcher exists.
  var snappingRefresh: (() -> Void)?
  let writes = PendingWrites()
  let catalog: AppCatalog
  let links: Links
  // A test or preview supplies an index over a synthetic Chrome directory.
  var bookmarks = Bookmarks()
  init(awake: AwakeSession = AwakeSession()) {
    self.awake = awake
    catalog = AppCatalog(writes: writes)
    links = Links(writes: writes)
    links.catalog = catalog
    catalog.links = links
  }
  let shots = ScreenshotController()
  let clipboard = Clipboard()
  // Off by default and inert until the user enables it in Settings.
  let selectionBar = SelectionBarController()
  let keys = Hotkeys { CarbonRegistry.shared.replace($0, $1) }
}

enum SettingsPage: CaseIterable, Identifiable {
  case general, updates, launcher, apps, clipboard, capture, selectionBar, links, windows
  // Keep the old update route as a deep link into General.
  static let sidebar = allCases.filter { $0 != .updates }
  var selection: Self { self == .updates ? .general : self }
  var id: Self { self }
  var label: (name: String, symbol: String) {
    switch self {
    case .general, .updates: (Strings.general, "gearshape.fill")
    case .apps: (Strings.apps, "square.grid.2x2.fill")
    case .clipboard: (Strings.clips, "clipboard.fill")
    case .links: (Strings.links, "link")
    case .launcher: (Strings.launcherSection, "magnifyingglass")
    case .capture: (Strings.capture, "viewfinder")
    case .selectionBar: (Strings.selectionBar, "text.cursor")
    case .windows: (Strings.window, "macwindow")
    }
  }
}

struct SettingsView: View {
  let state: AppState
  @AppStorage("compact") var compact = false
  @AppStorage("edge") var edge = 0
  @AppStorage("gap") var gap = 0
  @AppStorage(WindowWidths.sideKey) private var side = WindowWidths.side.stored
  @AppStorage(WindowWidths.centerKey) private var center = WindowWidths.center.stored
  @AppStorage("animate") var animate = false
  @AppStorage(DragSnapping.key) var snapDragging = false
  @AppStorage("screen") var screen = 0
  @State private var hovered: SettingsPage?
  @State private var presets: [LayoutPreset] = []

  var body: some View {
    HStack(spacing: 0) {
      sidebar
      VStack(alignment: .leading, spacing: 0) {
        Text(state.settingsPage.label.name)
          .font(.system(size: 22, weight: .semibold)).accessibilityAddTraits(.isHeader)
          .padding(.horizontal, 23).padding(.top, 18).padding(.bottom, 4)
        Group {
          switch state.settingsPage {
          case .general, .updates: general
          case .clipboard: ClipboardSettings(model: state.clipboard, keys: state.keys)
          case .links: LinkSettings(state: state)
          case .apps: AppSettings(catalog: state.catalog, keys: state.keys)
          case .windows: windows
          case .launcher: launchOptions
          case .capture: captureOptions
          case .selectionBar: SelectionSettingsView(controller: state.selectionBar, keys: state.keys)
          }
        }.scrollContentBackground(.hidden)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
      if state.keys.recording != nil { state.keys.cancel() }
    }
    .padding(10)
    .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
    .frame(minWidth: 720, idealWidth: 812, minHeight: 510, idealHeight: 604)
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
        Text("Flit").font(.system(size: 19, weight: .semibold, design: .rounded))
      }.padding(.horizontal, 5).padding(.vertical, 10)
      ForEach(SettingsPage.sidebar) { page in
        if page == .launcher {
          Divider().padding(.vertical, 5)
          Text(Strings.features).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.leading, 12)
        }
        let selected = state.settingsPage.selection == page
        Button {
          state.settingsPage = page
        } label: {
          HStack(spacing: 10) {
            Image(systemName: page.label.symbol)
              .font(.system(size: 15, weight: .medium))
              .foregroundStyle(selected ? Color.accentColor : Color.primary)
              .frame(width: 22)
            Text(page.label.name).font(.system(size: 14, weight: selected ? .semibold : .regular))
            Spacer()
          }.padding(.horizontal, 12).frame(height: 37)
            .background(ChoiceSurface(selected: selected, hovered: hovered == page))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
          .accessibilityLabel(page.label.name)
          .accessibilityAddTraits(selected ? .isSelected : [])
          .onHover { inside in hovered = inside ? page : nil }
      }
      Spacer()
      Divider().padding(.horizontal, 8)
      HStack {
        Circle().fill(state.storageFailed ? Color.red : state.storage == nil ? .orange : .green)
          .frame(width: 7, height: 7)
        Text(
          state.storageFailed
            ? Strings.storage : state.storage == nil ? Strings.loading : Strings.ready)
        Spacer()
        if state.settingsPage.selection != .general {
          Text(state.updates.current).monospacedDigit().help(Strings.version)
        }
      }.font(.caption).foregroundStyle(.secondary).padding(10)
    }.padding(10).frame(width: 191)
      .flitGlass(radius: 22)
  }

  private var general: some View {
    GeometryReader { viewport in
      ScrollViewReader { proxy in
        let revealUpdates = {
          if state.settingsPage == .updates { proxy.scrollTo(SettingsPage.updates, anchor: .top) }
        }
        generalForm(height: viewport.size.height, notesResized: revealUpdates)
          .onChange(of: state.settingsRequest, initial: true) {
            if state.settingsPage == .general {
              // Align the short first section to the bottom to include the form's top inset.
              proxy.scrollTo(SettingsPage.general, anchor: .bottom)
            } else {
              revealUpdates()
            }
          }
          // Wait for the form's clip view to adopt its new height before scrolling.
          .task(id: viewport.size) {
            await Task.yield()
            if !Task.isCancelled { revealUpdates() }
          }
      }
    }
  }

  private func generalForm(height: CGFloat, notesResized: @escaping () -> Void) -> some View {
    Form {
      Section(Strings.startup, symbol: "power") {
        LoginItemControl()
      }.id(SettingsPage.general)
      Section(Strings.permissions, symbol: "hand.raised") {
        let access = state.clipboard.permissions
        VStack(spacing: 12) {
          permission(Strings.accessibility, access.accessibility)
          permission(Strings.postEvents, access.postEvents)
        }
        .onAppear { access.refresh() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
          access.refresh()
        }
        // Granted while these settings are open: the watcher of drags follows at once.
        .onChange(of: access.accessibility, initial: false) { _, _ in state.snappingRefresh?() }
        VStack(alignment: .leading, spacing: 8) {
          if !access.accessibility || !access.postEvents {
            Text(Strings.permissionHint).font(.callout).foregroundStyle(.secondary)
          }
          if !access.postEvents {
            Text(Strings.retryHint).font(.callout).fixedSize(horizontal: false, vertical: true)
          }
          HStack {
            if !access.postEvents && !access.requested {
              Button(Strings.requestPaste) { access.requestPaste() }
            }
            Button(Strings.recheck) { access.refresh() }
            Button(Strings.systemSettings) { ControlSettings.open() }
          }
        }
      }
      if state.storageFailed {
        Label(Strings.failed, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
      }
      Section {
        // Reserve space for the cancel control and wrapped verification status.
        UpdateSettings(model: state.updates, notesHeight: min(240, max(72, height - 368)),
          notesResized: notesResized) {
          state.settingsPage = .updates
          state.updates.check()
        }
      } header: {
        HStack {
          SectionTitle(text: Updates.title, symbol: "arrow.triangle.2.circlepath")
          Spacer()
          Text("当前版本 " + state.updates.current).monospacedDigit().foregroundStyle(.secondary)
        }
      }.id(SettingsPage.updates)
    }.formStyle(.grouped)
  }

  private func spacing(_ name: String, value: Binding<Int>) -> some View {
    LabeledContent(name) {
      Text("\(value.wrappedValue) pt").monospacedDigit().foregroundStyle(.secondary)
      Stepper(name, value: value, in: 0...60).labelsHidden()
    }
  }

  private func permission(_ title: String, _ granted: Bool) -> some View {
    LabeledContent(title) {
      Label {
        Text(granted ? Strings.enabled : Strings.disabled).foregroundStyle(.primary)
      } icon: {
        Image(systemName: granted ? "checkmark.circle.fill" : "minus.circle")
          .foregroundStyle(granted ? Color.green : .secondary)
      }
    }
  }

  private var launchOptions: some View {
    Form {
      Section {
        ShortcutRow(keys: state.keys, name: "launcher", title: Strings.launcher, initial: .launcher)
      } footer: {
        Text(Strings.keyboardHint)
      }
      Section(Strings.launcherSection, symbol: "magnifyingglass") {
        Toggle(Strings.compact, isOn: $compact)
        Picker(Strings.screen, selection: $screen) {
          ForEach(Strings.screens.indices, id: \.self) { Text(Strings.screens[$0]).tag($0) }
        }
      }
      Section(Strings.smartRanking, symbol: "sparkles") {
        Toggle(Strings.smartRanking, isOn: Binding(
          get: { state.catalog.ranking.smart.enabled },
          set: { state.catalog.configureLearning(enabled: $0) }))
        Button(Strings.clearLearning) {
          state.catalog.configureLearning(enabled: state.catalog.ranking.smart.enabled, clear: true)
        }
        Text(Strings.learningHint).font(.caption).foregroundStyle(.secondary)
      }
      LauncherLayoutSection()
      LauncherBookmarkSection(bookmarks: state.bookmarks)
      LauncherVisibilitySection(commands: state.commands)
    }.formStyle(.grouped)
  }

  /// Deletes a saved layout here and now; the panel of layouts offers the same.
  private func remove(_ preset: LayoutPreset) {
    do {
      try LayoutPresetStore.save(presets.filter { $0.id != preset.id }, to: Preferences.current)
    } catch {
      presets = LayoutPresetStore.load(Preferences.current)
    }
  }

  private var captureOptions: some View {
    Form {
      Section {
        ShortcutRow(keys: state.keys, name: "capture", title: Strings.takeShot, initial: nil)
        HStack {
          Button(Strings.takeShot) { state.shots.start() }
          Button(Strings.editPNG) { state.shots.openImage() }
        }
      } footer: {
        Text(Strings.captureHint)
      }
      Section(Strings.permissions, symbol: "hand.raised") {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
          permission(Strings.screenAccess, CGPreflightScreenCaptureAccess())
        }
        Button(Strings.systemSettings) { state.shots.openPrivacy() }
      }
    }.formStyle(.grouped)
  }

  private func shortcut(_ command: WindowCommand) -> ShortcutRow {
    var title = command.title
    if command.cycles {
      let widths = command == .fixedCenter
        ? WindowWidths(stored: center, fallback: .center)
        : WindowWidths(stored: side, fallback: .side)
      title += "  " + widths.sequence
    }
    return ShortcutRow(keys: state.keys, name: command.id, title: title, initial: nil)
  }

  private var windows: some View {
    Form {
      Section(Strings.window, symbol: "macwindow") {
        spacing(Strings.edge, value: $edge)
        spacing(Strings.gap, value: $gap)
        Toggle(Strings.animate, isOn: $animate)
      }
      Section {
        Toggle(Strings.snapDragging, isOn: $snapDragging).accessibilityIdentifier("settings.snap")
      } footer: {
        Text(Strings.snapDraggingHint)
      }
      Section(Strings.widthCycle, symbol: "arrow.left.and.right") {
        WidthEditor(title: Strings.sideWidths, stored: $side, fallback: .side)
        WidthEditor(title: Strings.centerWidths, stored: $center, fallback: .center)
      } footer: {
        Text(Strings.widthHint)
      }
      Section {
        if presets.isEmpty {
          Text(Strings.presetEmpty).foregroundStyle(.secondary)
        }
        ForEach(presets) { preset in
          LabeledContent {
            Button(Strings.delete) { remove(preset) }
              .accessibilityIdentifier("settings.preset.delete.\(preset.name)")
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: preset.name)
              Text(verbatim: Strings.presetHas(preset.slots.count) + " · " + preset.slots.map(\.application).joined(separator: "、"))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          .accessibilityElement(children: .combine)
        }
      } header: {
        SectionTitle(text: Strings.presetSection, symbol: "square.on.square.dashed")
      } footer: {
        Text(Strings.presetSectionHint)
      }
      .onAppear { presets = LayoutPresetStore.load(Preferences.current) }
      // Any change of the preferences: a layout is saved through another object of the suite.
      .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
        presets = LayoutPresetStore.load(Preferences.current)
      }
      Section(Strings.shortcuts, symbol: "keyboard") {
        ForEach(WindowCommand.allCases, id: \.id, content: shortcut)
      }
      let bound = WindowCommand.legacy.filter { state.keys.values[$0.id] != nil }
      if !bound.isEmpty {
        Section(Strings.legacyLayouts) {
          ForEach(bound, id: \.id, content: shortcut)
        }
      }
    }.formStyle(.grouped)
  }
}

private struct WidthEditor: View {
  let title: String
  @Binding var stored: String
  let fallback: WindowWidths
  @State private var draft: [String]?

  var body: some View {
    let current = WindowWidths(stored: stored, fallback: fallback)
    let fields = Binding(get: { draft ?? current.fields }, set: { draft = $0 })
    let parsed = WindowWidths(fields.wrappedValue)
    VStack(alignment: .leading) {
      HStack(spacing: 8) {
        Text(title)
        Spacer()
        ForEach(0..<3, id: \.self) { index in
          if index > 0 { Image(systemName: "arrow.right").foregroundStyle(.secondary) }
          HStack(spacing: 2) {
            TextField("", text: fields[index])
              .labelsHidden()
              .accessibilityLabel(title + Strings.widthSteps[index])
              .textFieldStyle(.roundedBorder).multilineTextAlignment(.center)
              .frame(width: 50)
            Text("%").foregroundStyle(.secondary)
          }
        }
        Button(Strings.save) {
          if let parsed { stored = parsed.stored; draft = nil }
        }.disabled(parsed == nil || parsed == current)
        Button(Strings.reset) {
          stored = fallback.stored
          draft = nil
        }.disabled(stored == fallback.stored && draft == nil)
      }.controlSize(.small)
      if parsed == nil { Text(Strings.widthError).font(.caption).foregroundStyle(.red) }
    }
  }
}

struct LauncherBookmarkSection: View {
  let bookmarks: Bookmarks

  var body: some View {
    Section(Strings.chromeBookmarks, symbol: "bookmark") {
      Toggle(
        Strings.searchBookmarks,
        isOn: Binding(get: { bookmarks.enabled }, set: { bookmarks.setEnabled($0) }))
      // On until the user turns it off, which is the choice of a launch that reads; a
      // session that waits shows why below.
      Toggle(
        Strings.bookmarkOnDemand,
        isOn: Binding(get: { bookmarks.onDemand }, set: { bookmarks.setOnDemand($0) }))
      LabeledContent(Strings.bookmarkIndex) {
        Text(bookmarks.statusText).foregroundStyle(.secondary)
          .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
      }
      if bookmarks.enabled || bookmarks.manual {
        HStack {
          Text(bookmarks.manual ? Strings.bookmarkManual : Strings.bookmarkAutomatic)
          Spacer()
          if bookmarks.manual {
            Button(Strings.bookmarkReset) { Task { await bookmarks.selectFolder(nil) } }
          }
          if bookmarks.enabled && bookmarks.issue == .denied {
            Button(Strings.bookmarkAuthorize) {
              Task { await bookmarks.authorize { await chooseFolder(at: $0) } }
            }.disabled(bookmarks.running || bookmarks.authorizing)
          } else if bookmarks.enabled && bookmarks.offersFallback {
            Button(Strings.bookmarkSelect) {
              Task {
                if let folder = await chooseFolder(at: nil) { await bookmarks.selectFolder(folder) }
              }
            }
          }
          Button(bookmarks.running ? Strings.bookmarkScanning : Strings.bookmarkRescan) {
            Task { await bookmarks.refresh(force: true) }
          }.disabled(!bookmarks.enabled || bookmarks.running)
        }.controlSize(.small)
      }
      if let error = bookmarks.selectionError {
        Text(error.message).foregroundStyle(.red)
      }
    } footer: {
      VStack(alignment: .leading, spacing: 4) {
        if bookmarks.issue == .denied {
          Text(bookmarks.rootDenied ? Strings.bookmarkDeniedHint : Strings.bookmarkPartialDeniedHint)
        } else if bookmarks.enabled && bookmarks.status == .waiting { Text(Strings.bookmarkOnDemandHint) }
        else if bookmarks.enabled && bookmarks.offersFallback { Text(Strings.bookmarkFallback) }
        else if !bookmarks.enabled {
          // What turning the search on does depends on whether a launch reads.
          Text(bookmarks.onDemand ? Strings.bookmarkOnDemandAccessHint : Strings.bookmarkAccessHint)
        }
        // Never told how a launch reads: it waits, and only the switch turned off changes that.
        if bookmarks.enabled && !bookmarks.onDemandChosen { Text(Strings.bookmarkUnchosenHint) }
        Text(Strings.bookmarksHint)
      }
    }
  }

  private func chooseFolder(at target: URL?) async -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = false
    panel.canCreateDirectories = false
    if let target {
      panel.directoryURL = target
      panel.prompt = Strings.bookmarkConfirm
      panel.message = Strings.bookmarkConfirmHint
    } else {
      panel.message = Strings.bookmarkFallback
    }
    return await panel.begin() == .OK ? panel.url : nil
  }
}

struct LauncherVisibilitySection: View {
  let commands: LauncherCommands

  var body: some View {
    Section(Strings.showInLauncher, symbol: "command") {
      ForEach(LauncherFeature.allCases, id: \.self) { feature in
        Toggle(isOn: Binding(
          get: { commands.visibility(feature) != .hidden },
          set: { commands.setVisible($0, for: feature) }
        )) {
          Text(feature.title)
          if commands.visibility(feature) == .mixed {
            Text(Strings.partialVisibility).font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .toggleStyle(.switch)
      }
    } footer: {
      Text(Strings.commandVisibilityHint)
    }
  }
}
