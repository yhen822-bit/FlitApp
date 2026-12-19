import CryptoKit
import Foundation

enum ClipKind: String, Codable, CaseIterable, Sendable {
  case text, link, email, files, image, color
  var title: String { Strings.clipKinds[Self.allCases.firstIndex(of: self)!] }
  var symbol: String {
    switch self {
    case .text: "text.alignleft"
    case .link: "link"
    case .email: "envelope"
    case .files: "doc.on.doc"
    case .image: "photo"
    case .color: "paintpalette"
    }
  }
}

struct Clip: Codable, Identifiable, Sendable, Equatable {
  let id: String
  var date: Date
  var text: String
  var kind: ClipKind
  var bytes: Int
  var pinned = false
  var name = ""
  var truncated = false
  var ocr = ""
  var scanned: Bool?
  var paths: [String] = []
  var dimensions: String?
  var format: String?

  static func rgba(_ text: String) -> UInt32? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard value.first == "#", [4, 5, 7, 9].contains(value.utf8.count),
      value.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit })
    else { return nil }
    var hex = String(value.dropFirst())
    if hex.count <= 4 { hex = hex.map { String(repeating: String($0), count: 2) }.joined() }
    if hex.count == 6 { hex += "FF" }
    return UInt32(hex, radix: 16)
  }

  static func classify(_ text: String) -> ClipKind {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if rgba(value) != nil { return .color }
    if value.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil {
      return .email
    }
    if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
      url.host != nil, !value.contains(where: \.isWhitespace)
    {
      return .link
    }
    return .text
  }

  static func sorted(_ clips: [Clip]) -> [Clip] {
    clips.sorted { a, b in
      if a.pinned != b.pinned { return a.pinned }
      return a.date == b.date ? a.id < b.id : a.date > b.date
    }
  }
}

struct ClipConfig: Codable, Sendable {
  var paused = false
  var excluded = [
    "com.apple.Passwords", "com.apple.keychainaccess", "com.agilebits.onepassword7",
    "com.1password.1password", "com.bitwarden.desktop", "com.bitwarden.desktop.mas",
  ]
  var days = 7
  var capacityMB = 1024
  var recognize = false
  var accurate = false

  func excludes(_ bundle: String?) -> Bool {
    guard let bundle else { return true }
    return excluded.contains { $0.caseInsensitiveCompare(bundle) == .orderedSame }
  }

  func trimmed(_ entries: [Clip], now: Date) -> [Clip] {
    let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now
    var result = Clip.sorted(entries.filter { $0.pinned || days == 0 || $0.date >= cutoff })
    var bytes = result.reduce(0) { $0 + $1.bytes }
    while bytes > capacityMB * 1024 * 1024, let last = result.last, !last.pinned {
      bytes -= result.removeLast().bytes
    }
    return result
  }
}

struct ClipPayload: Codable, Sendable {
  var items: [[String: Data]]
  var text: String
  var truncated = false

  func fingerprint() -> String {
    var hash = SHA256()
    func add(_ data: Data) {
      var count = UInt64(data.count).bigEndian
      withUnsafeBytes(of: &count) { hash.update(bufferPointer: $0) }
      hash.update(data: data)
    }
    // Preserve existing full payload IDs and keep previews separate from exact copies.
    if truncated { add(Data()) }
    for item in items {
      for key in item.keys.sorted() {
        add(Data(key.utf8))
        add(item[key]!)
      }
      add(Data())
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

enum HistoryError: Error { case full, removed }

extension Storage {
  private var attachments: URL { root.appending(path: "Attachments") }

  func folder(_ id: String) throws -> URL {
    guard id.count == 64, id.allSatisfy(\.isHexDigit) else { throw HistoryError.removed }
    return attachments.appending(path: id)
  }

  func history() throws -> [Clip] {
    Clip.sorted(Array(try load(Clip.self, scope: "clips").values))
  }

  func prune(_ config: ClipConfig, now: Date = .now) throws -> [Clip] {
    let current = try history()
    let kept = config.trimmed(current, now: now)
    let valid = Set(kept.map(\.id))
    try erase(current.filter { !valid.contains($0.id) }.map(\.id))
    if let folders = try? FileManager.default.contentsOfDirectory(
      at: attachments, includingPropertiesForKeys: nil)
    {
      for url in folders where !valid.contains(url.lastPathComponent) {
        if let path = try? folder(url.lastPathComponent) {
          try FileManager.default.removeItem(at: path)
        }
      }
    }
    return kept
  }

  func erase(_ ids: [String]) throws {
    guard !ids.isEmpty else { return }
    try save([String: Clip](), scope: "clips", deleting: ids)
    for id in ids {
      let url = try folder(id)
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    }
  }

  func payload(_ id: String) throws -> ClipPayload {
    let url = try folder(id).appending(path: "content.plist")
    return try PropertyListDecoder().decode(ClipPayload.self, from: Data(contentsOf: url))
  }

  func insert(_ payload: ClipPayload, config: ClipConfig, now: Date = .now) throws -> [Clip] {
    let id = payload.fingerprint()
    let current = try history()
    let previous = current.first { $0.id == id }
    let bytes = try PropertyListEncoder().encode(payload)
    var clip =
      previous
      ?? Clip(
        id: id, date: now, text: payload.text, kind: Clip.classify(payload.text), bytes: bytes.count
      )
    var thumbnail: Data?
    clip.paths = payload.files
    if !clip.paths.isEmpty {
      clip.kind = .files
      clip.text = clip.paths.map { ($0 as NSString).lastPathComponent }.joined(
        separator: " · ")
    } else if let image = payload.imageRepresentation {
      clip.dimensions = Media.dimensions(image.data)
      clip.format = image.type.split(separator: ".").last?.uppercased()
      thumbnail = try? Media.png(image.data, maxSize: 96)
      clip.kind = .image
      clip.text = Strings.clipKinds[4]
    } else if clip.text.isEmpty {
      clip.text = payload.plainText()
    }
    clip.bytes = bytes.count + (thumbnail?.count ?? 0)
    clip.date = now
    clip.truncated = payload.truncated
    let next = config.trimmed(current.filter { $0.id != id } + [clip], now: now)
    let keep = Set(next.map(\.id))
    guard keep.contains(id) else { throw HistoryError.full }
    let directory = try folder(id)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try bytes.write(to: directory.appending(path: "content.plist"), options: .atomic)
    if let thumbnail {
      try thumbnail.write(to: directory.appending(path: "thumbnail.png"), options: .atomic)
    }
    let evicted = current.filter { !keep.contains($0.id) }.map(\.id)
    try save([id: clip], scope: "clips", deleting: evicted)
    for old in evicted {
      let folder = try folder(old)
      if FileManager.default.fileExists(atPath: folder.path) {
        try FileManager.default.removeItem(at: folder)
      }
    }
    return next
  }

  func change(_ id: String, name: String? = nil, pin: Bool? = nil) throws {
    guard var clip = try history().first(where: { $0.id == id }) else { throw HistoryError.removed }
    if let name { clip.name = name }
    if let pin { clip.pinned = pin }
    try save([id: clip], scope: "clips")
  }
}

enum ClipAction: String, CaseIterable {
  case paste, copy, plain, rename, pin, delete, clear
  case openFiles, reveal, saveImage, copyPNG, copyText, copyQR

  static func available(_ clip: Clip) -> [ClipAction] {
    var actions: [ClipAction] = [.paste, .copy]
    switch clip.kind {
    case .files: actions += [.openFiles, .reveal]
    case .image: actions += [.saveImage, .copyPNG, .copyText, .copyQR]
    default: actions.append(.plain)
    }
    return actions + [.rename, .pin, .delete, .clear]
  }

  private var symbol: String {
    switch self {
    case .paste: "clipboard"
    case .copy: "doc.on.doc"
    case .plain: "textformat"
    case .rename: "pencil"
    case .pin: "pin"
    case .delete: "trash"
    case .clear: "trash.slash"
    case .openFiles: "arrow.up.right"
    case .reveal: "folder"
    case .saveImage: "square.and.arrow.down"
    case .copyPNG: "photo"
    case .copyText: "text.viewfinder"
    case .copyQR: "qrcode.viewfinder"
    }
  }

  func row(for clip: Clip) -> ResultRow {
    let title: String
    let shortcut: String
    switch self {
    case .openFiles: (title, shortcut) = (AppAction.open.title, "")
    case .reveal: (title, shortcut) = (AppAction.reveal.title, "")
    case .saveImage: (title, shortcut) = (Strings.saveImage, "")
    case .copyPNG: (title, shortcut) = (Strings.copyPNG, "")
    case .copyQR: (title, shortcut) = (Strings.copyQR, "")
    case .copyText: (title, shortcut) = (Strings.copyText, "")
    case .paste: (title, shortcut) = (Strings.paste, "↵")
    case .copy: (title, shortcut) = (Strings.copy, "⌘↵")
    case .plain: (title, shortcut) = (Strings.plain, "")
    case .rename: (title, shortcut) = (Strings.rename, "⌘E")
    case .pin: (title, shortcut) = (clip.pinned ? Strings.unpin : Strings.pin, "⌘.")
    case .delete: (title, shortcut) = (Strings.delete, "⌘X")
    case .clear: (title, shortcut) = (Strings.deleteAll, "⇧⌘X")
    }
    return ResultRow(
      id: rawValue, title: title, subtitle: shortcut, symbol: symbol,
      group: Strings.actions)
  }
}

extension ResultRow {
  static let history = ResultRow(
    id: "history", title: Strings.clipboard, subtitle: "Clipboard History",
    symbol: "clipboard", group: Strings.commands)
}

enum HistoryFilter: Int, CaseIterable, Sendable {
  case all, text, image, files

  private var kind: ClipKind? {
    switch self {
    case .all: nil
    case .text: .text
    case .image: .image
    case .files: .files
    }
  }

  var title: String { kind?.title ?? Strings.all }
  var symbol: String { kind?.symbol ?? "square.grid.2x2" }
  var next: Self { Self.allCases[(rawValue + 1) % Self.allCases.count] }

  func rows(_ entries: [Clip], query: String, recognize: Bool) -> [ResultRow] {
    var rows: [ResultRow] = []
    guard !entries.isEmpty, !Task.isCancelled else { return rows }
    let kinds = query.isEmpty ? [] : ClipKind.allCases.filter {
      $0.title.localizedCaseInsensitiveContains(query)
    }
    let screenshot = !query.isEmpty && Strings.screenshotTerms.localizedCaseInsensitiveContains(query)
    for clip in entries {
      if Task.isCancelled { break }
      let category: Self = switch clip.kind {
      case .files: .files
      case .image: .image
      case .text, .color, .email, .link: .text
      }
      guard self == .all || self == category else { continue }
      let image = category == .image
      guard query.isEmpty || kinds.contains(clip.kind)
        || (!clip.name.isEmpty && clip.name.localizedCaseInsensitiveContains(query))
        || clip.text.localizedCaseInsensitiveContains(query)
        || clip.paths.contains(where: { $0.localizedCaseInsensitiveContains(query) })
        || (image && (screenshot
          || clip.format?.localizedCaseInsensitiveContains(query) == true
          || clip.dimensions?.contains(query) == true
          || (recognize && clip.ocr.localizedCaseInsensitiveContains(query))))
      else { continue }
      var title = String(clip.text.prefix(160))
      var subtitle = clip.truncated ? Strings.truncated : clip.kind.title
      if image {
        title = [clip.format ?? clip.kind.title, clip.dimensions].compactMap { $0 }.joined(separator: "  ·  ")
      } else if category == .files {
        subtitle = Strings.fileCount(clip.paths.count)
      }
      var row = ResultRow(id: clip.id, title: clip.name.isEmpty ? title : clip.name,
        subtitle: subtitle, symbol: clip.kind.symbol, group: clip.pinned ? Strings.pin : Strings.recent)
      if clip.kind == .color { row.rgba = Clip.rgba(clip.text) }
      row.copiedAt = clip.date
      row.clipImage = image
      row.iconPath = clip.paths.first
      rows.append(row)
    }
    return rows
  }
}
