import AppKit
import CryptoKit
import Network

@MainActor
final class SelectionServicesWeb {
  struct Grant: Codable, Equatable, Sendable {
    let name: String
    let host: String
    private let digest: Data
    var id: String { "link." + digest.base64EncodedString() + "." + name }

    // Only present this candidate in settings. Approval requires a separate user action.
    init?(_ item: Quicklink) {
      guard let (_, url) = SelectionServicesWeb.template(item), let host = url.host else {
        return nil
      }
      name = item.name
      self.host = host
      digest = Data(SHA256.hash(data: Data(item.link.utf8)))
    }
  }

  var networkEnabled = false
  var grants: [Grant] = []
  private let open: (URL) -> Bool

  init(open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
    self.open = open
  }

  // Call on every committed catalog change, including deletion.
  func reconcile(_ items: [Quicklink]) {
    let candidates = items.compactMap(Grant.init)
    grants.removeAll { !candidates.contains($0) }
  }

  func openQuicklink(_ grant: Grant, in items: [Quicklink], text: String) throws {
    guard networkEnabled, grants.contains(grant) else { throw SelectionServicesError.denied }
    guard let item = items.first(where: { $0.name == grant.name }), Grant(item) == grant,
      let (template, probe) = Self.template(item),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let url = try? template.url(values: [text]),
      let checked = Self.webURL(url.absoluteString), checked.scheme == probe.scheme,
      checked.host == probe.host, checked.port == probe.port
    else { throw SelectionServicesError.invalidTarget }
    try send(checked)
  }

  func openAddress(_ address: String) throws {
    guard networkEnabled else { throw SelectionServicesError.denied }
    let target: String
    if let ip = IPv4Address(address), ip.interface == nil {
      target = "http://" + address
    } else if let ip = IPv6Address(address), ip.interface == nil {
      target = "http://[" + address + "]"
    } else {
      target = address
    }
    guard let url = Self.webURL(target) else { throw SelectionServicesError.invalidTarget }
    try send(url)
  }

  private func send(_ url: URL) throws {
    try Task.checkCancellation()
    guard open(url) else { throw SelectionServicesError.opening }
  }

  private nonisolated static func template(_ item: Quicklink) -> (Template, URL)? {
    guard !item.hidden, item.openWith == nil, !item.name.isEmpty,
      hasWebPrefix(item.link), let template = try? Template(item.link),
      !template.usesClipboard, template.arguments.count == 1,
      template.arguments[0].options.isEmpty,
      let probe = try? template.url(values: ["sample"]), let url = webURL(probe.absoluteString)
    else { return nil }
    return (template, url)
  }

  private nonisolated static func hasWebPrefix(_ value: String) -> Bool {
    let prefix = value.prefix(8).lowercased()
    return prefix.hasPrefix("https://") || prefix.hasPrefix("http://")
  }

  private nonisolated static func webURL(_ value: String) -> URL? {
    guard hasWebPrefix(value), !value.contains("\\"),
      let url = URL(string: value, encodingInvalidCharacters: false),
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let host = parts.percentEncodedHost, !host.isEmpty, !host.contains("%"),
      parts.user == nil, parts.password == nil, (1...65535).contains(parts.port ?? 80)
    else { return nil }
    return url
  }
}
