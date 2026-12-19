import Foundation

struct Ranking: Sendable, Codable {
  struct Visit: Sendable, Codable {
    let query: String
    let time: Date
  }
  var learning: Learning?
  var smart: Learning {
    get { learning ?? Learning() }
    set { learning = newValue }
  }

  mutating func expire(_ now: Date) {
    history = history.compactMapValues {
      let kept = $0.filter { now.timeIntervalSince($0.time) < 90 * 86400 }
      return kept.isEmpty ? nil : kept
    }
    if history.count > 512 {
      let oldest = history.keys.sorted { history[$0]!.last!.time < history[$1]!.last!.time }
      for id in oldest.prefix(history.count - 512) { history[id] = nil }
    }
  }

  var history: [String: [Visit]] = [:]
  var aliases: [String: String] = [:]
  var disabled = Set<String>()

  mutating func record(_ id: String, query: String, now: Date = .now) {
    guard smart.enabled else { return }
    smart.record("app:" + id, query: query, now: now)
    let recent = history[id, default: []].suffix(19)
    history[id] = recent + [Visit(query: smart.token(Fuzzy.normalize(query)) ?? "", time: now)]
    expire(now)
  }

  mutating func alias(_ name: String, for id: String) -> Bool {
    guard name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }),
      !aliases.contains(where: { $0.key != id && $0.value == name })
    else { return false }
    aliases[id] = name.isEmpty ? nil : name
    return true
  }

  func boost(_ id: String, query: String, now: Date) -> Double {
    boost(id, token: smart.token(query), empty: query.isEmpty, now: now)
  }

  func boost(_ id: String, token: String?, empty: Bool, now: Date) -> Double {
    var global = 0.0
    var specific = 0.0
    for visit in history[id] ?? [] {
      guard now.timeIntervalSince(visit.time) < 90 * 86400 else { continue }
      let weight = exp2(-max(0, now.timeIntervalSince(visit.time)) / (14 * 86400))
      global += weight
      if visit.query == token { specific += weight }
    }
    return empty ? global : (5 * global + 12 * specific) / 20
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
