import Foundation

enum InstantResults {
  typealias Engine = @Sendable (String, Date, TimeZone) -> [(label: String, value: String)]
  typealias Provider = (symbol: String, evaluate: Engine)
  static let conversions: [Provider] = [
    ("clock", InstantTime.evaluate), ("arrow.left.arrow.right", InstantUnits.evaluate),
  ]

  static func merge(_ rows: [ResultRow], input: String, now: Date = .now,
    timeZone: TimeZone = .current, providers: [Provider] = conversions) -> [ResultRow]
  {
    guard input.utf8.count <= 256, !Task.isCancelled else { return rows }
    let query = input.trimmingCharacters(in: .whitespaces)
    let forced = query.first == "="
    // Explicit expressions override date and resolution syntax. Other forced
    // queries still support a conversion or city with an exact catalog match.
    let expression = forced ? String(query.dropFirst()).trimmingCharacters(in: .whitespaces) : query
    guard !expression.hasPrefix("=") else { return rows }
    var answers = [ResultRow]()
    // Small operands such as 12×12 are arithmetic. Allow explicit px and
    // x-separated sizes at any resolution supported by the units engine.
    let smallProduct = query.contains("×") && !query.hasSuffix("px")
      && query.wholeMatch(of: /[0-9]{3,6} *× *[0-9]{3,6}/) == nil
    let math: Provider = ("equal", { _, date, zone in
      InstantMath.evaluate(query, now: date, timeZone: zone)
    })
    let ordered = forced || smallProduct ? [math] + providers : providers + [math]
    for (symbol, evaluate) in ordered {
      guard !Task.isCancelled else { return rows }
      let values = evaluate(expression, now, timeZone)
      guard !values.isEmpty else { continue }
      let rgba = SelectionTools.parseColor(expression).map { color in
        UInt32(color.red) << 24 | UInt32(color.green) << 16 | UInt32(color.blue) << 8 | 255
      }
      for (label, value) in values where !value.isEmpty {
        answers.append(ResultRow(
          id: "instant:\(answers.count):\(input):\(value)", title: value, subtitle: label,
          symbol: symbol, group: Strings.instantResult, instantInput: input, rgba: rgba))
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
