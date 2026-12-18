import CryptoKit
import Foundation

enum UpdateFailure: String, Error {
  case unavailable = "未找到公开版本或附件，请稍后重试。"
  case release = "正式版信息或安装包不完整，请稍后重试。"
  case network = "下载失败，请检查网络后重试。"
  case connection = "暂时无法连接更新服务器，请检查网络。"
  case checksum = "安装包校验失败，已停止更新。"
  case invalid = "签名、版本、架构或应用标识不匹配，已停止更新。"
  case path = "无法写入安装位置。请从可写的应用程序目录运行，勿直接从磁盘映像启动。"
  case install = "安装失败，请检查磁盘空间和系统安全提示后重试。"
}

enum UpdateEndpoint: String, Sendable {
  case latest, downloads
  var key: String { "updateRetry." + rawValue }
}

struct RateLimit: Error {
  let endpoint: UpdateEndpoint
  let until: Date

  init(endpoint: UpdateEndpoint, until: Date) {
    self.endpoint = endpoint
    self.until = until
  }

  init?(_ response: HTTPURLResponse, endpoint: UpdateEndpoint = .downloads, now: Date = Date()) {
    let retry = response.value(forHTTPHeaderField: "Retry-After")
    guard [403, 429].contains(response.statusCode)
      || (response.statusCode == 503 && retry != nil) else { return nil }
    self.endpoint = endpoint
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    let delay = max(Double(retry ?? "") ?? 0, retry.flatMap(formatter.date)?.timeIntervalSince(now) ?? 0)
    let reset =
      response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
      ? Int(response.value(forHTTPHeaderField: "X-RateLimit-Reset") ?? "") ?? 0 : 0
    until = max(
      now.addingTimeInterval(max(delay, 60)), Date(timeIntervalSince1970: Double(reset)))
  }
}

struct Release: Sendable {
  struct Asset: Sendable {
    let name: String
    let url: URL
    let size: Int64
  }
  let tag_name: String
  let draft, prerelease: Bool
  let assets: [Asset]
  var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }
  var name: String { "Flit-\(version)-arm64.dmg" }

  static func numbers(_ version: String) throws -> [Int] {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else { throw UpdateFailure.release }
    return try parts.map {
      guard let n = Int($0), n >= 0, String(n) == $0 else { throw UpdateFailure.release }
      return n
    }
  }

  func newer(than current: String) throws -> Bool {
    guard !draft, !prerelease else { throw UpdateFailure.release }
    return try Self.numbers(current).lexicographicallyPrecedes(Self.numbers(version))
  }

  func asset(_ suffix: String = "") throws -> Asset {
    let matches = assets.filter { $0.name == name + suffix }
    guard matches.count == 1, let item = matches.first, item.url.absoluteString == Transfer.base + "download/" + tag_name + "/" + item.name,
      (1...(suffix.isEmpty ? 512_000_000 : 4096)).contains(item.size)
    else { throw UpdateFailure.release }
    return item
  }

  func verify(_ file: URL, checksum: Data) throws {
    let digest = SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
      .map { String(format: "%02x", $0) }.joined()
    let fields = String(decoding: checksum, as: UTF8.self).split(whereSeparator: \.isWhitespace)
    guard fields.count == 2, fields[0] == digest, fields[1] == name else {
      throw UpdateFailure.checksum
    }
  }
}

typealias UpdateProgress = @Sendable (Double) -> Void

final class Transfer: NSObject, URLSessionDownloadDelegate {
  private let completion = AsyncThrowingStream<Void, Error>.makeStream()
  private let file = FileManager.default.temporaryDirectory.appending(
    path: UUID().uuidString + ".dmg")
  let size: Int64
  let progress: UpdateProgress
  init(size: Int64, progress: @escaping UpdateProgress) {
    self.size = size
    self.progress = progress
  }

  static func redirect(_ url: URL?) -> URLRequest? {
    guard let url, url.scheme == "https", url.fragment == nil, url.user == nil, url.password == nil,
      url.port == nil || url.port == 443,
      ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host)
    else { return nil }
    return URLRequest(url: url)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    guard response.url == task.originalRequest?.url else { return completionHandler(nil) }
    completionHandler(Self.redirect(request.url))
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    guard let response = downloadTask.response as? HTTPURLResponse else { return }
    if let limit = RateLimit(response) {
      completion.continuation.finish(throwing: limit)
      downloadTask.cancel()
      return
    }
    if totalBytesWritten > size { downloadTask.cancel() }
    if size > 0 { progress(Double(totalBytesWritten) / Double(size)) }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    do {
      guard let response = downloadTask.response as? HTTPURLResponse else {
        throw UpdateFailure.network
      }
      if let limit = RateLimit(response) { throw limit }
      let code = response.statusCode
      guard code == 200 else {
        throw code == 404 ? UpdateFailure.unavailable : UpdateFailure.network
      }
      let length = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard length == size else { throw UpdateFailure.network }
      try FileManager.default.moveItem(at: location, to: file)
    } catch {
      completion.continuation.finish(throwing: error)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    completion.continuation.finish(throwing: error)
  }

  static let base = "https://github.com/yhen822-bit/FlitApp/releases/"

  static func tag(from location: String?) throws -> String {
    let prefix = base + "tag/v"
    guard let location, location.hasPrefix(prefix) else { throw UpdateFailure.release }
    let version = String(location.dropFirst(prefix.count))
    _ = try Release.numbers(version)
    return "v" + version
  }

  static var configuration: URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 600
    return config
  }

  fileprivate func fetch(_ url: URL) async throws -> URL {
    let session = URLSession(configuration: Self.configuration, delegate: self, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.setValue("Flit-Updater", forHTTPHeaderField: "User-Agent")
    let task = session.downloadTask(with: request)
    task.resume()
    do {
      try await withTaskCancellationHandler {
        // Drain the delegate before removing the temporary file on cancellation.
        let waiter = Task.detached { [completion] in
          var iterator = completion.stream.makeAsyncIterator()
          _ = try await iterator.next()
        }
        try await waiter.value
      } onCancel: {
        task.cancel()
      }
      try Task.checkCancellation()
      return file
    } catch {
      try? FileManager.default.removeItem(at: file)
      throw error
    }
  }

  // Inspect Location without visiting arbitrary targets or parsing release HTML.
  final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  static func latest(current: String, blockedDownload: RateLimit? = nil) async throws -> Release {
    let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    func head(_ url: URL, endpoint: UpdateEndpoint) async throws -> HTTPURLResponse {
      var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
      request.httpMethod = "HEAD"
      request.setValue("Flit-Updater", forHTTPHeaderField: "User-Agent")
      let (_, raw) = try await session.data(for: request)
      guard let response = raw as? HTTPURLResponse else { throw UpdateFailure.network }
      if let limit = RateLimit(response, endpoint: endpoint) { throw limit }
      if response.statusCode == 404 { throw UpdateFailure.unavailable }
      return response
    }
    let response = try await head(URL(string: base + "latest")!, endpoint: .latest)
    guard response.statusCode == 302 else { throw UpdateFailure.release }
    let tag = try tag(from: response.value(forHTTPHeaderField: "Location"))
    let release = Release(tag_name: tag, draft: false, prerelease: false, assets: [])
    guard try release.newer(than: current) else { return release }
    if let blockedDownload { throw blockedDownload }
    var assets = [Release.Asset]()
    for suffix in [".sha256", ""] {
      let name = release.name + suffix
      let url = URL(string: base + "download/" + tag + "/" + name)!
      var result = try await head(url, endpoint: .downloads)
      if result.statusCode == 302 {
        guard let location = result.value(forHTTPHeaderField: "Location"),
          let target = redirect(URL(string: location))?.url else { throw UpdateFailure.release }
        result = try await head(target, endpoint: .downloads)
      }
      guard result.statusCode == 200, let length = result.value(forHTTPHeaderField: "Content-Length"),
        let size = Int64(length) else { throw UpdateFailure.release }
      assets.append(.init(name: name, url: url, size: size))
    }
    let ready = Release(tag_name: tag, draft: false, prerelease: false, assets: assets)
    _ = try ready.asset()
    _ = try ready.asset(".sha256")
    return ready
  }
}

extension Release {
  func checksum() async throws -> Data {
    let file = try await asset(".sha256").download()
    defer { try? FileManager.default.removeItem(at: file) }
    return try Data(contentsOf: file)
  }

  func prepare(_ installer: Installer, progress: @escaping UpdateProgress) async throws {
    let sum = try await checksum()
    try Task.checkCancellation()
    let file = try await asset().download(progress: progress)
    defer { try? FileManager.default.removeItem(at: file) }
    try Task.checkCancellation()
    try verify(file, checksum: sum)
    try Task.checkCancellation()
    do { try installer.prepare(image: file, release: self) } catch let error as UpdateFailure {
      throw error
    } catch { throw UpdateFailure.install }
  }
}

extension Release.Asset {
  func download(progress: @escaping UpdateProgress = { _ in }) async throws -> URL {
    try await Transfer(size: size, progress: progress).fetch(url)
  }
}
