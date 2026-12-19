import AppKit

enum SelectionServicesLocal {
  // This payload deliberately carries no source application, selection range or write action.
  struct OCRResult: Sendable {
    let text: String
  }

  static func recognize(
    png: Data, accurate: Bool = true,
    reader: @Sendable (Data, Bool) throws -> String = Media.recognize
  ) async throws -> OCRResult {
    try Task.checkCancellation()
    let text: String
    do { text = try reader(png, accurate) }
    catch {
      try Task.checkCancellation()
      throw SelectionServicesError.ocr
    }
    try Task.checkCancellation()
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw SelectionServicesError.ocr
    }
    return OCRResult(text: text)
  }

  @MainActor
  static func reveal(
    _ path: String, userRequested: Bool,
    show: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
  ) async throws {
    guard userRequested else { throw SelectionServicesError.denied }
    try Task.checkCancellation()
    guard let url = await localURL(path) else { throw SelectionServicesError.invalidTarget }
    try Task.checkCancellation()
    show(url)
  }

  // Refuse remote and automount roots before probing any path component.
  private static func localURL(_ path: String) async -> URL? {
    guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("//"),
      path.utf8.count < MAXPATHLEN else { return nil }
    var mounts: UnsafeMutablePointer<statfs>?
    let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
    guard count > 0, let mounts else { return nil }
    defer { free(mounts) }
    var excluded = Set(["/net", "/network", "/volumes", "/automount", "/dev"])
    for var mount in UnsafeBufferPointer(start: mounts, count: Int(count)) {
      let kind = withUnsafeBytes(of: &mount.f_fstypename) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      if mount.f_flags & UInt32(MNT_LOCAL) == 0 || kind == "autofs" {
        let root = withUnsafeBytes(of: &mount.f_mntonname) {
          String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        excluded.insert(root.lowercased())
      }
    }
    return checkedURL(path, excluded: excluded)
  }

  static func checkedURL(_ path: String, excluded: Set<String>) -> URL? {
    var prefix = ""
    var folder = false
    for segment in path.split(separator: "/") {
      guard segment != ".", segment != "..", !Task.isCancelled else { return nil }
      prefix += "/" + segment
      guard !excluded.contains(prefix.lowercased()) else { return nil }
      var info = stat()
      var volume = statfs()
      guard lstat(prefix, &info) == 0, info.st_mode & S_IFMT != S_IFLNK,
        statfs(prefix, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0
      else { return nil }
      folder = info.st_mode & S_IFMT == S_IFDIR
      guard folder || info.st_mode & S_IFMT == S_IFREG else { return nil }
    }
    guard !prefix.isEmpty else { return nil }
    return URL(fileURLWithPath: prefix, isDirectory: folder)
  }
}
