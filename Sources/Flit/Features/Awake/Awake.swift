import Foundation
import IOKit.pwr_mgt

enum AwakeRequest: Equatable, Sendable {
  case manual, minutes(Int), until(Date), stop, invalid

  static let start = "防休眠"
  static let end = "恢复休眠"
  static let hint = "请输入正整数分钟或小时（30m、2小时），或 00:00–23:59"
  static let expired = "指定时间已过，请重新输入"
  static let manualTitle = "直到手动结束或退出 Flit"

  static func parse(_ input: String, now: Date, calendar: Calendar = .current) -> Self? {
    let query = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    for prefix in [end, "sleep again"] where query.hasPrefix(prefix) {
      return query == prefix ? .stop : .invalid
    }
    guard let prefix = [start, "keep awake", "caffeinate"].first(where: { query.hasPrefix($0) })
    else { return nil }
    let arg = query.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
    if arg.isEmpty { return .manual }
    guard arg.utf8.count <= 64 else { return .invalid }
    if let match = arg.wholeMatch(of: /([0-9]{1,2})[:：]([0-9]{2})/),
      let hour = Int(match.1), hour < 24, let minute = Int(match.2), minute < 60
    {
      let current = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
      let offset = hour * 60 + minute > current ? 0 : 1
      guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)),
        let date = calendar.date(
          bySettingHour: hour, minute: minute, second: 0, of: day, matchingPolicy: .strict),
        calendar.isDate(day, inSameDayAs: date), date > now
      else { return .invalid }
      return .until(date)
    }
    guard let match = arg.wholeMatch(
      of: /([0-9]+)\s*(m|min|mins|minute|minutes|分|分钟|h|hr|hrs|hour|hours|时|小时)/),
      let number = Int(match.1), number > 0 else { return .invalid }
    let factor = ["h","hr","hrs","hour","hours","时","小时"].contains(String(match.2)) ? 60 : 1
    // Bound arithmetic and dates to the range the Gregorian formatter can represent.
    guard number <= 525600 * 1000 / factor else { return .invalid }
    return .minutes(number * factor)
  }

  static func dateText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.string(from: date)
  }

  func detail(now: Date) -> String {
    switch self {
    case .manual: Self.manualTitle
    case .minutes(let count): "至 " + Self.dateText(now.addingTimeInterval(Double(count) * 60))
    case .until(let date): "至 " + Self.dateText(date) + "（已到或已过的时刻取次日）"
    case .stop: "结束 Flit 防休眠，恢复系统原有策略"
    case .invalid: Self.hint
    }
  }
}

enum AwakeMode: CaseIterable {
  case system, display
  var title: String { self == .system ? "仅防止系统空闲休眠" : "同时保持屏幕亮起" }
}

@MainActor
protocol AwakePower {
  func acquire(_ mode: AwakeMode) -> UInt32?
  func release(_ id: UInt32) -> Bool
}

struct SystemAwakePower: AwakePower {
  func acquire(_ mode: AwakeMode) -> UInt32? {
    let type = mode == .system ? kIOPMAssertPreventUserIdleSystemSleep : kIOPMAssertPreventUserIdleDisplaySleep
    var id: IOPMAssertionID = 0
    let result = IOPMAssertionCreateWithName(
      type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Flit 防休眠" as CFString, &id)
    return result == kIOReturnSuccess ? id : nil
  }

  func release(_ id: UInt32) -> Bool {
    IOPMAssertionRelease(id) == kIOReturnSuccess
  }
}

@MainActor
final class AwakeSession {
  struct Time {
    var date: Date
    var instant: ContinuousClock.Instant
  }

  private enum Deadline {
    case manual, elapsed(ContinuousClock.Instant), fixed(Date)
  }

  private let power: any AwakePower
  private let clock: () -> Time
  private var deadline = Deadline.manual
  private var system: UInt32?
  private var display: UInt32?
  private(set) var mode = AwakeMode.system
  private(set) var error: String?
  var now: Date { clock().date }
  var active: Bool { system != nil }
  var timed: Bool { active && remaining(clock()) != nil }
  var changed: (() -> Void)?

  init(power: any AwakePower = SystemAwakePower(), clock: @escaping () -> Time = {
    Time(date: Date(), instant: .now)
  }) {
    self.power = power
    self.clock = clock
  }

  private func remaining(_ time: Time) -> Double? {
    switch deadline {
    case .manual: return nil
    case .fixed(let date): return date.timeIntervalSince(time.date)
    case .elapsed(let end):
      let parts = time.instant.duration(to: end).components
      return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
  }

  var status: String {
    guard active else { return "防休眠 · 已关闭" }
    let time = clock()
    guard let seconds = remaining(time) else { return "防休眠 · " + AwakeRequest.manualTitle }
    let count = max(0, Int(ceil(seconds)))
    let duration = String(format: "%02lld:%02lld:%02lld", count / 3600, count / 60 % 60, count % 60)
    return "防休眠 · 剩余 " + duration + " · 至 " + AwakeRequest.dateText(time.date.addingTimeInterval(seconds))
  }

  @discardableResult
  func run(_ request: AwakeRequest) -> String? {
    defer { changed?() }
    error = nil
    let time = clock()
    let next: Deadline
    switch request {
    case .invalid: return AwakeRequest.hint
    case .stop:
      stop()
      return error
    case .manual: next = .manual
    case .minutes(let count):
      guard (1...525600000).contains(count) else { return AwakeRequest.hint }
      next = .elapsed(time.instant.advanced(by: .seconds(count * 60)))
    case .until(let date):
      guard date > time.date else { return AwakeRequest.expired }
      next = .fixed(date)
    }
    if !active {
      system = power.acquire(.system)
      guard active else {
        error = "无法开启防休眠，请重试"
        return error
      }
      if mode == .display {
        display = power.acquire(.display)
        if display == nil {
          stop()
          if error == nil { error = "无法保持屏幕亮起，防休眠未开启" }
          return error
        }
      }
    }
    deadline = next
    return nil
  }

  func select(_ choice: AwakeMode) {
    refresh()
    defer { changed?() }
    guard choice != mode else { return }
    error = nil
    if active {
      if choice == .display {
        guard let id = power.acquire(.display) else {
          error = "无法保持屏幕亮起，仍仅防止系统空闲休眠"
          return
        }
        display = id
      } else if let display {
        guard power.release(display) else {
          error = "无法释放屏幕断言，请重试"
          return
        }
        self.display = nil
      }
    }
    mode = choice
  }

  private func stop() {
    if let display {
      guard power.release(display) else {
        error = "无法结束防休眠，请重试或退出 Flit"
        return
      }
      self.display = nil
    }
    if let system, !power.release(system) {
      mode = .system
      error = "无法结束防休眠，请重试或退出 Flit"
      return
    }
    system = nil
    deadline = .manual
  }

  func refresh() {
    if active, let seconds = remaining(clock()), seconds <= 0 { run(.stop) }
    else { changed?() }
  }
}
