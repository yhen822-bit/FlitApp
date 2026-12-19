import SwiftUI
import UniformTypeIdentifiers

extension NSWorkspace {
  @MainActor func openLink(_ url: URL, with application: URL?, success: @escaping () -> Void = {}) {
    if let application {
      Task {
        do {
          _ = try await self.open(
            [url], withApplicationAt: application, configuration: .init())
          success()
        } catch { Dialog.message(Strings.openLinkFailed) }
      }
    } else if urlForApplication(toOpen: url) == nil || !open(url) {
      Dialog.message(Strings.openLinkFailed)
    } else { success() }
  }
}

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

// Publish the visible rows, shortcuts and parsed templates together. A keystroke
// must never parse a link, resolve a file URL or prepare a site's icon URL.
struct LinkIndex: Sendable {
  struct Entry: Sendable {
    let item: Quicklink
    let template: Template?
  }

  let items: [Quicklink]
  private(set) var rows: [ResultRow] = []
  private(set) var selectionLinks: [(SelectionServicesWeb.Grant, String)] = []
  private(set) var entries: [String: Entry] = [:]
  private var codes: [String: Int] = [:]

  init(_ items: [Quicklink]) {
    self.items = items
    for item in items where !item.hidden {
      if let grant = SelectionServicesWeb.Grant(item) { selectionLinks.append((grant, item.link)) }
      let code = item.codeKey
      var row = ResultRow(
        id: "link:" + item.id, title: item.name, subtitle: Strings.links,
        symbol: item.iconName ?? "link", group: Strings.links, alias: code)
      if item.iconName == nil { row.site = IconLoader.site(item.link) }
      guard entries[row.id] == nil else { continue }
      entries[row.id] = Entry(item: item, template: try? Template(item.link))
      if let code, codes[code] == nil { codes[code] = rows.count }
      rows.append(row)
    }
  }

  func match(_ query: String) -> ResultRow? {
    codes[Fuzzy.normalize(query)].map { rows[$0] }
  }
}

@MainActor @Observable
final class Links {
  weak var catalog: AppCatalog?
  var aliases: Set<String> { catalog.map { Set($0.ranking.aliases.values) } ?? [] }
  var selectionChanged: (() -> Void)?
  private(set) var index = LinkIndex([]) { didSet { selectionChanged?() } }
  var items: [Quicklink] {
    get { index.items }
    // In-memory fixtures. Persistent changes always prepare the index off the main actor.
    set { index = LinkIndex(newValue) }
  }
  var changed: (() -> Void)?
  private let writes: PendingWrites
  init(writes: PendingWrites = PendingWrites()) { self.writes = writes }
  private var store: Storage?
  var editing: Bool { editor?.isVisible == true }
  private var editor: NSWindow?
  private(set) var busy = false

  func match(_ query: String) -> ResultRow? { index.match(query) }
  var rows: [ResultRow] { index.rows }

  func attach(_ storage: Storage) async throws {
    let saved = try await storage.load(Quicklink.self, scope: "links")
    index = await Task.detached {
      LinkIndex(saved.values.sorted { $0.name < $1.name })
    }.value
    store = storage
    changed?()
  }

  func commit(_ list: [Quicklink], close: Bool = false, success: @escaping () -> Void = {}) {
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
        index = await Task.detached {
          LinkIndex(list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }.value
        if close { editor?.close() }
        success()
        changed?()
      } catch { Dialog.message(Strings.saveFailed) }
    }
  }

  func edit(_ item: Quicklink? = nil, apps: [IndexedApp], success: @escaping () -> Void = {}) {
    if let editor, editor.isVisible {
      NSApp.activate()
      editor.makeKeyAndOrderFront(nil)
      return
    }
    let view = LinkForm(model: self, original: item?.id, apps: apps, item: item ?? Quicklink(), success: success)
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

  func open(_ url: URL, with bundle: String?, choose: Bool, success: @escaping () -> Void = {}) {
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
    workspace.openLink(url, with: application, success: success)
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
