import Foundation

extension AwakeRequest {
  static let rows = [
    ResultRow(id: "awake.start", title: start, subtitle: manualTitle,
      symbol: "cup.and.saucer", group: Strings.commands, terms: ["keep awake", "caffeinate"],
      awake: .manual),
    ResultRow(id: "awake.stop", title: end, subtitle: "结束 Flit 防休眠",
      symbol: "moon", group: Strings.commands, terms: ["sleep again"], awake: .stop),
  ]

  static func match(_ query: String, visible: [ResultRow], now: Date = Date()) -> ResultRow? {
    guard let request = parse(query, now: now) else { return nil }
    let stop = query.hasPrefix(end) || query.lowercased().hasPrefix("sleep again")
    guard var row = visible.first(where: { $0.awake == (stop ? .stop : .manual) }) else { return nil }
    row.awake = request
    row.subtitle = request.detail(now: now)
    if request == .invalid {
      return ResultRow(id: row.id, title: "参数无效", subtitle: row.subtitle,
        symbol: "exclamationmark.triangle", group: Strings.commands, awake: .invalid)
    }
    return row
  }
}
