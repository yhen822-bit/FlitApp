import Foundation
import Testing

@testable import Flit

struct InstantUnitsTests {
  private func values(_ input: String) -> [String] {
    InstantUnits.evaluate(input, now: Date(timeIntervalSince1970: 0), timeZone: .gmt).map(\.value)
  }

  @Test func measurements() {
    let examples = [
      "120分钟": "2 h", "10 km to m": "10000 m", "32°F转°C": "0 °C",
      "1 inch in cm": "2.54 cm", "1 in to mm": "25.4 mm", "1米等于多少厘米": "100 cm",
      "15亩转平方米": "10000 m²", "1 square foot to m²": "0.09290304 m²",
      "2斤转克": "1000 g", "1 pound to kg": "0.45359237 kg",
      ".5升转毫升": "500 mL", "1 gallon to L": "3.785411784 L",
      "-40摄氏度转华氏度": "-40 °F", "0 K to C": "-273.15 °C", "-459.67℉转K": "0 K",
      "1.5 hours to seconds": "5400 s", "36公里/小时转米/秒": "10 m/s",
      "60 mph to km/h": "96.56064 km/h", " 1 week ": "7 d",
    ]
    for (query, expected) in examples { #expect(values(query).first == expected, "\(query)") }
  }

  @Test func storageAndRates() {
    let examples = [
      "1 PiB to B": "1125899906842624 B", "1024MB": "1.024 GB", "1024MiB": "1 GiB", "1MiB转B": "1048576 B",
      "1 MB to MiB": "0.95367431640625 MiB", "8Mb转MB": "1 MB",
      "8 bits to bytes": "1 B", "1KB转字节": "1000 B", "0B": "0 kB",
      "100 Mbps": "12.5 MB/s", "1 MiB/s to Mbps": "8.388608 Mb/s",
      "1 MBps to bit/s": "8000000 b/s", "8兆比特每秒转兆字节每秒": "1 MB/s",
    ]
    for (query, expected) in examples { #expect(values(query).first == expected, "\(query)") }
  }

  @Test func formats() {
    #expect(values("0xff") == ["255", "0b11111111", "0o377"])
    #expect(values("0b1010转十六进制") == ["0xA"])
    #expect(values("255 to hex") == ["0xFF"])
    #expect(values("0o77").first == "63")
    #expect(values("0xffffffffffffffff").first == "18446744073709551615")
    #expect(values("1920x1080") == ["16:9", "2073600"])
    #expect(values("1080 × 1920 px") == ["9:16", "2073600"])
    #expect(values("#abc").first == "rgb(170, 187, 204)")
    #expect(values("RGB(0, 127, 255)").first == "#007FFF")
  }

  @Test func rejectsNonExpressions() {
    for query in [
      "", "MacBook M2", "iPhone 16", "4K", "5G", "5KBPS", "16GB laptop", "RTX 4090", "2026年",
      "10 km to kg", "10MB转Mbps", "1 L to m", "10 km to", "1m转", "3m转cm转mm",
      "0x10000000000000000", "0b102", "255", "ff", "1x2", "0x0z", "1234567x1234567",
      "rgb(256,0,0)", "#abcd", "1e400 m", "NaN km", "-274°C", "-1 K to F",
      "1\nkm", "20kg 锻炼", "1MB/s to MB", "1h30min", String(repeating: "1", count: 100_000),
    ] { #expect(values(query).isEmpty, "\(query.prefix(32))") }
  }

  @Test func catalogAndLatency() {
    for unit in InstantUnits.units.values {
      for key in unit.suggestions {
        #expect(InstantUnits.units[key]?.dimension == unit.dimension)
      }
    }
    let queries = ["120分钟", "1024MB", "32°F转°C", "10 km to m", "4K", "MacBook Pro",
                   "1" + String(repeating: " ", count: 240) + "unknown"]
    let elapsed = ContinuousClock().measure {
      for _ in 0..<100 { for query in queries { _ = values(query) } }
    }
    print("InstantUnits 700 evaluations: \(elapsed)")
    #expect(elapsed < .seconds(5))
  }
}
