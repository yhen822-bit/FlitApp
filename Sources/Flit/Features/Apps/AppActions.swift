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
  func setEnabled(_ active: Bool, for id: String) {
    if active { ranking.disabled.remove(id) } else { ranking.disabled.insert(id) }
    persist()
  }

  func editAlias(_ app: IndexedApp) {
    let alert = NSAlert()
    alert.messageText = Strings.alias
    alert.informativeText = app.name
    let field = NSTextField(string: ranking.aliases[app.id] ?? "")
    field.frame.size = NSSize(width: 260, height: 24)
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
  @State private var selection = Set<String>()
  @State private var query = ""
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        TextField(Strings.searchApps, text: $query).textFieldStyle(.roundedBorder)
        Button(Strings.uninstall) {
          catalog.uninstall(catalog.apps.filter { selection.contains($0.id) })
        }.disabled(
          Preferences.testSuite != nil || selection.isEmpty
            || catalog.apps.contains { selection.contains($0.id) && !UninstallPlan.eligible($0) })
        Button(Strings.resetRank) {
          catalog.ranking.history.removeAll()
          catalog.persist()
        }
      }
      List(
        catalog.apps.filter {
          query.isEmpty || $0.terms.contains { $0.contains(Fuzzy.normalize(query)) }
        }, selection: $selection
      ) { app in
        HStack {
          Toggle(
            app.name,
            isOn: Binding(
              get: { !catalog.ranking.disabled.contains(app.id) },
              set: { active in
                catalog.setEnabled(active, for: app.id)
              })
          ).toggleStyle(.checkbox).labelsHidden()
          Image(nsImage: AppIcons.icon(app.url.path)).resizable().frame(width: 24, height: 24)
          Text(app.name).lineLimit(1).help(app.url.path)
          Spacer()
          Button(catalog.ranking.aliases[app.id] ?? Strings.alias) { catalog.editAlias(app) }
        }.padding(.vertical, 3).tag(app.id)
      }.border(Color.secondary.opacity(0.2)).onChange(of: query) { selection.removeAll() }
      HStack {
        Text(Strings.directories).font(.headline)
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
    }.padding()
  }
}
