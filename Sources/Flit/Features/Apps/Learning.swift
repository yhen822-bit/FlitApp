import CryptoKit
import Foundation

struct Learning: Codable, Sendable {
  struct Choice: Codable, Sendable {
    let query: String
    let target: String
    let date: Date
  }

  var enabled = true
  var choices: [Choice] = []
  var key = Learning.sessionKey
  private static let sessionKey = SymmetricKey(size: .bits256)
  private enum CodingKeys: CodingKey { case enabled, choices }

  func token(_ query: String) -> String? {
    guard !query.isEmpty, query.utf8.count <= 24, query.count <= 8,
      query.unicodeScalars.allSatisfy({
        (97...122).contains($0.value) || (0x3400...0x9fff).contains($0.value)
      }) else { return nil }
    return digest("query:" + query)
  }

  private func digest(_ value: String) -> String {
    let mac = HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: key)
    return Data(mac.prefix(16)).base64EncodedString()
  }

  // Link IDs include names. Bookmark IDs are already opaque and app IDs are bundle IDs.
  func target(_ id: String) -> String {
    id.hasPrefix("link:") ? "link:" + digest(id) : id
  }

  mutating func prune(_ now: Date) {
    choices.removeAll { now.timeIntervalSince($0.date) >= 90 * 86400 }
    choices.removeFirst(max(0, choices.count - 512))
  }

  mutating func record(_ id: String, query: String, now: Date) {
    guard enabled, let query = token(Fuzzy.normalize(query)) else { return }
    choices.append(Choice(query: query, target: target(id), date: now))
    prune(now)
  }

  func weights(_ query: String, now: Date) -> [String: Double] {
    guard enabled, !choices.isEmpty, let token = token(query) else { return [:] }
    var weights = [String: Double]()
    var discount = 1.0
    for choice in choices.reversed() where choice.query == token {
      let age = max(0, now.timeIntervalSince(choice.date))
      guard age < 90 * 86400 else { continue }
      weights[choice.target, default: 0] += discount * 3 * exp2(-age / (14 * 86400))
      discount *= 0.8
      if discount < 0.001 { break }
    }
    return weights
  }
}

extension Storage {
  func loadRanking() throws -> Ranking {
    let url = root.appending(path: "Ranking.key")
    let bytes: Data
    if FileManager.default.fileExists(atPath: url.path) {
      bytes = try Data(contentsOf: url)
      guard bytes.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
    } else {
      bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
      try bytes.write(to: url, options: .withoutOverwriting)
    }
    var rank = try load(Ranking.self, scope: "apps")["ranking"] ?? Ranking()
    var model = rank.learning ?? Learning()
    model.key = SymmetricKey(data: bytes)
    model.prune(.now)
    if rank.learning == nil {
      rank.history = rank.history.mapValues { visits in
        visits.map { Ranking.Visit(query: model.token($0.query) ?? "", time: $0.time) }
      }
    }
    rank.learning = model
    rank.expire(.now)
    try save(["ranking": rank], scope: "apps")
    return rank
  }
}
