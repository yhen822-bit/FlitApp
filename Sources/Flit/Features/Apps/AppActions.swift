import SwiftUI

enum AppAction: Int, CaseIterable {
  case open, reveal, contents, copyID, copyPath, alias, hide, quit, force, uninstall
  var title: String { Strings.appActions[rawValue] }
  var row: ResultRow {
    let icons = [
      "arrow.up.right", "folder", "shippingbox", "doc.on.doc", "link", "tag",
      "eye.slash", "power", "exclamationmark.triangle", "trash",
    ]
    return ResultRow(
      id: String(rawValue), title: title, subtitle: String(describing: self),
      symbol: icons[rawValue], group: Strings.actions)
  }
}

extension IndexedApp {
  var binding: String { "app:" + id }

  @MainActor var running: NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
      $0.bundleURL?.standardizedFileURL == url && !$0.isTerminated
    }
  }

  @MainActor var actions: [ResultRow] {
    let active = running != nil
    return AppAction.allCases.filter {
      if $0 == .uninstall { return Preferences.testSuite == nil && UninstallPlan.eligible(self) }
      return active || $0.rawValue < AppAction.hide.rawValue
    }.map(\.row)
  }
}

@MainActor
enum Dialog {
  static func message(_ title: String, detail: String = "") {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    NSApp.activate()
    alert.runModal()
  }

  static func confirm(_ title: String, detail: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: Strings.cancel)
    alert.addButton(withTitle: title).hasDestructiveAction = true
    NSApp.activate()
    return alert.runModal() == .alertSecondButtonReturn
  }
}

extension AppCatalog {
  func toggleApplication(_ binding: String) {
    guard let app = apps.first(where: { $0.binding == binding }) else {
      NSSound.beep()
      return
    }
    if let running = app.running, running.isActive && !running.isHidden {
      if !running.hide() { NSSound.beep() }
    } else {
      launch(app, query: "")
    }
  }

  func setEnabled(_ active: Bool, for id: String) {
    if active { ranking.disabled.remove(id) } else { ranking.disabled.insert(id) }
    persist()
  }

  func editAlias(_ app: IndexedApp) {
    let alert = NSAlert()
    alert.messageText = Strings.alias
    alert.informativeText = app.name
    alert.icon = AppIcons.icon(app.url.path)
    let field = NSTextField(string: ranking.aliases[app.id] ?? "")
    field.controlSize = .large
    field.frame.size = NSSize(width: 280, height: 32)
    field.bezelStyle = .roundedBezel
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.addButton(withTitle: Strings.save)
    alert.addButton(withTitle: Strings.cancel)
    NSApp.activate()
    while alert.runModal() == .alertFirstButtonReturn {
      if ranking.alias(field.stringValue, for: app.id) {
        persist()
        return
      }
      alert.informativeText = Strings.invalidAlias
    }
  }

  func perform(_ action: AppAction, on app: IndexedApp, query: String) {
    switch action {
    case .open: launch(app, query: query)
    case .reveal: NSWorkspace.shared.activateFileViewerSelecting([app.url])
    case .contents: NSWorkspace.shared.open(app.url.appending(path: "Contents"))
    case .copyPath, .copyID:
      Board.copy(action == .copyPath ? app.url.path : app.id)
    case .alias: editAlias(app)
    case .hide: app.running?.hide()
    case .quit: app.running?.terminate()
    case .uninstall: uninstall([app])
    case .force:
      if let running = app.running,
        Dialog.confirm(action.title, detail: app.name + "\n" + Strings.forceWarning)
      {
        running.forceTerminate()
      }
    }
  }
}

struct AppSettings: View {
  let catalog: AppCatalog
  let keys: Hotkeys
  @State private var selection = Set<String>()
  @State private var query = ""
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField(Strings.searchApps, text: $query).textFieldStyle(.plain)
          if !query.isEmpty {
            Button {
              query = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain).accessibilityLabel(Strings.clear)
          }
        }.padding(.horizontal, 12).frame(height: 34).insetSurface(17)
        Button(Strings.uninstall, role: .destructive) {
          catalog.uninstall(catalog.apps.filter { selection.contains($0.id) })
        }.disabled(
          Preferences.testSuite != nil || selection.isEmpty
            || catalog.apps.contains { selection.contains($0.id) && !UninstallPlan.eligible($0) })
        Button(Strings.resetRank) {
          catalog.ranking.history.removeAll()
          catalog.persist()
        }
      }
      Text(Strings.appKeyHint).font(.callout).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      let filtered = catalog.apps.filter {
        query.isEmpty || $0.terms.contains { $0.contains(Fuzzy.normalize(query)) }
      }
      let missing = keys.values.keys.filter { name in
        name.hasPrefix("app:") && !catalog.apps.contains { $0.binding == name }
      }
      ForEach(missing.sorted(), id: \.self) { name in
        ShortcutRow(
          keys: keys, name: name, title: Strings.missingApp + " · " + name.dropFirst(4),
          initial: nil)
      }
      List(filtered, selection: $selection) { app in
        HStack {
          Toggle(
            app.name,
            isOn: Binding(
              get: { !catalog.ranking.disabled.contains(app.id) },
              set: { active in
                catalog.setEnabled(active, for: app.id)
              })
          ).toggleStyle(.checkbox).labelsHidden()
          Image(nsImage: AppIcons.icon(app.url.path)).resizable().frame(width: 30, height: 30)
          Text(app.name).fontWeight(.medium).lineLimit(1).help(app.url.path)
          Spacer()
          ShortcutRow(keys: keys, name: app.binding, title: "", initial: nil)
            .fixedSize().accessibilityLabel(app.name + Strings.shortcuts)
          Button {
            catalog.editAlias(app)
          } label: {
            if let alias = catalog.ranking.aliases[app.id] {
              KeyCap(alias)
            } else {
              Image(systemName: "tag").foregroundStyle(.secondary).frame(width: 26, height: 26)
                .contentShape(Rectangle())
            }
          }.buttonStyle(.plain).help(Strings.alias).accessibilityLabel(Strings.alias)
        }.padding(.vertical, 4).tag(app.id)
      }.listStyle(.inset).insetSurface().onChange(of: query) { selection.removeAll() }
        .overlay {
          if filtered.isEmpty { EmptyResults(symbol: "magnifyingglass", title: Strings.empty) }
        }
      HStack {
        SectionTitle(text: Strings.directories, symbol: "folder")
        Spacer()
        Button(Strings.addFolder) {
          let picker = NSOpenPanel()
          picker.canChooseDirectories = true
          picker.canChooseFiles = false
          if picker.runModal() == .OK, let path = picker.url?.path, !catalog.extra.contains(path) {
            catalog.setDirectories(catalog.extra + [path])
          }
        }
      }
      if !catalog.extra.isEmpty {
        ScrollView {
          ForEach(catalog.extra, id: \.self) { path in
            HStack {
              Text(path).lineLimit(1).truncationMode(.middle)
              Spacer()
              Button(Strings.remove) { catalog.setDirectories(catalog.extra.filter { $0 != path }) }
            }
          }
        }.frame(maxHeight: 80)
      }
    }.padding(22)
  }
}
