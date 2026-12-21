import AppKit
import Carbon.HIToolbox
import Testing

@testable import Flit

private final class NoPower: AwakePower {
  var attempts = 0
  func acquire(_ mode: AwakeMode) -> UInt32? {
    attempts += 1
    return 1
  }
  func release(_ id: UInt32) -> Bool { true }
}

// The launcher's answers are the shared engines' values: nothing is evaluated twice.
@Test func instantSharedFormats() throws {
  for text in ["200 × (1 - 15％)", "−4 ÷ 2", "0.1+0.2", "-(3+4)/2", "7/3", "1-(-2)", "10000000000000000+1"] {
    let answer = try InstantArithmetic.evaluate(text)
    let row = try #require(InstantResults.merge([], input: text).first)
    #expect(answer == row.title)
  }
  for input in ["2024-02-29T00:00:00.001Z", "2023-11-15T06:13:20.123+08:00",
                "1969-12-31T23:59:59.999Z"] {
    let time = InstantResults.merge([], input: input, timeZone: .gmt)
    try #require(time.count == 2)
    let stamp = try #require(InstantTimestamp.parse(input, timeZone: .gmt))
    #expect(time[0].title == NSDecimalNumber(decimal: Decimal(stamp.milliseconds) / 1000).stringValue)
    #expect(time[1].title == String(stamp.milliseconds))
  }
  for text in ["2024-02-30", "2024-13-01", "2023-02-29", "2024-2-1", "400-123-4567"] {
    #expect(InstantResults.merge([], input: text).isEmpty, "\(text)")
    #expect(InstantMath.evaluate(text, now: .now, timeZone: .current).isEmpty, "\(text)")
  }
  #expect(InstantColor.parse("#08f")?.hex == "#0088FF")
  #expect(InstantColor.parse("rgb(0, 136, 255)")?.rgb == "rgb(0, 136, 255)")
  #expect(InstantColor.parse("#1234") == nil && InstantColor.parse("#123")?.hex == "#112233")
  #expect(InstantUnits.evaluate("#0088ff", now: .now, timeZone: .current).map(\.value) == ["rgb(0, 136, 255)", "#0088FF"])
  #expect(InstantResults.merge([], input: "#0088ff").first?.rgba == 0x0088FFFF)
}

@Test func instantStress() {
  let now = Date(timeIntervalSince1970: 1_707_523_200)
  let inputs = ["120分钟", "12×12", "1/0", "2024-02-30", "防休眠 30m",
                "防休眠 18:00", "防休眠 0h", "恢复休眠", "今天新闻", "1700000000000"]
  var conversions = 0
  var requests = 0
  let elapsed = ContinuousClock().measure {
    for _ in 0..<200 {
      for text in inputs {
        if !InstantResults.merge([], input: text, now: now, timeZone: .gmt).isEmpty {
          conversions += 1
        }
        if AwakeRequest.parse(text, now: now) != nil { requests += 1 }
      }
    }
  }
  #expect(conversions == 400)
  #expect(requests == 800)
  print("2000 combined queries: \(elapsed)")
}

@Test(.privateBoard) @MainActor func instantInputIsolation() async throws {
  try #require(Preferences.testSuite != nil)
  _ = NSApplication.shared
  let power = NoPower()
  let state = AppState(awake: AwakeSession(power: power))
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  try await state.catalog.attach(store)
  let launcher = Launcher(state: state)
  defer { launcher.hide() }
  let field = launcher.search
  let panel = try #require(field.window)
  try #require(panel.makeFirstResponder(field))
  let editor = try #require(field.currentEditor() as? NSTextView)
  let board = Board.current
  let count = board.changeCount
  let results = launcher.results
  func type(_ text: String) {
    editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
  }
  func settle() async throws {
    let revision = results.scrollRevision
    for _ in 0..<200 where results.scrollRevision == revision {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(results.scrollRevision != revision)
  }
  for _ in 0..<40 {
    for input in ["防休眠 2h", "7+2", "防休眠 30m", "时间戳 1707523200"] {
      type(input)
      #expect(launcher.sendTestKey(kVK_Return))
    }
  }
  type("1920x1080")
  try await settle()
  try #require(results.current?.title == "16:9")
  #expect(launcher.sendTestKey(kVK_DownArrow))
  #expect(results.current?.title == "2073600")
  #expect(launcher.sendTestKey(kVK_UpArrow))
  #expect(results.current?.title == "16:9")
  #expect(launcher.sendTestKey(kVK_Escape))
  #expect(field.stringValue.isEmpty)
  for input in ["防休眠 30m", "1+2"] {
    type(input)
    #expect(launcher.sendTestKey(kVK_Return))
    launcher.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
    try await settle()
    launcher.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: panel))
  }
  #expect(board.changeCount == count)
  let old = try #require(results.current)
  launcher.hide()
  results.activate(old, at: 0)
  #expect(board.changeCount == count)
  #expect(power.attempts == 0)
  #expect(state.clipboard.entries.isEmpty)
  #expect(state.writes.isEmpty)
  let saved = try await store.loadRanking()
  #expect(saved.smart.choices.isEmpty && saved.history.isEmpty)
  #expect(!panel.isVisible && !panel.isKeyWindow)
}

// A time without a zone is one local instant for every entry point.
@Test func instantLocalClockAgreement() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = .current
  let midnight = try #require(calendar.date(from: DateComponents(year: 2024, month: 6, day: 1)))
  #expect(InstantTimestamp.parse("2024-06-01")?.milliseconds == Int64(midnight.timeIntervalSince1970 * 1000))
  for input in ["2024-06-01", "2024-02-10 08:00:00.123", "1969-12-31 23:59:59.999"] {
    let row = try #require(InstantResults.merge([], input: input + "转毫秒时间戳").first)
    let stamp = try #require(InstantTimestamp.parse(input))
    #expect(row.title == String(stamp.milliseconds))
  }
  let seconds = try #require(InstantResults.merge([], input: "2024-06-01转秒时间戳").first)
  #expect(seconds.title == String(Int(midnight.timeIntervalSince1970)))
  #expect(seconds.subtitle.contains(TimeZone.current.identifier))
  let ny = try #require(TimeZone(identifier: "America/New_York"))
  for invalid in ["2024-03-10 02:30:00", "2024-11-03 01:30:00"] {
    #expect(InstantTimestamp.parse(invalid, timeZone: ny) == nil)
    #expect(InstantResults.merge([], input: invalid, timeZone: ny).isEmpty)
  }
}
