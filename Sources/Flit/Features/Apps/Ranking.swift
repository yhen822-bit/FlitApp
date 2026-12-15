import Foundation

struct Ranking: Sendable, Codable {
  struct Visit: Sendable, Codable {
    let query: String
    let time: Date
  }
  var history: [String: [Visit]] = [:]
  var aliases: [String: String] = [:]
  var disabled = Set<String>()

  mutating func record(_ id: String, query: String, now: Date = .now) {
    let recent = history[id, default: []].suffix(19)
    history[id] = recent + [Visit(query: Fuzzy.normalize(query), time: now)]
  }

  mutating func alias(_ name: String, for id: String) -> Bool {
    guard name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }),
      !aliases.contains(where: { $0.key != id && $0.value == name })
    else { return false }
    aliases[id] = name.isEmpty ? nil : name
    return true
  }

  func boost(_ id: String, query: String, now: Date) -> Double {
    var global = 0.0
    var specific = 0.0
    for visit in history[id] ?? [] {
      let weight = exp2(-max(0, now.timeIntervalSince(visit.time)) / (14 * 86400))
      global += weight
      if visit.query == query { specific += weight }
    }
    return query.isEmpty ? global : (5 * global + 12 * specific) / 20
  }

  func rows(_ apps: [IndexedApp]) -> [ResultRow] {
    apps.enumerated().compactMap { index, app in
      guard !disabled.contains(app.id) else { return nil }
      var row = app.row
      row.sortIndex = index
      if let alias = aliases[app.id] {
        row.alias = alias
        row.terms.append(alias)
        row.subtitle = alias
      }
      return row
    }
  }
}
