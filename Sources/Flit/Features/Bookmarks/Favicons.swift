import Foundation
import ImageIO
import SQLite3
import SwiftUI

extension URL {
  /// Foundation preserves macOS's /var and /tmp aliases even after resolving links.
  /// Expand only these system aliases. Never resolve a Chrome-controlled component.
  var chromePath: String {
    let value = path
    return value.hasPrefix("/var/") || value.hasPrefix("/tmp/") ? "/private" + value : value
  }
}

/// Identity and timing of a regular file, to tell an unchanged file from one Chrome rewrote.
struct FileStamp: Equatable, Sendable {
  let device: dev_t
  let inode: ino_t
  let size: Int
  let seconds: Int
  let nanos: Int

  /// `nil` while the file is missing or is not a regular file.
  init?(_ url: URL) {
    guard let stamp = try? FileStamp(checking: url) else { return nil }
    self = stamp
  }

  init(checking url: URL, requireRead: Bool = false) throws {
    let mode = requireRead ? O_RDONLY | O_NONBLOCK : O_EVTONLY
    let fd = open(url.chromePath, mode | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { throw BookmarkIssue(errno) }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw BookmarkIssue(errno) }
    guard (info.st_mode & S_IFMT) == S_IFREG else { throw BookmarkIssue.invalidPath }
    device = info.st_dev
    inode = info.st_ino
    size = Int(info.st_size)
    seconds = Int(info.st_mtimespec.tv_sec)
    nanos = Int(info.st_mtimespec.tv_nsec)
  }
}

/// The favicon store Chrome keeps beside the bookmark files of each profile.
enum ChromeFavicons {
  /// Opened for reading only. `History` and every other file of the profile stay unopened.
  static let file = "Favicons"
  /// Chrome re-encodes every icon as a small PNG; a larger blob is not an icon.
  static let maximumBytes = 256 * 1024
  /// Pixels kept on the long side of a decoded icon.
  static let edge = 64
  /// A row that claims more than this is refused before a single pixel is allocated.
  static let maximumSide = 1024

  /// Chrome's own tables. Page addresses are compared as a whole, never by a pattern.
  /// `icon_type` is Chrome's `IconType`: 1 the favicon, 2 and 3 touch icons, 4 the web
  /// manifest icon. The favicon is preferred over the manifest icon, touch icons are
  /// skipped. Within either, the largest picture that still fits `edge` is taken, else
  /// the smallest.
  static let sql = """
    SELECT favicon_bitmaps.image_data
    FROM icon_mapping
    JOIN favicons ON favicons.id = icon_mapping.icon_id
    JOIN favicon_bitmaps ON favicon_bitmaps.icon_id = favicons.id
    WHERE icon_mapping.page_url = ?1 AND favicons.icon_type IN (1, 4)
      AND length(favicon_bitmaps.image_data) BETWEEN 1 AND ?2
    ORDER BY favicons.icon_type, favicon_bitmaps.width <= ?3 DESC,
      CASE WHEN favicon_bitmaps.width <= ?3 THEN favicon_bitmaps.width
        ELSE -favicon_bitmaps.width END DESC
    LIMIT 8
    """

  /// The page addresses whose icon may stand for a bookmark, most faithful first: the
  /// saved address itself, the same address with a lowercase scheme and host, the page
  /// without its fragment and the front page of the same origin. Each one is looked up
  /// in full, so a host that merely resembles another never matches.
  static func pages(for url: URL) -> [URL] {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme, let host = parts.host
    else { return [url] }
    var result = [url]
    var folded = parts
    folded.scheme = scheme.lowercased()
    folded.host = host.lowercased()
    if let same = folded.url { result.append(same) }
    folded.fragment = nil
    if let page = folded.url { result.append(page) }
    // Chrome records a bare host with its slash, as the front page of the origin.
    folded.path = "/"
    folded.query = nil
    folded.user = nil
    folded.password = nil
    if let origin = folded.url { result.append(origin) }
    var seen: Set<String> = []
    return result.filter { seen.insert($0.absoluteString).inserted }
  }
}

extension Connection {
  /// Opens a Chrome database for reading without touching anything beside it. Chrome's
  /// stores keep a rollback journal, which a reader never writes. A store in WAL mode is
  /// read as immutable instead: SQLite would otherwise use, or try to create, the
  /// shared-memory file next to it. An immutable reading takes no lock and sees the file
  /// as of its last checkpoint.
  static func forReading(_ url: URL) throws -> Connection {
    guard FileStamp(url) != nil else { throw DatabaseError.failed(SQLITE_CANTOPEN) }
    if isWriteAheadLog(url) {
      // Only the three characters that end or escape a URI filename need encoding.
      let path = url.chromePath.replacingOccurrences(of: "%", with: "%25")
        .replacingOccurrences(of: "?", with: "%3F").replacingOccurrences(of: "#", with: "%23")
      return try Connection(
        "file:" + path + "?mode=ro&immutable=1", flags: SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,
        waiting: 0)
    }
    return try Connection(url.chromePath, flags: SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_READONLY, waiting: 25)
  }

  /// Whether a database file says in its header that it keeps a write-ahead log.
  static func isWriteAheadLog(_ url: URL) -> Bool {
    let fd = open(url.chromePath, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return false }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    guard let header = try? handle.read(upToCount: 100), header.count == 100 else { return false }
    return header[18] == 2 && header[19] == 2
  }
}

enum FaviconImage {
  /// Decodes into a small bitmap away from the main actor. The header is read first, so
  /// a huge or broken picture is refused before any pixel is allocated.
  static func decode(_ data: Data) -> CGImage? {
    guard !data.isEmpty, data.count <= ChromeFavicons.maximumBytes,
      let source = CGImageSourceCreateWithData(data as CFData, nil),
      let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = header[kCGImagePropertyPixelWidth] as? Int,
      let height = header[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= ChromeFavicons.maximumSide,
      height <= ChromeFavicons.maximumSide
    else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      // Never enlarged: the row draws from the pixels Chrome saved.
      kCGImageSourceThumbnailMaxPixelSize: min(ChromeFavicons.edge, max(width, height)),
      kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
}

/// One prepared lookup over a connection that never leaves the store's actor.
private final class IconQuery {
  private let statement: OpaquePointer

  init(_ connection: Connection) throws {
    var statement: OpaquePointer?
    let code = sqlite3_prepare_v2(connection.handle, ChromeFavicons.sql, -1, &statement, nil)
    guard code == SQLITE_OK, let statement else { throw DatabaseError.failed(code) }
    self.statement = statement
  }

  deinit { sqlite3_finalize(statement) }

  /// The pictures Chrome holds for one page address, best first.
  func pictures(for page: String) throws -> [Data] {
    sqlite3_reset(statement)
    sqlite3_clear_bindings(statement)
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    let address = sqlite3_bind_text(
      statement, 1, page, Int32(page.utf8.count), transient)
    let bytes = sqlite3_bind_int64(statement, 2, Int64(ChromeFavicons.maximumBytes))
    let edge = sqlite3_bind_int64(statement, 3, Int64(ChromeFavicons.edge))
    guard address == SQLITE_OK, bytes == SQLITE_OK, edge == SQLITE_OK else {
      throw DatabaseError.failed(min(address, bytes, edge))
    }
    var pictures: [Data] = []
    while true {
      let status = sqlite3_step(statement)
      if status == SQLITE_DONE { return pictures }
      guard status == SQLITE_ROW else { throw DatabaseError.failed(status) }
      if let pointer = sqlite3_column_blob(statement, 0) {
        let count = Int(sqlite3_column_bytes(statement, 0))
        if count > 0 { pictures.append(Data(bytes: pointer, count: count)) }
      }
    }
  }
}

/// Reads the favicon stores of the profiles that save a bookmark. Every connection is
/// read-only, nothing is written, and the work never runs on the main actor. A store that
/// is locked, damaged or closed to Flit is left alone for a while and simply has no icon.
actor FaviconStore {
  private final class Source {
    let file: URL
    var stamp: FileStamp?
    var connection: Connection?
    var query: IconQuery?
    /// Counts the readings of one file. A missing icon belongs to a single reading.
    var generation: UInt64 = 0
    /// A failure is not tried again until the file changes or a short wait has passed.
    var retry: Date?

    init(file: URL) { self.file = file }

    deinit { close() }

    func close() {
      // The statement has to go before the connection it was prepared on.
      query = nil
      connection = nil
    }
  }

  private let root: URL
  private let connect: @Sendable (URL) throws -> Connection
  private var sources: [String: Source] = [:]
  private var misses: [String: [String: UInt64]] = [:]
  /// Lookups sent to a database, for the tests.
  private(set) var queries = 0
  /// How long a store Chrome is writing to is left alone, and one that failed to open.
  var lockedDelay: TimeInterval = 2
  var failedDelay: TimeInterval = 30

  init(
    root: URL,
    connect: @escaping @Sendable (URL) throws -> Connection = Connection.forReading
  ) {
    self.root = root
    self.connect = connect
  }

  /// The icon Chrome saved for the page in one of the profiles that save the bookmark,
  /// looking in Chrome's own order. `nil` when none of them has one.
  func icon(for page: URL, profiles: [String]) -> CGImage? {
    let candidates = ChromeFavicons.pages(for: page)
    let address = page.absoluteString
    for name in profiles {
      guard !Task.isCancelled else { return nil }
      // Locked, damaged, closed or absent: nothing to get from this profile right now.
      guard let (source, query) = connection(for: name) else { continue }
      if misses[name]?[address] == source.generation { continue }
      do {
        for candidate in candidates {
          guard !Task.isCancelled else { return nil }
          queries += 1
          for data in try query.pictures(for: candidate.absoluteString) {
            if let image = FaviconImage.decode(data) { return image }
          }
        }
      } catch {
        // Chrome is writing, or the store is damaged. Neither means the icon is missing.
        source.close()
        source.retry = Date().addingTimeInterval(
          delay(for: error, immutable: Connection.isWriteAheadLog(source.file)))
        continue
      }
      var missing = misses[name] ?? [:]
      if missing.count >= 2048 { missing.removeAll() }
      missing[address] = source.generation
      misses[name] = missing
    }
    return nil
  }

  func stamps(_ profiles: [String]) -> [FileStamp?] {
    profiles.map { FileStamp(root.appending(path: $0).appending(path: ChromeFavicons.file)) }
  }

  func retryDate(_ profiles: [String]) -> Date? {
    profiles.compactMap { sources[$0]?.retry }.min()
  }

  /// Closes every connection and forgets what was missing, for when the switch goes off.
  func clear() {
    sources.values.forEach { $0.close() }
    sources.removeAll()
    misses.removeAll()
  }

  /// Shorter waits, for the tests.
  func setDelays(locked: TimeInterval, failed: TimeInterval) {
    lockedDelay = locked
    failedDelay = failed
  }

  /// A locked store is asked again soon, and so is one read as immutable that looked
  /// torn while Chrome was writing it; one that failed to open or parse waits longer.
  private func delay(for error: Error, immutable: Bool) -> TimeInterval {
    guard case .failed(let code)? = error as? DatabaseError else { return failedDelay }
    if code == SQLITE_BUSY || code == SQLITE_LOCKED { return lockedDelay }
    if immutable, code == SQLITE_CORRUPT || code == SQLITE_NOTADB { return lockedDelay }
    return failedDelay
  }

  /// The open store of a profile, reopened whenever Chrome replaced or touched it.
  private func connection(for name: String) -> (Source, IconQuery)? {
    let source = sources[name] ?? Source(
      file: root.appending(path: name).appending(path: ChromeFavicons.file))
    sources[name] = source
    let stamp = FileStamp(source.file)
    if source.stamp != stamp {
      source.close()
      source.generation &+= 1
      source.retry = nil
      source.stamp = stamp
      // What was missing belongs to the file as it was.
      misses[name] = nil
    }
    if let retry = source.retry, retry > Date() { return nil }
    source.retry = nil
    if source.query == nil, stamp != nil {
      do {
        let connection = try connect(source.file)
        source.connection = connection
        source.query = try IconQuery(connection)
      } catch {
        source.close()
        source.retry = Date().addingTimeInterval(delay(for: error, immutable: false))
        return nil
      }
    }
    guard let query = source.query else { return nil }
    return (source, query)
  }
}

/// The icons of the bookmark rows. Decoded pictures stay on the main actor in a small
/// cache; reading and decoding happen in the store. A row is answered by its own key
/// only, so a list that reuses rows or a query typed quickly can never swap icons.
@MainActor @Observable
final class BookmarkIcons {
  /// What a row asks for. The key is the row itself.
  struct Request: Equatable {
    let generation: Int
    let key: String
    let page: URL
    let profiles: [String]
  }

  /// Decoded icons by bookmark row.
  private(set) var images: [String: CGImage] = [:]
  private var stamps: [String: [FileStamp?]] = [:]
  /// The same keys, least recently shown first.
  private var order: [String] = []
  /// Loads rows have asked for and not been answered yet.
  private(set) var pending = 0
  private var generation = 0
  private var store: FaviconStore
  private let makeStore: (URL) -> FaviconStore
  private var root: URL
  weak var bookmarks: Bookmarks?

  /// Icons kept decoded, each no larger than 64 × 64 pixels.
  static let limit = 128

  init(
    root: URL,
    connect: @escaping @Sendable (URL) throws -> Connection = Connection.forReading
  ) {
    self.root = root
    makeStore = { FaviconStore(root: $0, connect: connect) }
    store = makeStore(root)
  }

  /// What the row may show: nothing unless the search is on, the row is a bookmark and a
  /// real profile saves it.
  func request(for row: String) -> Request? {
    guard let bookmarks, bookmarks.enabled, let entry = bookmarks.index.entry(forRow: row),
      !entry.profiles.isEmpty
    else { return nil }
    return Request(generation: generation, key: row, page: entry.bookmark.url, profiles: entry.profiles)
  }

  func image(for key: String) -> CGImage? { images[key] }

  /// Lookups sent to Chrome's stores so far, for the tests.
  func queries() async -> Int { await store.queries }

  /// Runs while the row is on screen. A load the row no longer waits for is dropped.
  func load(_ request: Request) async {
    let key = request.key
    guard !Task.isCancelled, self.request(for: key) == request else { return }
    pending += 1
    defer { pending -= 1 }
    let store = store
    let before = await store.stamps(request.profiles)
    guard !Task.isCancelled, self.request(for: key) == request else { return }
    if images[key] != nil, stamps[key] == before {
      touch(key)
      return
    }
    images[key] = nil
    stamps[key] = nil
    order.removeAll { $0 == key }
    let image = await store.icon(for: request.page, profiles: request.profiles)
    guard let image, !Task.isCancelled, self.request(for: key) == request,
      before == (await store.stamps(request.profiles)),
      !Task.isCancelled, self.request(for: key) == request else { return }
    stamps[key] = before
    keep(image, for: key)
  }

  /// SwiftUI cancels this task when the row leaves the screen. Only a changed file
  /// resets the retry budget. Unchanged failures do not keep opening SQLite.
  func watch(_ request: Request) async {
    guard !Task.isCancelled, self.request(for: request.key) == request else { return }
    let store = store
    var seen = await store.stamps(request.profiles)
    var retries = 0
    await load(request)
    while !Task.isCancelled, self.request(for: request.key) == request {
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      guard !Task.isCancelled, self.request(for: request.key) == request else { return }
      let current = await store.stamps(request.profiles)
      if current != seen {
        seen = current
        retries = 0
      } else if retries < 2, let retry = await store.retryDate(request.profiles), retry <= Date() {
        retries += 1
        guard !Task.isCancelled, self.request(for: request.key) == request else { return }
        images[request.key] = nil
      } else {
        continue
      }
      await load(request)
    }
  }

  /// Forgets every icon and abandons the loads in flight.
  func clear(root: URL? = nil) {
    if let root { self.root = root }
    generation += 1
    images = [:]
    stamps = [:]
    order = []
    let previous = store
    store = makeStore(self.root)
    Task { await previous.clear() }
  }

  private func keep(_ image: CGImage, for key: String) {
    images[key] = image
    touch(key)
    while order.count > Self.limit {
      let oldest = order.removeFirst()
      if oldest != key { images[oldest] = nil; stamps[oldest] = nil }
    }
  }

  private func touch(_ key: String) {
    if let at = order.firstIndex(of: key) { order.remove(at: at) }
    order.append(key)
  }
}

/// A bookmark row's icon: Chrome's own picture for the site once it has arrived, the
/// bookmark tile until then and whenever there is none. The view keeps no picture itself.
struct BookmarkIcon: View {
  let icons: BookmarkIcons
  let request: BookmarkIcons.Request

  var body: some View {
    Group {
      if let image = icons.image(for: request.key) {
        Image(decorative: image, scale: 2).interpolation(.high)
          .resizable().scaledToFit()
      } else {
        SymbolTile(symbol: "bookmark.fill", color: .blue)
      }
    }
    .frame(width: 30, height: 30)
    .task(id: request) { await icons.watch(request) }
  }
}
