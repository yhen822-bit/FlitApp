import Foundation
import Testing

@testable import Flit

@Test func instantRouting() throws {
  let now = Date(timeIntervalSince1970: 1_707_523_200)
  let zone = try #require(TimeZone(identifier: "Asia/Shanghai"))
  func answers(_ query: String) -> [String] {
    InstantResults.merge([], input: query, now: now, timeZone: zone).map(\.title)
  }
  for (query, expected) in [
    "1024MB": "1.024 GB", "1024MiB": "1 GiB", "32°F转°C": "0 °C",
    "纽约时间": "2024-02-09 19:00:00 -05:00", "今天": "2024-02-10 星期六",
    "周数": "2024 年第 6 周", "2024-02-29": "2024-02-29 星期四",
    "2024-02-28到2024-03-01": "2 天", "时间戳 1707523200": "2024-02-10 08:00:00.000 +08:00",
    "199打8.5折": "169.15", "12000 年利率 3.25%": "390", "#abc": "rgb(170, 187, 204)",
    "12×12": "144", "1920×1080": "16:9", "=1920×1080": "2073600",
    "=2024-02-29": "1993", "=今天": "2024-02-10 星期六", "=1024MB": "1.024 GB",
  ] {
    #expect(answers(query).first == expected, "\(query)")
  }
  #expect(answers("1920x1080") == ["16:9", "2073600"])
  for text in [
    "2023-02-29", "2024-02-30", "2024-13-01", "2024-2-1", "2024-002-12",
    "2024--02-29", "1707523200", "1707523200000", "2024", "==1+2", "5G", "4K", "今天新闻",
  ] {
    #expect(answers(text).isEmpty, "\(text)")
  }
}
