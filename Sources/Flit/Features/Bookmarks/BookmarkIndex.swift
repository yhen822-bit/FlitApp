import CryptoKit
import Foundation

/// One Chrome bookmark that points to a public web address.
struct Bookmark: Sendable, Identifiable, Equatable {
  let id: String
  let title: String
  let url: URL
  let domain: String

  /// Only a complete http(s) address becomes a bookmark. Anything else is left out.
  init?(name: String, address: String) {
    guard let url = Self.address(address) else { return nil }
    let host = url.host?.lowercased() ?? ""
    let cleaned = Self.label(name)
    self.url = url
    domain = host
    title = cleaned.isEmpty ? host : cleaned
    id = Self.key(url.absoluteString)
  }

  /// The stored address is checked again before anything leaves Flit.
  static func address(_ text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 8192,
      trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
      let url = URL(string: trimmed, encodingInvalidCharacters: false)
        ?? URL(string: trimmed, encodingInvalidCharacters: true),
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = parts.host?.lowercased(), !host.isEmpty
    else { return nil }
    return url
  }

  /// Page names arrive from the web. Drop control and bidi characters and keep one line.
  private static func label(_ name: String) -> String {
    var text = String.UnicodeScalarView()
    var space = false
    for scalar in name.unicodeScalars {
      if scalar.properties.isWhitespace {
        space = !text.isEmpty
        continue
      }
      switch scalar.properties.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator: continue
      default: break
      }
      if space {
        text.append(" ")
        space = false
      }
      text.append(scalar)
    }
    return String(String(text).prefix(200))
  }

  /// A digest keeps the row identity stable across profiles, folders and reloads.
  private static func key(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }

  /// Prepared once, off the main actor: title (with pinyin), host and address.
  var matchingTerms: [String] {
    var terms = Fuzzy.terms([title, domain])
    if domain.hasPrefix("www.") { terms.append(String(domain.dropFirst(4))) }
    let address = Fuzzy.normalize(url.absoluteString)
    terms.append(address)
    if let scheme = address.range(of: "//") { terms.append(String(address[scheme.upperBound...])) }
    return terms
  }
}

/// The visible rows and the bookmarks behind them. The same address saved in several
/// profiles, folders or files is listed once and answers to every saved name.
struct BookmarkIndex: Sendable, Equatable {
  struct Entry: Sendable, Equatable {
    let bookmark: Bookmark
    let terms: [String]
  }

  /// The characters a term contains: a mask for ASCII and a set for the rest.
  struct Coverage: Sendable {
    var low: UInt64 = 0
    var high: UInt64 = 0
    var rest: Set<Character> = []

    mutating func insert(_ char: Character) {
      let scalars = char.unicodeScalars
      if scalars.count == 1, let value = scalars.first?.value, value < 128 {
        if value < 64 { low |= 1 << UInt64(value) } else { high |= 1 << UInt64(value - 64) }
      } else {
        rest.insert(char)
      }
    }

    /// A term can only match a query whose characters it all contains.
    func covers(_ query: Coverage) -> Bool {
      query.low & ~low == 0 && query.high & ~high == 0 && query.rest.isSubset(of: rest)
    }
  }

  /// A query prepared once per search.
  struct Query: Sendable {
    let text: String
    let count: Int
    /// Set when every character is plain ASCII, as nearly all addresses are.
    let bytes: [UInt8]?
    let coverage: Coverage

    init?(_ raw: String) {
      text = Fuzzy.normalize(raw)
      guard !text.isEmpty else { return nil }
      count = text.count
      var coverage = Coverage()
      for char in text { coverage.insert(char) }
      self.coverage = coverage
      bytes = coverage.rest.isEmpty ? Array(text.utf8) : nil
    }
  }

  /// A normalized term with its length, word initials and characters already worked out.
  struct Word: Sendable {
    static func separator(_ char: Character) -> Bool {
      char.isWhitespace || char == "-" || char == "."
    }

    let text: String
    let count: Int
    let initials: String?
    let coverage: Coverage
    private let bytes: [UInt8]?

    init(_ text: String) {
      self.text = text
      count = text.count
      var coverage = Coverage()
      for char in text { coverage.insert(char) }
      self.coverage = coverage
      bytes = coverage.rest.isEmpty ? Array(text.utf8) : nil
      initials = text.contains(where: Self.separator)
        ? String(text.split(whereSeparator: Self.separator).compactMap(\.first)) : nil
    }

    /// Same values as `Fuzzy.score`. Plain terms never go through the general
    /// string search: lengths, initials and bytes are all ready beforehand.
    func score(_ query: Query) -> Double? {
      guard let bytes, let wanted = query.bytes else { return Fuzzy.score(query.text, in: text) }
      if query.text.isEmpty { return 0 }
      if bytes.elementsEqual(wanted) { return 100 }
      let penalty = min(9, Double(count - query.count) * 0.25)
      if bytes.starts(with: wanted) { return 80 - penalty }
      let initial = initials?.hasPrefix(query.text) == true
      if Self.contains(bytes, wanted) { return (initial ? 65 : 50) - penalty }
      if initial { return 65 - penalty }
      var cursor = 0
      var gaps = 0
      for byte in bytes {
        if byte == wanted[cursor] {
          cursor += 1
          if cursor == wanted.count { return 35 - min(9, penalty + Double(gaps)) }
        } else if cursor != 0 {
          gaps += 1
        }
      }
      return nil
    }

    private static func contains(_ text: [UInt8], _ query: [UInt8]) -> Bool {
      guard let first = query.first else { return true }
      let end = text.count - query.count
      var start = 0
      while start <= end {
        guard let at = text[start...end].firstIndex(of: first) else { return false }
        if text[(at + 1)..<(at + query.count)].elementsEqual(query.dropFirst()) { return true }
        start = at + 1
      }
      return false
    }
  }

  struct Prepared: Sendable {
    let words: [Word]
    let coverage: Coverage
  }

  static let prefix = "bookmark:"
  /// Enough to scroll through without handing the list thousands of rows for one letter.
  static let resultLimit = 50
  /// Applications, quicklinks and commands are the primary sources. A bookmark only
  /// ranks ahead of them by being the clearly better match, such as an exact title.
  static let rankPenalty = 5.0
  let entries: [Entry]
  /// Rows read before merging duplicates.
  let total: Int
  private(set) var rows: [ResultRow] = []
  private var lookup: [String: Bookmark] = [:]
  private var prepared: [Prepared] = []

  init() {
    entries = []
    total = 0
  }

  init(_ parsed: [Entry]) {
    total = parsed.count
    var positions: [String: Int] = [:]
    var terms: [String: Set<String>] = [:]
    var kept: [Entry] = []
    for entry in parsed {
      let key = entry.bookmark.id
      if positions[key] != nil {
        terms[key]?.formUnion(entry.terms)
        continue
      }
      positions[key] = kept.count
      terms[key] = Set(entry.terms)
      kept.append(entry)
    }
    entries = kept.sorted {
      let order = $0.bookmark.title.localizedStandardCompare($1.bookmark.title)
      return order == .orderedSame ? $0.bookmark.id < $1.bookmark.id : order == .orderedAscending
    }
    rows = entries.map { entry in
      ResultRow(
        id: Self.prefix + entry.bookmark.id, title: entry.bookmark.title,
        subtitle: entry.bookmark.domain, symbol: "bookmark.fill",
        group: Strings.chromeBookmarks, terms: (terms[entry.bookmark.id] ?? []).sorted())
    }
    lookup = Dictionary(
      uniqueKeysWithValues: entries.map { (Self.prefix + $0.bookmark.id, $0.bookmark) })
    prepared = rows.map { row in
      let words = row.terms.map(Word.init)
      var coverage = Coverage()
      for word in words {
        coverage.low |= word.coverage.low
        coverage.high |= word.coverage.high
        coverage.rest.formUnion(word.coverage.rest)
      }
      return Prepared(words: words, coverage: coverage)
    }
  }

  var isEmpty: Bool { entries.isEmpty }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.total == rhs.total && lhs.entries == rhs.entries
  }

  func bookmark(forRow id: String) -> Bookmark? { lookup[id] }

  /// The best bookmarks for a non-empty query, already ranked and limited, so that the
  /// launcher only merges them with the other sections.
  func matches(_ raw: String) -> [(ResultRow, Double)] {
    guard let query = Query(raw) else { return [] }
    var scored: [(ResultRow, Double)] = []
    for (row, entry) in zip(rows, prepared) {
      if Task.isCancelled { return [] }
      guard entry.coverage.covers(query.coverage) else { continue }
      var best: Double?
      for word in entry.words {
        guard word.coverage.covers(query.coverage), let value = word.score(query) else { continue }
        if value == 100 {
          best = value
          break
        }
        best = max(best ?? -.infinity, value)
      }
      if let best { scored.append((row, best - Self.rankPenalty)) }
    }
    scored.sort {
      if $0.1 != $1.1 { return $0.1 > $1.1 }
      let order = $0.0.title.localizedStandardCompare($1.0.title)
      return order == .orderedSame ? $0.0.id < $1.0.id : order == .orderedAscending
    }
    return Array(scored.prefix(Self.resultLimit))
  }
}

/// Chrome's per-profile bookmark files. Both are read, never written.
enum ChromeBookmarks {
  enum Failure: Error { case oversized, nested, invalid }
  /// `Bookmarks` keeps the bookmarks of this Mac. A profile that stores its bookmarks in
  /// the signed-in account stops writing it and keeps the same layout in
  /// `AccountBookmarks` instead, so a profile may hold either or both. The encrypted
  /// account copy is not listed here and is never opened.
  static let files = ["Bookmarks", "AccountBookmarks"]
  static let maximumBytes = 32 * 1024 * 1024
  static let maximumDepth = 200
  static let maximumNodes = 60_000

  /// `Default` and numbered `Profile N` directories, in Chrome's own order.
  static func profiles(in root: URL) -> [URL] {
    let names = (try? FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
    return names.filter { url in
      guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
        return false
      }
      let name = url.lastPathComponent
      if name == "Default" { return true }
      return name.hasPrefix("Profile ") && name.dropFirst(8).utf8.allSatisfy { (48...57).contains($0) }
    }.sorted { lhs, rhs in
      if lhs.lastPathComponent == "Default" { return true }
      if rhs.lastPathComponent == "Default" { return false }
      return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
    }
  }

  static func parse(_ data: Data, limit: Int = maximumNodes) throws
    -> (entries: [BookmarkIndex.Entry], truncated: Bool)
  {
    // Bound the nesting before handing the bytes to a tree-building parser.
    guard data.count <= maximumBytes, nesting(data) <= maximumDepth,
      let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
      let roots = root["roots"] as? [String: Any]
    else { throw Failure.invalid }
    var entries: [BookmarkIndex.Entry] = []
    var budget = max(0, limit)
    var truncated = false
    func walk(_ node: Any, depth: Int) {
      guard depth < maximumDepth, let item = node as? [String: Any] else {
        truncated = true
        return
      }
      if let children = item["children"] as? [Any] {
        for child in children { walk(child, depth: depth + 1) }
        return
      }
      guard let address = item["url"] as? String,
        let bookmark = Bookmark(name: item["name"] as? String ?? "", address: address)
      else { return }
      guard budget > 0 else {
        truncated = true
        return
      }
      budget -= 1
      entries.append(.init(bookmark: bookmark, terms: bookmark.matchingTerms))
    }
    // Later versions add roots; values that are not folders carry no bookmarks.
    for case let value as [String: Any] in roots.values { walk(value, depth: 1) }
    return (entries, truncated)
  }

  static func load(_ file: URL, limit: Int = maximumNodes) throws
    -> (entries: [BookmarkIndex.Entry], truncated: Bool)
  {
    let data = try Data(contentsOf: file, options: [.mappedIfSafe])
    guard data.count <= maximumBytes else { throw Failure.oversized }
    guard nesting(data) <= maximumDepth else { throw Failure.nested }
    return try parse(data, limit: limit)
  }

  private static func nesting(_ data: Data) -> Int {
    var depth = 0
    var deepest = 0
    var string = false
    var escaped = false
    for byte in data {
      if string {
        if escaped {
          escaped = false
        } else if byte == 0x5C {
          escaped = true
        } else if byte == 0x22 {
          string = false
        }
        continue
      }
      switch byte {
      case 0x22: string = true
      case 0x7B, 0x5B:
        depth += 1
        deepest = max(deepest, depth)
        if deepest > maximumDepth { return deepest }
      case 0x7D, 0x5D: depth -= 1
      default: break
      }
    }
    return deepest
  }
}

/// Reads every profile and remembers what each unchanged file produced.
actor BookmarkSource {
  struct Snapshot: Sendable {
    var entries: [BookmarkIndex.Entry] = []
    var profiles: [URL] = []
    var files: [URL] = []
    /// Files found, over both kinds.
    var found = 0
    /// Profiles holding at least one file.
    var covered = 0
    var failed = 0
    var truncated = false
    /// No file was read, changed or removed since the previous reading.
    var unchanged = false
  }

  private struct Stamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: Int
    let seconds: Int
    let nanos: Int
  }

  private struct Kept {
    let stamp: Stamp
    let entries: [BookmarkIndex.Entry]
  }

  private var cache: [String: Kept] = [:]
  private var loaded = false

  func read(root: URL) -> Snapshot {
    var snapshot = Snapshot()
    var keep = Set<String>()
    var fresh = false
    for directory in ChromeBookmarks.profiles(in: root) {
      guard !Task.isCancelled else { return snapshot }
      snapshot.profiles.append(directory)
      var held = false
      // Each file stands on its own: a damaged one never takes the other down with it.
      for name in ChromeBookmarks.files {
        let file = directory.appending(path: name)
        guard let stamp = Self.stamp(file) else { continue }
        held = true
        keep.insert(file.path)
        snapshot.files.append(file)
        snapshot.found += 1
        if let kept = cache[file.path], kept.stamp == stamp {
          snapshot.entries += kept.entries
          continue
        }
        fresh = true
        do {
          let (entries, truncated) = try ChromeBookmarks.load(file)
          snapshot.truncated = snapshot.truncated || truncated
          cache[file.path] = Kept(stamp: stamp, entries: entries)
          snapshot.entries += entries
        } catch {
          // A half-written or damaged file keeps the last complete reading.
          snapshot.failed += 1
          if let kept = cache[file.path] { snapshot.entries += kept.entries }
        }
      }
      if held { snapshot.covered += 1 }
    }
    // Chrome writes its profile constantly. A reading that saw no change must cost
    // no more than the listing and the stamps, never a rebuilt index.
    fresh = fresh || cache.count != keep.count
    cache = cache.filter { keep.contains($0.key) }
    snapshot.unchanged = loaded && !fresh
    loaded = true
    return snapshot
  }

  private static func stamp(_ url: URL) -> Stamp? {
    var info = stat()
    guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    return Stamp(
      device: info.st_dev, inode: info.st_ino, size: Int(info.st_size),
      seconds: Int(info.st_mtimespec.tv_sec), nanos: Int(info.st_mtimespec.tv_nsec))
  }
}

/// Reloads shortly after Chrome replaces or touches a bookmark file.
actor BookmarkWatcher {
  private var sources: [DispatchSourceFileSystemObject] = []
  private var delay: Task<Void, Never>?
  private let queue = DispatchQueue(label: "org.yhen.flit.bookmarks", qos: .utility)

  /// Chrome saves bookmarks by renaming a new file into place, so the watched
  /// descriptors are rebuilt after every reading.
  func watch(_ urls: [URL], notify: @escaping @Sendable () async -> Void) {
    sources.forEach { $0.cancel() }
    sources.removeAll()
    for url in urls {
      let descriptor = open(url.path, O_EVTONLY)
      guard descriptor >= 0 else { continue }
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .link, .delete, .rename, .revoke],
        queue: queue)
      source.setCancelHandler { close(descriptor) }
      source.setEventHandler { [weak self] in
        Task { await self?.changed(notify) }
      }
      source.resume()
      sources.append(source)
    }
  }

  func stop() async {
    delay?.cancel()
    delay = nil
    sources.forEach { $0.cancel() }
    sources.removeAll()
  }

  private func changed(_ notify: @escaping @Sendable () async -> Void) {
    // Chrome writes in bursts; one reading serves the whole burst.
    delay?.cancel()
    delay = Task {
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }
      await notify()
    }
  }
}
