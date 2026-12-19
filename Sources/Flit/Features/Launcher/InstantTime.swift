import Foundation

struct InstantTime {
  private typealias Rows = [(label: String, value: String)]
  private let now: Date
  private let calendar: Calendar
  private var zone: TimeZone { calendar.timeZone }
  private var today: Date { calendar.startOfDay(for: now) }

  static func evaluate(_ input: String, now: Date, timeZone: TimeZone) -> [(
    label: String, value: String
  )] {
    guard input.utf8.prefix(129).count <= 128, abs(now.timeIntervalSince1970) < 1e11 else {
      return []
    }
    let text = input.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return [] }
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = timeZone
    return Self(now: now, calendar: calendar).query(text)
  }

  private func query(_ text: String) -> Rows {
    switch text {
    case "时间戳", "当前时间戳", "现在时间戳", "timestamp", "unix", "毫秒时间戳", "秒时间戳":
      return timestamps(
        Int64((now.timeIntervalSince1970 * 1000).rounded()), millisecondsFirst: text == "毫秒时间戳")
    case "现在", "当前时间", "本地时间":
      return local(now)
    case "星期几", "今天星期几", "今天是星期几", "今天周几", "周几": return [("今天 · \(zone.identifier)", weekday(now))]
    case "农历", "今天农历", "农历今天": return lunar(now)
    case "周数", "第几周", "本周", "今年第几周", "今天第几周": return week(now)
    case "年度进度", "今年进度", "年进度": return progress()
    default: break
    }
    if let offset = ["今天": 0, "昨天": -1, "明天": 1, "后天": 2, "前天": -2][text] {
      return shifted(offset, text)
    }
    if text.hasSuffix("天后") || text.hasSuffix("天前"),
      let match = text.wholeMatch(of: /([0-9]{1,5}) *天(前|后)/), let n = Int(match.1)
    {
      return shifted(match.2 == "前" ? -n : n, text)
    }
    if text.contains("春节"),
      let match = text.wholeMatch(
        of: /(距离|距|离)?(今年|明年|[0-9]{4}年?)?春节(倒计时|日期|是几号|还有几天|还有多少天|几月几日)?/)
    {
      let year = calendar.component(.year, from: now)
      let token = String(match.2 ?? "")
      let target = Int(token.prefix(4)) ?? (token == "明年" ? year + 1 : year)
      return festival(
        target, next: token.isEmpty,
        countdown: match.1 != nil || match.3 == "倒计时" || match.3?.hasPrefix("还有") == true)
    }
    if text.contains("-"),
      let match = text.wholeMatch(
        of:
          /([0-9]{4}-[0-9]{2}-[0-9]{2}|今天) *(到|至|和|相隔|~) *([0-9]{4}-[0-9]{2}-[0-9]{2}|今天)(相隔几天|相隔多少天|相差几天|多少天|几天|天数|相隔)?/
      ),
      let start = day(String(match.1)), let end = day(String(match.3))
    {
      return [("相隔天数 · \(zone.identifier)", "\(abs(days(start, end))) 天")]
    }
    if text.contains("年"),
      let m = text.wholeMatch(of: /([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日 *(星期几|周几|农历|第几周)?/),
      let month = Int(m.2), let day = Int(m.3)
    {
      return query(String(m.1) + String(format: "-%02d-%02d", month, day) + String(m.4 ?? ""))
    }
    if text.contains("-"),
      let match = text.wholeMatch(of: /([0-9]{4}-[0-9]{2}-[0-9]{2}) *(星期几|周几|农历|第几周)?/),
      let date = day(String(match.1))
    {
      switch match.2 {
      case "星期几", "周几": return [(String(match.1), weekday(date))]
      case "农历": return lunar(date)
      case "第几周": return week(date)
      default: return describe(date, "日期") + fromDate(text)
      }
    }
    if ["时间戳", "timestamp", "unix", "ts"].contains(where: text.hasPrefix),
      let match = text.wholeMatch(of: /(时间戳|timestamp|unix|ts) *(-?[0-9]{1,15})(秒|毫秒|ms|s)?/)
    {
      return fromNumber(String(match.2), unit: String(match.3 ?? ""))
    }
    if ["时间戳", "转日期", "转时间"].contains(where: text.hasSuffix),
      let match = text.wholeMatch(of: /(-?[0-9]{1,15}) *(秒|毫秒|ms|s)?(时间戳|转日期|转时间)/)
    {
      return fromNumber(String(match.1), unit: String(match.2 ?? ""))
    }
    if text.contains("-"),
      let match = text.wholeMatch(
        of:
          /(时间戳 *|timestamp +|unix +)?([0-9]{4}-[0-9]{2}-[0-9]{2}(?:[T ][0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,3})?(?:Z|[+-][0-9]{2}:[0-9]{2})?)?) *(转毫秒时间戳|转秒时间戳|转时间戳|时间戳)?/
      )
    {
      return fromDate(String(match.2), millisecondsFirst: match.3 == "转毫秒时间戳")
    }
    if ["时间", "几点", " time"].contains(where: text.hasSuffix),
      let match = text.wholeMatch(of: /(.{1,20}?)(现在时间|现在几点|几点|时间| time)/),
      let id = Self.cities[match.1.lowercased()], let city = TimeZone(identifier: id)
    {
      return [("\(match.1) · \(id)", format(now, "yyyy-MM-dd HH:mm:ss XXX", city))] + local(now)
    }
    return []
  }

  private static let cities = [
    "纽约": "America/New_York", "new york": "America/New_York", "洛杉矶": "America/Los_Angeles",
    "旧金山": "America/Los_Angeles", "西雅图": "America/Los_Angeles", "芝加哥": "America/Chicago",
    "多伦多": "America/Toronto", "温哥华": "America/Vancouver", "伦敦": "Europe/London",
    "london": "Europe/London", "巴黎": "Europe/Paris", "柏林": "Europe/Berlin",
    "莫斯科": "Europe/Moscow", "东京": "Asia/Tokyo", "首尔": "Asia/Seoul",
    "新加坡": "Asia/Singapore", "香港": "Asia/Hong_Kong", "台北": "Asia/Taipei",
    "北京": "Asia/Shanghai", "上海": "Asia/Shanghai", "杭州": "Asia/Shanghai",
    "迪拜": "Asia/Dubai", "曼谷": "Asia/Bangkok", "新德里": "Asia/Kolkata",
    "悉尼": "Australia/Sydney", "奥克兰": "Pacific/Auckland", "utc": "UTC",
  ]

  private func format(_ date: Date, _ pattern: String, _ city: TimeZone? = nil) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = city ?? zone
    f.dateFormat = pattern
    return f.string(from: date)
  }

  private func local(_ date: Date) -> Rows {
    [("本地时间 · \(zone.identifier)", format(date, "yyyy-MM-dd HH:mm:ss.SSS XXX"))]
  }

  private func weekday(_ date: Date) -> String {
    ["星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"][calendar.component(.weekday, from: date) - 1]
  }

  private func week(_ date: Date) -> Rows {
    [
      (
        "ISO 周数 · \(zone.identifier)",
        "\(calendar.component(.yearForWeekOfYear, from: date)) 年第 \(calendar.component(.weekOfYear, from: date)) 周"
      )
    ]
  }

  private func progress() -> Rows {
    guard let interval = calendar.dateInterval(of: .year, for: now),
      let ordinal = calendar.ordinality(of: .day, in: .year, for: now)
    else { return [] }
    let percent = now.timeIntervalSince(interval.start) / interval.duration * 100
    return [
      ("年度进度 · \(zone.identifier)", String(format: "%.2f%%", percent)),
      ("今年第几天", "\(ordinal) / \(days(interval.start, interval.end))"),
    ]
  }

  private func day(_ text: String) -> Date? {
    if text == "今天" { return today }
    let parts = text.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, (1600...9999).contains(parts[0]),
      let date = calendar.date(
        from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
      format(date, "yyyy-MM-dd") == text
    else { return nil }
    return calendar.startOfDay(for: date)
  }

  private func days(_ a: Date, _ b: Date) -> Int {
    calendar.dateComponents([.day], from: a, to: b).day ?? 0
  }

  private func shifted(_ count: Int, _ label: String) -> Rows {
    guard let date = calendar.date(byAdding: .day, value: count, to: today) else { return [] }
    return describe(date, label)
  }

  private func describe(_ date: Date, _ label: String) -> Rows {
    [("\(label) · \(zone.identifier)", format(date, "yyyy-MM-dd") + " " + weekday(date))]
      + lunar(date) + week(date)
  }

  private var chinese: Calendar {
    var c = Calendar(identifier: .chinese)
    c.timeZone = zone
    return c
  }

  private func lunar(_ date: Date) -> Rows {
    let f = DateFormatter()
    f.locale = Locale(identifier: "zh_CN")
    f.calendar = chinese
    f.timeZone = zone
    f.dateFormat = "MMMM"
    let days = [
      "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
      "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
      "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十",
    ]
    let index = chinese.component(.day, from: date) - 1
    guard days.indices.contains(index) else { return [] }
    return [("农历 · \(zone.identifier)", f.string(from: date) + days[index])]
  }

  private func festival(_ year: Int, next: Bool, countdown: Bool) -> Rows {
    guard (1901...2100).contains(year), let march = day("\(year)-03-01"),
      let date = chinese.dateInterval(of: .year, for: march)?.start
    else { return [] }
    let count = days(today, date)
    if next && count < 0 { return festival(year + 1, next: false, countdown: countdown) }
    let delta: Rows = [(count < 0 ? "春节已过" : "春节倒计时", "\(abs(count)) 天")]
    let result: Rows = [
      ("春节 · \(zone.identifier)", format(date, "yyyy-MM-dd") + " " + weekday(date))
    ]
    return countdown ? delta + result : result + delta
  }

  private func fromNumber(_ text: String, unit: String) -> Rows {
    guard let n = Int64(text) else { return [] }
    let ms: Int64
    switch unit {
    case "秒", "s": ms = n * 1000
    case "毫秒", "ms": ms = n
    default:
      guard let stamp = SelectionTools.timestamp(text) else { return [] }
      ms = stamp.ms
    }
    guard (-11_676_096_000_000...253_402_300_799_999).contains(ms) else { return [] }
    return local(Date(timeIntervalSince1970: Double(ms) / 1000)) + timestamps(ms)
  }

  private func fromDate(_ text: String, millisecondsFirst: Bool = false) -> Rows {
    guard let year = Int(text.prefix(4)), year >= 1600,
      let stamp = SelectionTools.timestamp(text)
    else { return [] }
    let suffix = text.dropFirst(19)
    if suffix.contains("Z") || suffix.contains("+") || suffix.contains("-") {
      return timestamps(stamp.ms, millisecondsFirst: millisecondsFirst)
    }
    // Selection parses unzoned input as UTC. Resolve its wall clock in the supplied zone.
    let wall = Date(timeIntervalSince1970: Double(stamp.ms) / 1000)
    var utc = Calendar(identifier: .iso8601)
    utc.timeZone = .gmt
    let parts = utc.dateComponents([.hour, .minute, .second], from: wall)
    guard let date = day(String(text.prefix(10))), let h = parts.hour, let m = parts.minute,
      let s = parts.second
    else { return [] }
    func resolve(_ policy: Calendar.RepeatedTimePolicy) -> Date? {
      calendar.date(
        bySettingHour: h, minute: m, second: s, of: date, matchingPolicy: .strict,
        repeatedTimePolicy: policy)
    }
    guard let instant = resolve(.first), calendar.isDate(instant, inSameDayAs: date),
      instant == resolve(.last)
    else { return [] }
    return timestamps(
      stamp.ms - Int64(zone.secondsFromGMT(for: instant)) * 1000,
      millisecondsFirst: millisecondsFirst)
  }

  private func timestamps(_ ms: Int64, millisecondsFirst: Bool = false) -> Rows {
    let seconds = NSDecimalNumber(decimal: Decimal(ms) / 1000).stringValue
    let secondRow = ("时间戳（秒）· \(zone.identifier)", seconds)
    let milliRow = ("时间戳（毫秒）· \(zone.identifier)", String(ms))
    return millisecondsFirst ? [milliRow, secondRow] : [secondRow, milliRow]
  }
}
