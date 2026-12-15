import Foundation
import Testing
import os

@testable import Flit

private final class IconTransport: URLProtocol {
  static let requests = OSAllocatedUnfairLock(initialState: [URLRequest]())
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    Self.requests.withLock { [request] in $0.append(request) }
    let url = request.url!
    let response = HTTPURLResponse(
      url: url, statusCode: url.host == "missing.invalid" ? 404 : 200,
      httpVersion: "HTTP/1.1", headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data([1, 2, 3]))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {
    // Delivery is synchronous, with no pending work to cancel.
  }
}

@Test func iconRequestsRespectPreference() async throws {
  let loader = IconLoader(transport: IconTransport.self)
  let original = "https://example.invalid/private/path?q=secret"
  let icon = try #require(IconLoader.site(original))
  let raw = try #require(URL(string: original))
  let off = await loader.icon(icon, enabled: false)
  let unsafe = await loader.icon(raw, enabled: true)
  #expect(off == nil && unsafe == nil)
  #expect(IconTransport.requests.withLock { $0.isEmpty })
  let fetched = await loader.icon(icon, enabled: true)
  let cached = await loader.icon(icon, enabled: true)
  let hidden = await loader.icon(icon, enabled: false)
  #expect(fetched == Data([1, 2, 3]) && cached == fetched && hidden == nil)
  let requests = IconTransport.requests.withLock { $0 }
  #expect(requests.count == 1)
  let request = try #require(requests.first)
  #expect(request.url?.absoluteString == "https://example.invalid/favicon.ico")
  for key in ["Cookie", "Authorization", "Referer"] {
    #expect(request.value(forHTTPHeaderField: key) == nil)
  }
  let missing = try #require(IconLoader.site("https://missing.invalid"))
  let fallback = await loader.icon(missing, enabled: true)
  #expect(fallback == nil)
}
