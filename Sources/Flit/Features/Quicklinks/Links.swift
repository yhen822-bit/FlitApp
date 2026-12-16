import SwiftUI
import UniformTypeIdentifiers

extension ResultRow {
  static let create = ResultRow(
    id: "create", title: Strings.createLink, subtitle: "Create Quicklink",
    symbol: "link.badge.plus", group: Strings.commands)
}

enum LinkAction: Int, CaseIterable {
  case open, choose, edit, duplicate, copyURL, copyName, toggle, delete
  func row(_ item: Quicklink) -> ResultRow {
    let title = self == .toggle && item.hidden ? Strings.visible : Strings.linkActions[rawValue]
    let symbols = [
      "arrow.up.right", "macwindow", "pencil", "plus.square", "link", "character", "eye.slash",
      "trash",
    ]
    return ResultRow(
      id: String(rawValue), title: title, subtitle: String(describing: self),
      symbol: symbols[rawValue], group: Strings.actions)
  }
}

@MainActor @Observable
final class Links {
  weak var catalog: AppCatalog?
  var aliases: Set<String> { catalog.map { Set($0.ranking.aliases.values) } ?? [] }
  var items: [Quicklink] = []
  var changed: (() -> Void)?
  private let writes: PendingWrites
  init(writes: PendingWrites = PendingWrites()) { self.writes = writes }
  private var store: Storage?
  var editing: Bool { editor?.isVisible == true }
  private var editor: NSWindow?
  private(set) var busy = false

  func match(_ query: String) -> ResultRow? {
    let key = Fuzzy.normalize(query)
    return items.first { !$0.hidden && $0.codeKey == key }.map(row)
  }

  var rows: [ResultRow] { items.filter { !$0.hidden }.map(row) }

  private func row(_ item: Quicklink) -> ResultRow {
    var row = ResultRow(
      id: "link:" + item.id, title: item.name, subtitle: Strings.links,
      symbol: item.iconName ?? "link", group: Strings.links, alias: item.codeKey)
    if item.iconName == nil { row.site = IconLoader.site(item.link) }
    return row
  }

  func attach(_ storage: Storage) async throws {
    items = try await storage.load(Quicklink.self, scope: "links").values.sorted {
      $0.name < $1.name
    }
    store = storage
  }

  func commit(_ list: [Quicklink], close: Bool = false) {
    guard let store, !busy else {
      Dialog.message(Strings.saveFailed)
      return
    }
    busy = true
    let old = Set(items.map(\.id))
    writes.submit { [self] in
      defer { busy = false }
      do {
        let values = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        try await store.save(values, scope: "links", deleting: Array(old.subtracting(values.keys)))
        items = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if close { editor?.close() }
        changed?()
      } catch { Dialog.message(Strings.saveFailed) }
    }
  }

  func edit(_ item: Quicklink? = nil, apps: [IndexedApp]) {
    if let editor, editor.isVisible {
      NSApp.activate()
      editor.makeKeyAndOrderFront(nil)
      return
    }
    let view = LinkForm(model: self, original: item?.id, apps: apps, item: item ?? Quicklink())
    let window = NSWindow(contentViewController: NSHostingController(rootView: view))
    window.title = item == nil ? Strings.createLink : Strings.editLink
    window.styleMask = [.titled, .closable]
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.center()
    editor = window
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }

  func cancel() { editor?.close() }

  func perform(_ action: LinkAction, item: Quicklink, apps: [IndexedApp]) {
    switch action {
    case .edit: edit(item, apps: apps)
    case .duplicate:
      var copy = item
      copy.shortcode = nil
      if let list = try? LinkArchive(items: [copy]).merging(into: items) { commit(list) }
    case .delete:
      if Dialog.confirm(Strings.delete, detail: item.name) {
        commit(items.filter { $0.id != item.id })
      }
    case .copyName, .copyURL:
      Board.copy(action == .copyName ? item.name : item.link)
    case .toggle:
      var next = items
      if let i = next.firstIndex(of: item) {
        next[i].hidden.toggle()
        commit(next)
      }
    case .open, .choose: break
    }
  }

  func open(_ url: URL, with bundle: String?, choose: Bool) {
    var application: URL?
    let workspace = NSWorkspace.shared
    if choose {
      NSApp.activate()
      let picker = NSOpenPanel()
      picker.allowedContentTypes = [.application]
      picker.directoryURL = URL(fileURLWithPath: "/Applications")
      guard picker.runModal() == .OK else { return }
      application = picker.url
    } else if let bundle {
      application = workspace.urlForApplication(withBundleIdentifier: bundle)
      guard application != nil else {
        Dialog.message(Strings.openLinkFailed)
        return
      }
    }
    if let application {
      Task {
        do {
          _ = try await workspace.open(
            [url], withApplicationAt: application, configuration: .init())
        } catch { Dialog.message(Strings.openLinkFailed) }
      }
    } else if workspace.urlForApplication(toOpen: url) == nil || !workspace.open(url) {
      Dialog.message(Strings.openLinkFailed)
    }
  }

  func importFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let url = panel.url, !busy else { return }
    busy = true
    writes.submit { [self] in
      do {
        let next = try await Task.detached { [items, aliases] in
          let archive = try JSONDecoder().decode(LinkArchive.self, from: Data(contentsOf: url))
          return try archive.merging(into: items, aliases: aliases)
        }.value
        busy = false
        commit(next)
      } catch LinkError.duplicate {
        busy = false
        Dialog.message(Strings.codeConflict)
      } catch {
        busy = false
        Dialog.message(Strings.importFailed)
      }
    }
  }

  func exportFile() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Flit.json"
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    writes.submit { [items] in
      do {
        try await Task.detached { [items] in
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
          try encoder.encode(LinkArchive(items: items)).write(to: url, options: .atomic)
        }.value
      } catch { Dialog.message(Strings.saveFailed) }
    }
  }
}
