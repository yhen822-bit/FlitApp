import Foundation
import Testing

@testable import Flit

struct InstantTimeTests {
  private func values(
    _ text: String, _ iso: String = "2024-02-10T00:00:00Z",
    _ zone: String = "Asia/Shanghai"
  ) throws -> [String] {
    let date = try Date(iso, strategy: .iso8601)
    let tz = try #require(TimeZone(identifier: zone))
    return InstantTime.evaluate(text, now: date, timeZone: tz).map(\.value)
  }

  @Test func dates() throws {
    #expect(try values("2024年2月29日星期几").first == "星期四")
    #expect(try values("2023年2月29日").isEmpty)
    #expect(try values("今天").first == "2024-02-10 星期六")
    #expect(try values("昨天").first == "2024-02-09 星期五")
    #expect(try values("明天", "2024-12-31T00:00:00Z").first == "2025-01-01 星期三")
    #expect(try values("19天后").first == "2024-02-29 星期四")
    #expect(try values("1天前") == values("昨天"))
    #expect(try values("2024-02-29 星期几").first == "星期四")
    #expect(try values("2021-01-01第几周").first == "2020 年第 53 周")
    #expect(try values("年度进度", "2024-07-01T16:00:00Z") == ["50.00%", "184 / 366"])
    #expect(
      try values("2024-03-09到2024-03-11", "2024-02-10T00:00:00Z", "America/New_York") == ["2 天"])
    #expect(try values("2025-01-01相隔2024-01-01") == ["366 天"])
  }

  @Test func lunar() throws {
    #expect(try values("农历") == ["正月初一"])
    #expect(try values("2023-03-22农历") == ["闰二月初一"])
    #expect(try values("春节倒计时") == ["0 天", "2024-02-10 星期六"])
    #expect(try values("春节", "2024-02-11T00:00:00Z").first == "2025-01-29 星期三")
    #expect(try values("距离春节还有几天", "2024-02-09T00:00:00Z").first == "1 天")
    #expect(try values("2026年春节").first == "2026-02-17 星期二")
  }

  @Test func stamps() throws {
    #expect(try values("当前时间戳") == ["1707523200", "1707523200000"])
    #expect(try values("时间戳 1707523200").first == "2024-02-10 08:00:00.000 +08:00")
    #expect(try values("1707523200123转时间").first == "2024-02-10 08:00:00.123 +08:00")
    #expect(try values("时间戳 -1毫秒").first == "1970-01-01 07:59:59.999 +08:00")
    #expect(try values("2024-02-10 08:00:00.123") == ["1707523200.123", "1707523200123"])
    #expect(try values("2024-02-10T00:00:00.123Z转毫秒时间戳").first == "1707523200123")
    #expect(try values("1970-01-01转时间戳").first == "-28800")
  }

  @Test func daylightSaving() throws {
    let now = "2024-03-10T07:00:00Z"
    let zone = "America/New_York"
    #expect(try values("纽约时间", now).first == "2024-03-10 03:00:00 -04:00")
    #expect(try values("纽约几点").first == "2024-02-09 19:00:00 -05:00")
    #expect(try values("2024-03-10 02:30:00", now, zone).isEmpty)
    #expect(try values("2024-11-03 01:30:00", now, zone).isEmpty)
    #expect(try values("2024-11-03T01:30:00-04:00").first == "1730611800")
    #expect(try values("2024-11-03T01:30:00-05:00").first == "1730615400")
  }

  @Test func rejectsNoise() throws {
    for text in [
      "", "0", "1234567890", "1707523200123", "2024-2-1", "1+2", "1天后开会",
      "纽约", "今天新闻", "时间戳123", "时间戳999999999999999秒", "2024-13-10",
      "2023-02-29", "2024-02-30到今天", "2024-02-10 24:00:00", "2024-02-10 00:60:00",
      "2024-02-10 08:00:00Zx", String(repeating: " ", count: 10000) + "今天",
    ] {
      #expect(try values(text).isEmpty, "\(text.prefix(50))")
    }
  }

  @Test func boundedSearch() {
    let now = Date(timeIntervalSince1970: 1_707_523_200)
    var hits = 0
    let elapsed = ContinuousClock().measure {
      for index in 0..<1000 {
        hits += InstantTime.evaluate("search\(index)", now: now, timeZone: .gmt).count
      }
    }
    print("InstantTime 1000 misses \(elapsed)")
    #expect(hits == 0)
    #expect(elapsed < .seconds(2))
  }
}
