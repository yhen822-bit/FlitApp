import Foundation

enum Fuzzy {
  static func normalize(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  static func terms(_ names: [String]) -> [String] {
    var set = Set<String>()
    for name in names {
      let normalized = normalize(name)
      if normalized.isEmpty { continue }
      set.insert(normalized)
      if normalized.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
        let latin = normalized.applyingTransform(.mandarinToLatin, reverse: false)?
          .folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX"))
      {
        let words = latin.split(whereSeparator: \.isWhitespace)
        set.insert(words.joined())
        set.insert(String(words.compactMap(\.first)))
      }
    }
    return set.sorted()
  }

  static func score(_ query: String, in text: String) -> Double? {
    if query.isEmpty { return 0 }
    if text == query { return 100 }
    let penalty = min(9, Double(text.count - query.count) * 0.25)
    if text.hasPrefix(query) { return 80 - penalty }
    if text.contains(where: { $0.isWhitespace || $0 == "-" || $0 == "." }) {
      let initials = text.split { $0.isWhitespace || $0 == "-" || $0 == "." }.compactMap(\.first)
      if initials.starts(with: query) { return 65 - penalty }
    }
    if text.contains(query) { return 50 - penalty }
    var cursor = query.startIndex
    var gaps = 0
    for char in text {
      if char == query[cursor] {
        cursor = query.index(after: cursor)
        if cursor == query.endIndex { return 35 - min(9, penalty + Double(gaps)) }
      } else if cursor != query.startIndex {
        gaps += 1
      }
    }
    return nil
  }

  static func search(
    _ items: [ResultRow], query: String, ranking: Ranking = Ranking(), now: Date = .now
  ) -> [ResultRow] {
    search(sections: [items], query: query, ranking: ranking, now: now)
  }

  /// Sections are read in place so that a large bookmark index is never copied per keystroke.
  /// `prescored` rows join the ranking as they are.
  static func search(
    sections: [[ResultRow]], query: String, ranking: Ranking = Ranking(), now: Date = .now,
    prescored: [(ResultRow, Double)] = []
  ) -> [ResultRow] {
    let needle = normalize(query)
    let smart = ranking.smart
    let token = ranking.history.isEmpty ? nil : smart.token(needle)
    let weights = smart.weights(needle, now: now)
    var scored: [(ResultRow, Double)] = prescored
    for items in sections {
      for item in items {
        if Task.isCancelled { return [] }
        let terms =
          item.terms.isEmpty ? [normalize(item.title), normalize(item.subtitle)] : item.terms
        guard let best = terms.compactMap({ score(needle, in: $0) }).max() else { continue }
        let bonus =
          item.id.hasPrefix("app:")
          ? ranking.boost(String(item.id.dropFirst(4)), token: weights.isEmpty ? token : nil, empty: needle.isEmpty, now: now) : 0
        scored.append((item, item.alias == needle ? 1000 : best + bonus))
      }
    }
    // Keep section order independent of learned choices.
    var leaders = [String: Double]()
    if !weights.isEmpty {
      for i in scored.indices {
        let (row, base) = scored[i]
        leaders[row.group] = max(leaders[row.group] ?? -.infinity, base)
        guard let weight = weights[smart.target(row.id)], base < 1000 else { continue }
        let limit = row.group == Strings.chromeBookmarks ? 95.0 : 100.0
        if base < limit { scored[i].1 = min(limit - 0.01, base + weight) }
      }
    }
    scored.sort {
      if $0.1 != $1.1 { return $0.1 > $1.1 }
      if let a = $0.0.sortIndex, let b = $1.0.sortIndex { return a < b }
      let order = $0.0.title.localizedStandardCompare($1.0.title)
      return order == .orderedSame ? $0.0.id < $1.0.id : order == .orderedAscending
    }
    var groups: [String] = []
    var rows: [String: [ResultRow]] = [:]
    for (item, _) in scored {
      if rows[item.group] == nil { groups.append(item.group) }
      rows[item.group, default: []].append(item)
    }
    let priority = [Strings.apps, Strings.links, Strings.commands, Strings.chromeBookmarks]
    groups.sort { lhs, rhs in
      let a = leaders[lhs] ?? scored.first { $0.0.group == lhs }?.1 ?? 0
      let b = leaders[rhs] ?? scored.first { $0.0.group == rhs }?.1 ?? 0
      return a == b
        ? (priority.firstIndex(of: lhs) ?? priority.count) < (priority.firstIndex(of: rhs) ?? priority.count)
        : a > b
    }
    return groups.flatMap { rows[$0] ?? [] }
  }
}
