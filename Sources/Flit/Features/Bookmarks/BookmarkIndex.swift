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

  private static let hex = (0...255).map { String(format: "%02x", $0) }

  /// A digest keeps the row identity stable across profiles, folders and reloads.
  private static func key(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(12).map { hex[Int($0)] }.joined()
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
    var terms: [String]
    /// The profiles that save this address, in Chrome's order. Only their own
    /// favicon stores may answer for the row.
    var profiles: [String] = []

    var row: ResultRow {
      ResultRow(
        id: BookmarkIndex.prefix + bookmark.id, title: bookmark.title,
        subtitle: bookmark.domain, symbol: "bookmark.fill",
        group: Strings.chromeBookmarks, terms: terms)
    }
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

    func lengthPenalty(_ query: Query) -> Double {
      min(9, Double(count - query.count) * 0.25)
    }

    /// Same values as `Fuzzy.score`. Plain terms never go through the general
    /// string search: lengths, initials and bytes are all ready beforehand.
    func score(_ query: Query) -> Double? {
      guard let bytes, let wanted = query.bytes else { return Fuzzy.score(query.text, in: text) }
      if query.text.isEmpty { return 0 }
      if bytes.elementsEqual(wanted) { return 100 }
      let penalty = lengthPenalty(query)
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
  var rows: [ResultRow] { entries.map(\.row) }
  private var lookup: [String: Int] = [:]
  private var prepared: [Prepared] = []
  private let sortLocale = Locale.current
  private var needsFullSort = false

  init() {
    entries = []
    total = 0
  }

  private static func precedes(_ lhs: Entry, _ rhs: Entry) -> Bool {
    let order = lhs.bookmark.title.localizedStandardCompare(rhs.bookmark.title)
    return order == .orderedSame ? lhs.bookmark.id < rhs.bookmark.id : order == .orderedAscending
  }

  init(_ parsed: [Entry]) {
    total = parsed.count
    var kept: [Entry] = []
    for entry in parsed {
      if Task.isCancelled { break }
      let key = Self.prefix + entry.bookmark.id
      if let i = lookup[key] {
        kept[i].terms.append(contentsOf: entry.terms)
        kept[i].profiles.append(contentsOf: entry.profiles)
      } else {
        lookup[key] = kept.count
        kept.append(entry)
      }
    }
    kept.sort(by: Self.precedes)
    // Reuse the merge table for row lookup. Only one address needs scratch sets at a time.
    for i in kept.indices {
      lookup[Self.prefix + kept[i].bookmark.id] = i
      kept[i].terms = Set(kept[i].terms).sorted()
      if kept[i].profiles.count > 1 {
        kept[i].profiles = Set(kept[i].profiles).sorted(by: ChromeBookmarks.precedes)
      }
    }
    // With decomposed titles, localizedStandardCompare can order a matching
    // subset differently from the full library. Keep the original sort in that case.
    needsFullSort = kept.contains {
      let title = $0.bookmark.title
      return !title.utf8.elementsEqual(title.precomposedStringWithCanonicalMapping.utf8)
    }
    entries = kept
    prepared = entries.map { row in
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

  func bookmark(forRow id: String) -> Bookmark? { entry(forRow: id)?.bookmark }

  func entry(forRow id: String) -> Entry? { lookup[id].map { entries[$0] } }

  /// The best bookmarks for a non-empty query, already ranked and limited, so that the
  /// launcher only merges them with the other sections.
  func matches(_ raw: String) -> [(ResultRow, Double)] {
    guard !Task.isCancelled, let query = Query(raw) else { return [] }
    let fullSort = needsFullSort || sortLocale != Locale.current
    var top: [(index: Int, score: Double)] = []
    top.reserveCapacity(Self.resultLimit)
    var cutoff = -Double.infinity
    for i in prepared.indices {
      if Task.isCancelled { return [] }
      guard prepared[i].coverage.covers(query.coverage) else { continue }
      var best = cutoff
      for word in prepared[i].words {
        // A longer term cannot match exactly. Its best possible score is a prefix.
        if word.count > query.count,
          80 - word.lengthPenalty(query) <= best { continue }
        guard word.coverage.covers(query.coverage), let value = word.score(query) else { continue }
        best = max(best, value)
        if best == 100 { break }
      }
      guard best > cutoff else { continue }
      if fullSort {
        top.append((i, best))
        continue
      }
      // The index is in tie-break order. Insert after equal scores and never
      // displace an earlier winner with a later tie.
      if top.count == Self.resultLimit { top.removeLast() }
      var low = 0
      var high = top.count
      while low < high {
        let mid = (low + high) / 2
        if top[mid].score >= best { low = mid + 1 } else { high = mid }
      }
      top.insert((i, best), at: low)
      if top.count == Self.resultLimit { cutoff = top[top.count - 1].score }
    }
    if fullSort {
      top.sort {
        if $0.score != $1.score { return $0.score > $1.score }
        return Self.precedes(entries[$0.index], entries[$1.index])
      }
    }
    return top.prefix(Self.resultLimit).map { (entries[$0.index].row, $0.score - Self.rankPenalty) }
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

  static func profiles(in root: URL) -> [URL] {
    ChromeProfiles.discover(root, single: false) { _ in }
  }

  /// `Default` first, then the numbered profiles in numeric order.
  static func precedes(_ lhs: String, _ rhs: String) -> Bool {
    if lhs == rhs { return false }
    if lhs == "Default" { return true }
    if rhs == "Default" { return false }
    return lhs.localizedStandardCompare(rhs) == .orderedAscending
  }

  static func parse(_ data: Data, limit: Int = maximumNodes, profiles: [String] = []) throws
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
        for child in children {
          if truncated || Task.isCancelled { return }
          walk(child, depth: depth + 1)
        }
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
      entries.append(.init(bookmark: bookmark, terms: bookmark.matchingTerms, profiles: profiles))
    }
    // Later versions add roots; values that are not folders carry no bookmarks.
    for case let value as [String: Any] in roots.values where !truncated { walk(value, depth: 1) }
    return (entries, truncated)
  }

  static func load(_ file: URL, limit: Int = maximumNodes) throws
    -> (entries: [BookmarkIndex.Entry], truncated: Bool)
  {
    let fd = open(file.chromePath, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw BookmarkIssue(errno) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.invalid }
    guard info.st_size <= maximumBytes else { throw Failure.oversized }
    let data = try handle.read(upToCount: Int(info.st_size) + 1) ?? Data()
    guard data.count == info.st_size else { throw Failure.invalid }
    guard data.count <= maximumBytes else { throw Failure.oversized }
    guard nesting(data) <= maximumDepth else { throw Failure.nested }
    return try parse(data, limit: limit, profiles: [file.deletingLastPathComponent().lastPathComponent])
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
    var issue: BookmarkIssue?
    var denied = Set<String>()
    var scope = ""
    var listedRoot = false
    var rootDenied = false
    var stateDenied = false
    var encrypted = false
    var root: URL
    var single: Bool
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

  private struct Kept {
    let stamp: FileStamp
    let entries: [BookmarkIndex.Entry]
  }

  private var cache: [String: Kept] = [:]
  private struct FailureStamp {
    let stamp: FileStamp
    let issue: BookmarkIssue
    let excessive: Bool
    let retry: ContinuousClock.Instant
  }
  private var failures: [String: FailureStamp] = [:]
  private var loaded = false
  private var lastScope: String?

  func read(
    root: URL, single: Bool = false, force: Bool = false,
    exclusions: [String: [String]] = [:], probe: BookmarkAccess.Probe? = nil
  ) -> Snapshot {
    var snapshot = Snapshot(root: root, single: single)
    let scope = BookmarkAccess.key(root)
    if lastScope != scope {
      cache.removeAll()
      failures.removeAll()
      loaded = false
      lastScope = scope
    }
    snapshot.scope = scope
    let access = BookmarkAccess(denied: force ? [] : Set(exclusions[scope] ?? []), probe: probe)
    func report(_ issue: BookmarkIssue) {
      if issue.rawValue < (snapshot.issue?.rawValue ?? Int.max) { snapshot.issue = issue }
    }
    var keep = Set<String>()
    var fresh = false
    for directory in ChromeProfiles.discover(root, single: single, access: access, report: report) {
      guard !Task.isCancelled else { return snapshot }
      snapshot.profiles.append(directory)
      var held = false
      var deniedFile = false
      // Each file stands on its own: a damaged one never takes the other down with it.
      for name in ChromeBookmarks.files {
        guard !Task.isCancelled else { return snapshot }
        let file = directory.appending(component: name, directoryHint: .notDirectory)
        let stamp: FileStamp
        do {
          try access.begin(file)
          // A metadata-only open could serve rows after read permission was revoked.
          stamp = try FileStamp(checking: file, requireRead: true)
        } catch BookmarkIssue.missing { continue }
        catch {
          let issue = access.failure(error, at: file)
          if issue == .denied { deniedFile = true }
          report(issue)
          continue
        }
        held = true
        keep.insert(file.path)
        snapshot.files.append(file)
        snapshot.found += 1
        if !force, let failure = failures[file.path], failure.stamp == stamp, failure.retry > .now {
          report(failure.issue)
          snapshot.failed += 1
          snapshot.truncated = snapshot.truncated || failure.excessive
          if let kept = cache[file.path] { snapshot.entries += kept.entries }
          continue
        }
        if failures.removeValue(forKey: file.path) != nil { fresh = true }
        if !force, let kept = cache[file.path], kept.stamp == stamp {
          snapshot.entries += kept.entries
          continue
        }
        fresh = true
        do {
          // Release file buffers and parser temporaries before reading the next source.
          let (entries, truncated) = try autoreleasepool { try ChromeBookmarks.load(file) }
          guard !Task.isCancelled else { return snapshot }
          guard !truncated else { throw ChromeBookmarks.Failure.oversized }
          guard try FileStamp(checking: file) == stamp else { throw ChromeBookmarks.Failure.invalid }
          cache[file.path] = Kept(stamp: stamp, entries: entries)
          snapshot.entries += entries
        } catch {
          let excessive = (error as? ChromeBookmarks.Failure).map { $0 != .invalid } ?? false
          let issue = access.failure(error, at: file)
          report(issue)
          if issue == .denied {
            keep.remove(file.path)
            snapshot.files.removeLast()
            snapshot.failed += 1
            continue
          }
          failures[file.path] = FailureStamp(
            stamp: stamp, issue: issue, excessive: excessive, retry: .now + .seconds(30))
          snapshot.truncated = snapshot.truncated || excessive
          // A half-written or damaged file keeps the last complete reading.
          snapshot.failed += 1
          if let kept = cache[file.path] { snapshot.entries += kept.entries }
        }
      }
      if held { snapshot.covered += 1 }
      else if !deniedFile && ChromeProfiles.encrypted(in: directory) { snapshot.encrypted = true }
    }
    // Chrome writes its profile constantly. A reading that saw no change must cost
    // no more than the listing and the stamps, never a rebuilt index.
    fresh = fresh || !Set(cache.keys).union(failures.keys).isSubset(of: keep)
    failures = failures.filter { keep.contains($0.key) }
    cache = cache.filter { keep.contains($0.key) }
    snapshot.denied = access.denied
    snapshot.rootDenied = access.blocked(root)
    snapshot.listedRoot = access.listedRoot && !snapshot.rootDenied
    snapshot.stateDenied = !single && access.blocked(
      root.appending(component: "Local State", directoryHint: .notDirectory))
    snapshot.unchanged = loaded && !fresh
    loaded = true
    return snapshot
  }
}

/// Reloads shortly after Chrome replaces or touches a bookmark file.
actor BookmarkWatcher {
  private var sources: [DispatchSourceFileSystemObject] = []
  private var delay: Task<Void, Never>?
  private let queue = DispatchQueue(label: "org.yhen.flit.bookmarks", qos: .utility)

  /// Chrome saves bookmarks by renaming a new file into place, so the watched
  /// descriptors are rebuilt after every reading.
  func watch(_ urls: [URL], probe: BookmarkAccess.Probe? = nil, notify: @escaping @Sendable () async -> Void) {
    sources.forEach { $0.cancel() }
    sources.removeAll()
    for url in urls {
      probe?(url)
      let descriptor = open(url.chromePath, O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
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
    guard delay == nil else { return }
    delay = Task {
      try? await Task.sleep(for: .milliseconds(400))
      guard !Task.isCancelled else { return }
      delay = nil
      await notify()
    }
  }
}
