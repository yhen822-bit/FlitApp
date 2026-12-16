import CryptoKit
import Foundation

enum UpdateFailure: String, Error {
  case unavailable = "未找到公开版本或附件，请稍后重试。"
  case release = "正式版信息或安装包不完整，请稍后重试。"
  case network = "下载失败，请检查网络后重试。"
  case checksum = "安装包校验失败，已停止更新。"
  case invalid = "签名、版本、架构或应用标识不匹配，已停止更新。"
  case path = "无法写入安装位置。请从可写的应用程序目录运行，勿直接从磁盘映像启动。"
  case install = "安装失败，请检查磁盘空间和系统安全提示后重试。"
}

struct RateLimit: Error {
  let until: Date

  init?(_ response: HTTPURLResponse, now: Date = Date()) {
    guard [403, 429].contains(response.statusCode) else { return nil }
    let delay = Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
    let reset =
      response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
      ? Int(response.value(forHTTPHeaderField: "X-RateLimit-Reset") ?? "") ?? 0 : 0
    until = max(
      now.addingTimeInterval(Double(max(delay, 60))), Date(timeIntervalSince1970: Double(reset)))
  }
}

struct Release: Decodable, Sendable {
  struct Asset: Decodable, Sendable {
    let name: String
    let id: Int
    let size: Int64
  }
  let tag_name: String
  let draft, prerelease: Bool
  let assets: [Asset]
  let body: String?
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
    guard matches.count == 1, let item = matches.first, item.id > 0,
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
    guard let url, url.scheme == "https", url.user == nil, url.password == nil,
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
    completionHandler(Self.redirect(request.url))
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    if totalBytesWritten > abs(size) { downloadTask.cancel() }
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
      guard size < 0 ? length <= -size : length == size else { throw UpdateFailure.network }
      try FileManager.default.moveItem(at: location, to: file)
    } catch {
      completion.continuation.finish(throwing: error)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    completion.continuation.finish(throwing: error)
  }

  static func endpoint(_ route: String) throws -> URL {
    if route != "latest" {
      guard let id = Int(route.dropFirst("assets/".count)), id > 0,
        route == "assets/\(id)"
      else { throw UpdateFailure.release }
    }
    return URL(string: "https://api.github.com/repos/yhen822-bit/FlitApp/releases/" + route)!
  }

  fileprivate func fetch(_ route: String) async throws -> URL {
    let config = URLSessionConfiguration.ephemeral
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForResource = 600
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: try Self.endpoint(route))
    request.setValue("Flit-Updater", forHTTPHeaderField: "User-Agent")
    request.setValue(
      size < 0 ? "application/vnd.github+json" : "application/octet-stream",
      forHTTPHeaderField: "Accept")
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

  static func latest() async throws -> Release {
    let file = try await Transfer(size: -2_000_000) { _ in }.fetch("latest")
    defer { try? FileManager.default.removeItem(at: file) }
    return try JSONDecoder().decode(Release.self, from: Data(contentsOf: file))
  }
}

extension Release.Asset {
  func download(progress: @escaping UpdateProgress = { _ in }) async throws -> URL {
    try await Transfer(size: size, progress: progress).fetch("assets/\(id)")
  }
}
