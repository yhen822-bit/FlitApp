import Foundation

// One parsed instant, in Unix milliseconds.
struct InstantTimestamp: Equatable, Sendable {
  let milliseconds: Int64

  /// Unix seconds (10 digits), milliseconds (13 digits) or an ISO-like calendar
  /// time. A time without a zone is read in `timeZone`; an explicit offset wins.
  static func parse(_ value: String, timeZone: TimeZone = .current) -> InstantTimestamp? {
    guard value.utf8.count <= 32 else { return nil }
    let digits = value.hasPrefix("-") ? value.dropFirst() : value[...]
    if let n = Int64(value), digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
      if digits.count == 10 || value == "0" { return InstantTimestamp(milliseconds: n * 1000) }
      if digits.count == 13 { return InstantTimestamp(milliseconds: n) }
    }
    guard value.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}([T ][0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,3})?(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])?)?$"#,
      options: .regularExpression) != nil else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    let zoneSpecified = value.dropFirst(19).contains { "Z+-".contains($0) }
    formatter.timeZone = zoneSpecified ? .gmt : timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let base = value.count == 10 ? value + " 00:00:00"
      : String(value.prefix(19)).replacingOccurrences(of: "T", with: " ")
    guard let date = formatter.date(from: base), formatter.string(from: date) == base else { return nil }
    // Missing wall times fail the round trip above. A repeated wall time
    // requires an explicit offset so both entry points select the same instant.
    if !zoneSpecified {
      var calendar = Calendar(identifier: .iso8601)
      calendar.timeZone = timeZone
      let time = calendar.dateComponents([.hour, .minute, .second], from: date)
      guard let h = time.hour, let m = time.minute, let s = time.second else { return nil }
      func resolve(_ policy: Calendar.RepeatedTimePolicy) -> Date? {
        calendar.date(bySettingHour: h, minute: m, second: s, of: date,
          matchingPolicy: .strict, repeatedTimePolicy: policy)
      }
      guard resolve(.first) == date, resolve(.last) == date else { return nil }
    }
    var suffix = value.dropFirst(19)
    var fractional = 0
    if suffix.first == "." {
      let fraction = suffix.dropFirst().prefix(while: \.isNumber)
      fractional = Int((String(fraction) + "00").prefix(3)) ?? 0
      suffix = suffix.dropFirst(fraction.count + 1)
    }
    var offset = 0
    if suffix.count == 6, let hours = Int(suffix.dropFirst().prefix(2)), let minutes = Int(suffix.suffix(2)) {
      offset = (hours * 60 + minutes) * (suffix.first == "-" ? -60 : 60)
    }
    return InstantTimestamp(
      milliseconds: (Int64(date.timeIntervalSince1970.rounded()) - Int64(offset)) * 1000 + Int64(fractional))
  }
}
