import SwiftUI

extension Transfer {
  static func notes(for tag: String) async throws -> String {
    let location = base + "tag/" + tag
    guard try Self.tag(from: location) == tag, let url = URL(string: location) else {
      throw UpdateFailure.release
    }
    let config = configuration
    config.timeoutIntervalForResource = 15
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url, timeoutInterval: 10)
    request.setValue("Flit-Updater", forHTTPHeaderField: "User-Agent")
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw UpdateFailure.network }
    try validateNotes(http, url: url)
    var data = Data()
    for try await byte in bytes {
      guard data.count < 2_000_000 else { throw UpdateFailure.release }
      data.append(byte)
    }
    try Task.checkCancellation()
    return try parseNotes(data, url: url)
  }

  static func validateNotes(_ response: HTTPURLResponse, url: URL) throws {
    guard response.url == url, response.statusCode == 200, response.mimeType == "text/html"
    else { throw UpdateFailure.network }
  }

  static func parseNotes(_ data: Data, url: URL) throws -> String {
    guard let html = String(data: data, encoding: .utf8) else { throw UpdateFailure.release }
    // Read only the release body. Never render the document or resolve external resources.
    let page = try XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    let canonical = try page.nodes(forXPath: "//meta[@property='og:url']/@content").first?.stringValue
    let bodies = try page.nodes(forXPath: "//div[@data-test-selector='body-content']")
    guard canonical == url.path || canonical == url.absoluteString, bodies.count == 1 else {
      throw UpdateFailure.release
    }
    var result = ""
    func line() {
      if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
    }
    let blocks: Set<String> = ["p", "pre", "div", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "tr"]
    func append(_ node: XMLNode) {
      if node.kind == .text {
        var text = node.stringValue ?? ""
        if result.hasSuffix("\n") && text.hasPrefix("\n") { text.removeFirst() }
        result += text
        return
      }
      guard node.kind == .element, let name = node.name else { return }
      switch name {
      case "script", "style", "img", "svg", "iframe", "video", "audio", "object": return
      case "br":
        result += "\n"
        return
      case "li":
        line()
        result += "• "
      case _ where blocks.contains(name):
        if !result.hasSuffix("• ") { line() }
      case "td", "th": result += "  "
      default: break
      }
      node.children?.forEach(append)
      if name == "li" || blocks.contains(name) { line() }
    }
    append(bodies[0])
    let body = result.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !body.isEmpty else { throw UpdateFailure.unavailable }
    return body
  }
}

@MainActor @Observable
final class ReleaseNotes {
  enum State: Equatable {
    case loading, ready(String), unavailable, failed
  }

  private var cache = [String: String]()
  private var request = UUID()
  private var failure: (tag: String, state: State)?

  func state(for tag: String) -> State {
    if let text = cache[tag] { return .ready(text) }
    if let failure, failure.tag == tag { return failure.state }
    return .loading
  }

  func load(_ tag: String, fetch: @Sendable (String) async throws -> String = Transfer.notes) async {
    let id = UUID()
    request = id
    failure = nil
    guard cache[tag] == nil else { return }
    do {
      let text = try await fetch(tag)
      guard request == id, !Task.isCancelled else { return }
      cache[tag] = text
    } catch {
      guard request == id, !Task.isCancelled else { return }
      failure = (tag, error as? UpdateFailure == .unavailable ? .unavailable : .failed)
    }
  }
}

struct ReleaseNotesView: View {
  let notes: ReleaseNotes
  let tag: String
  let height: CGFloat
  @State private var attempt = 0

  var body: some View {
    VStack(alignment: .leading) {
      switch notes.state(for: tag) {
      case .ready(let text):
        ScrollView {
          Text(verbatim: text)
            .lineSpacing(4).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 12)
        }.frame(height: height)
          .scrollIndicatorsFlash(onAppear: true)
      case .loading:
        Text("正在加载更新说明…").foregroundStyle(.secondary)
      case .unavailable, .failed:
        HStack {
          Text(notes.state(for: tag) == .unavailable ? "暂无更新说明" : "更新说明加载失败")
            .foregroundStyle(.secondary)
          Button("重试") { attempt += 1 }
        }
      }
    }.task(id: attempt) { await notes.load(tag) }
  }
}
