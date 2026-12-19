import Foundation

/// No associated paths or underlying NSError values reach observation or diagnostics.
enum BookmarkIssue: Int, Error {
  // Prefer an access failure over a misleading absence or parse error.
  case denied, linked, invalidPath, unreadable, encrypted, noFiles, missing

  init(_ code: Int32) {
    switch code {
    case EACCES, EPERM: self = .denied
    case ELOOP, EMLINK: self = .linked
    case ENOENT: self = .missing
    case ENOTDIR, EISDIR: self = .invalidPath
    default: self = .unreadable
    }
  }

  var message: String {
    switch self {
    case .denied: Strings.bookmarksDenied
    case .linked: Strings.bookmarksLinked
    case .invalidPath: Strings.bookmarksInvalid
    case .unreadable: Strings.bookmarksUnreadable
    case .encrypted: Strings.bookmarksEncrypted
    case .noFiles: Strings.bookmarksNoFiles
    case .missing: Strings.bookmarksMissing
    }
  }
}

enum ChromeProfiles {
  /// Match Chrome's macOS policy parser. Ignore ordinary writable preferences and
  /// unsupported variable expansions. Do not enumerate running processes or arguments.
  static func managedRoot() -> URL? {
    let key = "UserDataDir" as CFString
    let app = "com.google.Chrome" as CFString
    guard CFPreferencesAppValueIsForced(key, app),
      let value = CFPreferencesCopyAppValue(key, app) as? String
    else { return nil }
    return localFolder(value)
  }

  static func localFolder(_ path: String) -> URL? {
    guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("${"),
      !path.contains("\0"), !path.hasPrefix("/net/"), !path.hasPrefix("/Network/"),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
      path.count > 1
    else { return nil }
    return URL(filePath: path, directoryHint: .isDirectory)
  }

  static func allowed(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix(".") && !name.contains("/")
      && !name.contains("\\") && !name.contains(":")
      && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      && !["guest profile", "system profile"].contains(name.lowercased())
  }

  static func directory(_ url: URL, listing: Bool = false) throws -> Int32 {
    let access = listing ? O_RDONLY : O_EVTONLY
    let fd = open(url.chromePath, O_DIRECTORY | access | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { throw BookmarkIssue(errno) }
    var volume = statfs()
    guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
      close(fd)
      throw BookmarkIssue.invalidPath
    }
    return fd
  }

  /// Enumerate the validated descriptor, never reopen a path through FileManager.
  /// Only actual child names become URLs. JSON keys are membership hints, never paths.
  static func discover(_ root: URL, single: Bool, report: (BookmarkIssue) -> Void) -> [URL] {
    guard !Task.isCancelled else { return [] }
    if single {
      guard allowed(root.lastPathComponent) else { report(.invalidPath); return [] }
      do { close(try directory(root)); return [root] }
      catch { report(error as? BookmarkIssue ?? .unreadable); return [] }
    }
    let fd: Int32
    do { fd = try directory(root, listing: true) }
    catch { report(error as? BookmarkIssue ?? .unreadable); return [] }
    guard let stream = fdopendir(fd) else {
      report(BookmarkIssue(errno))
      close(fd)
      return []
    }
    defer { closedir(stream) }
    let known = registered(in: root)
    var result = [URL]()
    while !Task.isCancelled {
      errno = 0
      guard let item = readdir(stream) else {
        if errno != 0 { report(BookmarkIssue(errno)) }
        break
      }
      let name = withUnsafeBytes(of: &item.pointee.d_name) {
        String(bytes: $0.prefix(Int(item.pointee.d_namlen)), encoding: .utf8)
      }
      guard let name, allowed(name) else { continue }
      let numbered = name.hasPrefix("Profile ") && name.utf8.count > 8
        && name.utf8.dropFirst(8).allSatisfy { (48...57).contains($0) }
      guard name == "Default" || numbered || known.contains(name) else { continue }
      let profile = root.appending(component: name, directoryHint: .isDirectory)
      do {
        close(try directory(profile))
        result.append(profile)
      } catch { report(error as? BookmarkIssue ?? .unreadable) }
    }
    return result.sorted { ChromeBookmarks.precedes($0.lastPathComponent, $1.lastPathComponent) }
  }

  /// Decode just the keys. Never retain account names, preferences or other state.
  private struct State: Decodable {
    struct Profiles: Decodable {
      struct Profile: Decodable {
        private enum Keys: CodingKey {}
        init(from decoder: Decoder) throws {
          _ = try decoder.container(keyedBy: Keys.self)
        }
      }
      let info_cache: [String: Profile]
    }
    let profile: Profiles
  }

  static func registered(in root: URL) -> Set<String> {
    let file = root.appending(component: "Local State", directoryHint: .notDirectory)
    let fd = open(file.chromePath, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { return [] }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size > 0, info.st_size <= 8 * 1024 * 1024,
      let data = try? handle.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size,
      let state = try? JSONDecoder().decode(State.self, from: data)
    else { return [] }
    return Set(state.profile.info_cache.keys.filter(allowed))
  }

  /// Name and file type only, relative to a verified directory. Never open a copy.
  static func encrypted(in profile: URL) -> Bool {
    guard let fd = try? directory(profile) else { return false }
    defer { close(fd) }
    var info = stat()
    return ["EncryptedBookmarks", "EncryptedAccountBookmarks", "EncryptedBookmarks2",
      "EncryptedAccountBookmarks2"].contains { (name: String) in
      fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
  }
}
