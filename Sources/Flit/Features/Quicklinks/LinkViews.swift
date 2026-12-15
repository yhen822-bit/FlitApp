import SwiftUI

struct LinkForm: View {
  let model: Links
  let original: String?
  let apps: [IndexedApp]
  @State var item: Quicklink
  @State private var error = ""
  var body: some View {
    VStack {
      Form {
        TextField(Strings.name, text: $item.name)
        TextField(Strings.template, text: $item.link)
        Button(Strings.pasteLink) {
          if let text = Board.linkText(Board.current, expected: Board.current.changeCount) {
            item.link = text
          } else {
            error = Strings.clipboardUnavailable
          }
        }
        if let template = try? Template(item.link),
          !template.arguments.isEmpty || template.usesClipboard
        {
          LabeledContent(
            Strings.arguments,
            value: (template.arguments.map(\.name)
              + (template.usesClipboard ? ["{clipboard}"] : [])).joined(separator: " · "))
        }
        Text(#"https://example.org/?q={argument name="关键词"}"#)
          .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        HStack {
          TextField(
            "SF Symbol",
            text: Binding(
              get: { item.iconName ?? "" }, set: { item.iconName = $0.isEmpty ? nil : $0 }))
          Image(systemName: item.iconName ?? "link")
        }
        Picker(Strings.openWith, selection: $item.openWith) {
          Text(Strings.systemDefault).tag(nil as String?)
          ForEach(apps) { app in Text(app.name).tag(Optional(app.id)) }
        }
        Toggle(Strings.hidden, isOn: $item.hidden)
      }.formStyle(.grouped)
      if !error.isEmpty { Text(error).foregroundStyle(.red) }
      HStack {
        Spacer()
        Button(Strings.cancel) { model.cancel() }.keyboardShortcut(.cancelAction)
        Button(Strings.save) {
          item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
          guard (try? item.validate()) != nil else {
            error = Strings.invalidLink
            return
          }
          let rest = model.items.filter { $0.id != original }
          guard !rest.contains(where: { Fuzzy.normalize($0.name) == Fuzzy.normalize(item.name) })
          else {
            error = Strings.duplicateLink
            return
          }
          model.commit(rest + [item], close: true)
        }.keyboardShortcut(.defaultAction).disabled(model.busy)
      }.padding()
    }.frame(width: 520, height: 450)
  }
}

struct LinkSettings: View {
  let state: AppState
  @AppStorage("fetchIcons", store: Preferences.current) var fetch = false
  var body: some View {
    VStack {
      Toggle(Strings.fetchIcons, isOn: $fetch).frame(maxWidth: .infinity, alignment: .leading)
      List(state.links.items) { link in
        HStack {
          Image(systemName: link.iconName ?? "link")
          Text(link.name).lineLimit(1)
          if link.hidden { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
          Spacer()
          Button(Strings.editLink) { state.links.edit(link, apps: state.catalog.apps) }
          Menu {
            ForEach(Array(LinkAction.allCases.dropFirst(3)), id: \.rawValue) { action in
              Button(action.row(link).title) {
                state.links.perform(action, item: link, apps: state.catalog.apps)
              }
            }
          } label: {
            Image(systemName: "ellipsis")
          }.fixedSize()
        }.padding(.vertical, 3)
      }
      HStack {
        Button(Strings.createLink) { state.links.edit(apps: state.catalog.apps) }
        Spacer()
        Button(Strings.importLinks) { state.links.importFile() }
        Button(Strings.exportLinks) { state.links.exportFile() }
      }
    }.disabled(state.links.busy).padding()
  }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? { nil }
}

actor IconLoader {
  static let shared = IconLoader()
  private var cache: [URL: Data] = [:]
  private let session: URLSession
  init(transport: URLProtocol.Type? = nil) {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 5
    if let transport { config.protocolClasses = [transport] }
    session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
  }
  static func site(_ link: String) -> URL? {
    guard link.lowercased().hasPrefix("https://"),
      let end = link.dropFirst(8).firstIndex(where: { "/?#".contains($0) })
        ?? Optional(link.endIndex),
      !link[..<end].contains("{"), var parts = URLComponents(string: String(link[..<end])),
      parts.user == nil, parts.password == nil, parts.host?.isEmpty == false
    else { return nil }
    parts.path = "/favicon.ico"
    return parts.url
  }
  func icon(_ url: URL, enabled: Bool) async -> Data? {
    guard enabled, !Task.isCancelled, Self.site(url.absoluteString) == url else { return nil }
    if let saved = cache[url] { return saved }
    do {
      let (bytes, response) = try await session.bytes(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url else {
        return nil
      }
      var data = Data()
      for try await byte in bytes {
        guard data.count < 256 * 1024, !Task.isCancelled else { return nil }
        data.append(byte)
      }
      if cache.count >= 128 { cache.removeAll() }
      cache[url] = data
      return data
    } catch { return nil }
  }
}

struct SiteIcon: View {
  let url: URL
  @AppStorage("fetchIcons", store: Preferences.current) var fetch = false
  @State private var icon: NSImage?
  var body: some View {
    Group {
      if fetch, let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "link") }
    }.frame(width: 24, height: 24).task(id: fetch ? url : nil) {
      icon = nil
      if let bytes = await IconLoader.shared.icon(url, enabled: fetch), !Task.isCancelled {
        icon = NSImage(data: bytes)
      }
    }
  }
}
