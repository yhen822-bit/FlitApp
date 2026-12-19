import AppKit
import Testing
@testable import Flit

@MainActor
private final class TestPower: AwakePower {
  var fail: AwakeMode?
  var live = [UInt32: AwakeMode]()
  var attempts: UInt32 = 0
  var blocked = false
  var time = AwakeSession.Time(date: Date(timeIntervalSince1970: 0), instant: .now)
  func acquire(_ mode: AwakeMode) -> UInt32? {
    attempts += 1
    if mode == fail { return nil }
    live[attempts] = mode
    return attempts
  }
  func release(_ id: UInt32) -> Bool {
    if blocked { return false }
    return live.removeValue(forKey: id) != nil
  }
  func make() -> AwakeSession { AwakeSession(power: self) { self.time } }
}

@MainActor
struct AwakeTests {
  @Test func syntax() {
    let now = Date(timeIntervalSince1970: 18 * 3600)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    func parse(_ text: String) -> AwakeRequest? {
      AwakeRequest.parse(text, now: now, calendar: calendar)
    }
    #expect(parse("防休眠") == .manual)
    #expect(parse("恢复休眠") == .stop)
    #expect(parse("休眠") == nil)
    for text in ["防休眠30分钟", "防休眠 30m", "Keep Awake 30 MINUTES"] {
      #expect(parse(text) == .minutes(30))
    }
    for text in ["防休眠 2h", "防休眠2 小时", "caffeinate 2 hours"] {
      #expect(parse(text) == .minutes(120))
    }
    #expect(parse("防休眠 18:00") == .until(now.addingTimeInterval(86400)))
    #expect(parse("防休眠 17：59") == .until(now.addingTimeInterval(86340)))
    #expect(parse("防休眠 18:01") == .until(now.addingTimeInterval(60)))
    for arg in ["0m", "-1h", "2.5h", "1", "13:60", "24:00", "1:2", "3h!", "99999999999999999999999m"] {
      #expect(parse("防休眠 " + arg) == .invalid)
    }
  }

  @Test func lifecycle() {
    let power = TestPower()
    let session = power.make()
    #expect(!session.active)
    session.run(.manual)
    session.run(.minutes(30))
    #expect(power.attempts == 1)
    session.select(.display)
    session.select(.display)
    #expect(power.live.count == 2)
    power.time.date.addTimeInterval(7200)
    session.refresh()
    #expect(session.status.contains("00:30:00"))
    power.time.instant = power.time.instant.advanced(by: .seconds(1800))
    session.refresh()
    #expect(power.live.isEmpty)
    let end = power.time.date.addingTimeInterval(1)
    session.run(.until(end))
    power.time.date = end
    session.refresh()
    #expect(power.live.isEmpty)
    #expect(session.run(.until(end)) != nil)
    session.run(.manual)
    session.select(.system)
    #expect(power.live.count == 1)
    session.run(.stop)
    session.run(.stop)
    #expect(power.live.isEmpty)
    #expect(!power.make().active)
  }

  @Test func failures() {
    let power = TestPower()
    let session = power.make()
    power.fail = .system
    #expect(session.run(.manual) != nil)
    session.select(.display)
    power.fail = .display
    #expect(session.run(.manual) != nil)
    #expect(power.live.isEmpty)
    session.select(.system)
    session.run(.manual)
    session.select(.display)
    #expect(session.mode == .system)
    #expect(power.live.count == 1)
    power.blocked = true
    #expect(session.run(.stop) != nil)
    #expect(session.active)
    power.blocked = false
    session.run(.stop)
    #expect(power.live.isEmpty)
  }

  @Test func menu() throws {
    let power = TestPower()
    let session = power.make()
    let menu = AwakeMenu(session)
    let submenu = try #require(menu.root.submenu)
    #expect(!session.active)
    submenu.performActionForItem(at: 2)
    #expect(!session.active)
    submenu.performActionForItem(at: submenu.indexOfItem(withTag: 30))
    #expect(menu.root.title.contains("00:30:00"))
    #expect(power.live.count == 2)
    submenu.performActionForItem(at: submenu.numberOfItems - 1)
    #expect(power.live.isEmpty)
  }
}
