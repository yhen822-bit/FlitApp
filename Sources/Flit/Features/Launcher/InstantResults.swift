import Foundation

enum InstantResults {
  typealias Engine = @Sendable (String, Date, TimeZone) -> [(label: String, value: String)]
  static let engines: [Engine] = [InstantMath.evaluate]

  static func merge(_ rows: [ResultRow], input: String, now: Date = .now,
    timeZone: TimeZone = .current, providers: [Engine] = engines) -> [ResultRow]
  {
    guard input.utf8.count <= 256, !Task.isCancelled else { return rows }
    let query = input.trimmingCharacters(in: .whitespaces)
    let forced = query.first == "="
    var answers = [ResultRow]()
    for provider in providers {
      let values = provider(query, now, timeZone)
      for (label, value) in values where !value.isEmpty {
        answers.append(ResultRow(
          id: "instant:\(answers.count):\(input):\(value)", title: value, subtitle: label,
          symbol: "equal", group: Strings.instantResult, instantInput: input))
      }
      if !answers.isEmpty { break }
    }
    guard !answers.isEmpty else { return rows }
    let needle = Fuzzy.normalize(query)
    guard !forced, let exact = rows.first(where: { $0.alias == needle })
      ?? rows.first(where: { Fuzzy.normalize($0.title) == needle })
    else { return answers + rows }
    // Keep the winning section contiguous, including its fuzzy matches.
    return [exact] + rows.filter { $0.group == exact.group && $0.id != exact.id }
      + answers + rows.filter { $0.group != exact.group }
  }
}
