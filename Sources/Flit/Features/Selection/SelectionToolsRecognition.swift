import Darwin
import Foundation

extension SelectionTools {
  static func webURL(_ value: String) -> URL? {
    guard value.utf8.count <= 4096,
      let url = URL(string: value, encodingInvalidCharacters: false),
      ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
      let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
      (0...65535).contains(url.port ?? 0) else { return nil }
    return url
  }

  /// http(s) addresses and bare "www." hosts. Parsing only; nothing is loaded.
  static func webAddress(_ value: String) -> URL? {
    if let url = webURL(value) { return url }
    guard value.utf8.count <= 4096, !value.contains("\\"),
      value.range(of: #"^www\.[^\s/\\]+\.[^\s/\\]+"#, options: [.regularExpression, .caseInsensitive]) != nil
    else { return nil }
    return webURL("https://" + value)
  }

  static func isIP(_ value: String) -> Bool {
    guard value.utf8.count <= 45, !value.utf8.contains(0) else { return false }
    var address = in6_addr()
    return inet_pton(AF_INET, value, &address) == 1 || inet_pton(AF_INET6, value, &address) == 1
  }

  static func isPath(_ value: String) -> Bool {
    value.utf8.count <= 4096 && (value.hasPrefix("/") || value.hasPrefix("~/"))
      && !value.hasPrefix("//") && value.rangeOfCharacter(from: .controlCharacters) == nil
  }

  static func parseColor(_ value: String) -> Color? {
    guard value.utf8.count <= 64 else { return nil }
    if value.hasPrefix("#") {
      let digits = value.dropFirst()
      guard [3, 6].contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isHexDigit })
      else { return nil }
      let expanded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
      guard let n = Int(expanded, radix: 16) else { return nil }
      return Color(red: UInt8(n >> 16), green: UInt8(n >> 8 & 255), blue: UInt8(n & 255))
    }
    guard value.lowercased().hasPrefix("rgb("), value.hasSuffix(")") else { return nil }
    let parts = value.dropFirst(4).dropLast().split(separator: ",", omittingEmptySubsequences: false)
    let bytes = parts.compactMap { part -> UInt8? in
      let s = part.trimmingCharacters(in: .whitespaces)
      return s.allSatisfy({ $0.isASCII && $0.isNumber }) ? UInt8(s) : nil
    }
    guard parts.count == 3, bytes.count == 3 else { return nil }
    return Color(red: bytes[0], green: bytes[1], blue: bytes[2])
  }

  /// "#123" is more often a reference than a color: a short hex form needs a letter.
  static func believableColor(_ value: String) -> Bool {
    guard value.hasPrefix("#"), value.dropFirst().count == 3 else { return true }
    return value.dropFirst().contains { ("a"..."f").contains(Character($0.lowercased())) }
  }

  /// Plain lowercase words are text even when they happen to decode.
  static func looksEncoded(_ value: String) -> Bool {
    !value.allSatisfy { $0.isLowercase }
  }

  struct Timestamp {
    let kind: Kind
    let ms: Int64
    var local: String {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = .current
      formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS XXX VV"
      return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
    var utc: String {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = .gmt
      formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
      return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// Weekday and distance for a calendar date.
    func describe(now: Date) -> String {
      var calendar = Calendar(identifier: .iso8601)
      calendar.timeZone = .current
      let date = Date(timeIntervalSince1970: Double(ms) / 1000)
      let names = ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"]
      let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: date).day ?? 0
      let distance = days == 0 ? "今天" : days > 0 ? "还有 \(days) 天" : "\(-days) 天前"
      return names[calendar.component(.weekday, from: date) - 1] + " · " + distance
    }
  }

  static func timestamp(_ value: String, timeZone: TimeZone = .current) -> Timestamp? {
    guard value.utf8.count <= 32 else { return nil }
    let digits = value.hasPrefix("-") ? value.dropFirst() : value[...]
    if let n = Int64(value), digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
      if digits.count == 10 || value == "0" { return Timestamp(kind: .seconds, ms: n * 1000) }
      if digits.count == 13 { return Timestamp(kind: .milliseconds, ms: n) }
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
    return Timestamp(kind: .date, ms: (Int64(date.timeIntervalSince1970.rounded()) - Int64(offset)) * 1000 + Int64(fractional))
  }

  /// A bare number is offered as a timestamp only inside a window that excludes
  /// phone, order and reference numbers. Explicit conversions keep `timestamp`.
  static func recent(_ value: String, now: Date) -> Timestamp? {
    guard let stamp = timestamp(value) else { return nil }
    guard stamp.kind != .date else { return stamp }
    let limit = Int64((now.timeIntervalSince1970 + 31_536_000) * 1000)
    guard value.first != "0", (1_000_000_000_000...limit).contains(stamp.ms) else { return nil }
    return stamp
  }
}
