import AppKit
import Testing

@testable import Flit

@AXWorker final class SelectionFixture: SelectionSource {
  private var current: SelectionReading?
  private(set) var writes = 0
  private(set) var reads = 0
  private(set) var requests: [pid_t] = []
  func prepare(_ pid: pid_t) -> Bool {
    requests.append(pid)
    return true
  }

  func set(
    pid: pid_t = 10, window: String = "w", control: String = "c", start: Int = 2,
    text: String = "abc", editable: Bool = true, unsupported: Bool = false
  ) {
    current = SelectionReading(
      pid: pid, window: window as NSString, control: control as NSString,
      range: NSRange(location: start, length: text.utf16.count), text: text,
      bounds: nil, editable: editable, unsupported: unsupported)
  }

  func read(pid: pid_t, limit: Int, geometry: Bool) -> SelectionReading? {
    reads += 1
    return current
  }

  private var nativeField = false
  func setNativeField(_ value: Bool) { nativeField = value }
  func isNativeSafariField(_ reading: SelectionReading) -> Bool { nativeField }

  func write(_ text: String, to reading: SelectionReading, deadline: ContinuousClock.Instant)
    -> Bool
  {
    writes += 1
    return true
  }
}

@MainActor struct SelectionCaptureTests {
  private let app = SelectionContext(
    pid: 10, bundleID: "test.app", primaryHeight: 900,
    pointer: CGPoint(x: -40, y: 60))

  @Test func chromeFocusProbeKeepsFallbackBudget() async {
    let offsets = await SelectionAXSource.chromeFocusOffsets
    #expect(offsets.filter { [0, 150, 800, 2000, 2200, 2800].contains($0) }
      == [0, 150, 800, 2000, 2200, 2800])
    #expect(offsets.last == 2800)
    #expect(offsets.count <= 20)
    for (a, b) in zip(offsets, offsets.dropFirst()) {
      #expect((40...200).contains(b - a))
    }
    #expect(offsets.prefix(4) == [0, 40, 90, 150])
  }

  @Test func chromePreparationLifecycle() async {
    let source = SelectionFixture()
    let chrome = SelectionContext(pid: 11, bundleID: "com.google.Chrome",
      primaryHeight: 900, pointer: .zero)
    var current: SelectionContext? = chrome
    let service = SelectionCaptureService(source: source, prepare: { source.prepare($0) }) {
      current
    }
    service.activated()
    #expect(service.preparation == nil)
    current = nil
    service.setMouseEnabled(true)
    #expect(service.preparation == nil)
    current = app
    service.activated()
    #expect(service.preparation == nil)
    service.excludedBundleIDs = [chrome.bundleID]
    current = chrome
    service.activated()
    #expect(service.preparation == nil)
    service.excludedBundleIDs = []
    service.activated()
    service.focusLost()
    service.activated()
    service.setMouseEnabled(false)
    service.setMouseEnabled(true)
    service.forgetHost(11)
    service.activated()
    service.excludedBundleIDs = [chrome.bundleID]
    #expect(service.preparation == nil)
    #expect(await source.requests.isEmpty)
    service.excludedBundleIDs = []
    service.activated()
    service.activated()
    await service.preparation?.task.value
    service.focusLost()
    service.activated()
    #expect(service.preparation == nil)
    #expect(await source.requests == [11])
    service.forgetHost(11)
    service.activated()
    await service.preparation?.task.value
    #expect(await source.requests == [11, 11])
    #expect(await source.reads == 0)
    #expect(await source.writes == 0)
  }

  @Test func orcaPreflightBindsHostAndNeverReadsSelection() async throws {
    let source = SelectionFixture()
    let bundle = "com.stablyai.orca"
    let service = SelectionCaptureService(source: source, prepare: { source.prepare($0) }) {
      SelectionContext(pid: 41, bundleID: bundle, primaryHeight: 900, pointer: .zero)
    }
    service.setMouseEnabled(true)
    let first = try #require(service.preparation?.task)
    service.excludedBundleIDs = [bundle]
    await first.value
    #expect(await source.requests.isEmpty)
    service.excludedBundleIDs = []
    service.activatedHost(41, bundleID: "com.google.Chrome")
    await service.preparation?.task.value
    #expect(await source.requests.isEmpty)
    service.activated()
    await service.preparation?.task.value
    service.activated()
    #expect(service.preparation == nil)
    #expect(await source.requests == [41])
    #expect(await source.reads == 0)
    #expect(await source.writes == 0)
    service.activatedHost(42, bundleID: "com.alibaba.DingTalkMac")
    #expect(service.preparation == nil)
  }

  @Test func prepareAlreadyFrontmostAndRestartedChrome() async {
    let source = SelectionFixture()
    var pid: pid_t = 41
    let service = SelectionCaptureService(source: source, prepare: { source.prepare($0) }) {
      SelectionContext(pid: pid, bundleID: "com.google.Chrome", primaryHeight: 900, pointer: .zero)
    }
    // Enabling while already frontmost requires no activation notification.
    service.setMouseEnabled(true)
    await service.preparation?.task.value
    #expect(await source.requests == [41])
    service.setMouseEnabled(false)
    service.setMouseEnabled(true)
    #expect(service.preparation == nil)
    service.focusLost()
    service.forgetHost(41)
    pid = 42
    service.activated()
    await service.preparation?.task.value
    service.forgetHost(42)
    service.activated()
    await service.preparation?.task.value
    #expect(await source.requests == [41, 42, 42])
    #expect(await source.reads == 0)
  }

  @Test(arguments: ["disabled", "excluded", "deactivated", "terminated", "changed"])
  func cancelQueuedChromePreparation(reason: String) async throws {
    let source = SelectionFixture()
    var pid: pid_t = 41
    let service = SelectionCaptureService(source: source, prepare: { source.prepare($0) }) {
      SelectionContext(pid: pid, bundleID: "com.google.Chrome", primaryHeight: 900, pointer: .zero)
    }
    service.setMouseEnabled(true)
    let task = try #require(service.preparation?.task)
    switch reason {
    case "disabled": service.setMouseEnabled(false)
    case "excluded": service.excludedBundleIDs = ["com.google.Chrome"]
    case "deactivated": service.focusLost()
    case "terminated": service.forgetHost(pid)
    default: pid = 42
    }
    await task.value
    #expect(service.preparation == nil)
    #expect(await source.requests.isEmpty)
    #expect(await source.reads == 0)
    service.activated()
    if reason == "excluded" || reason == "disabled" {
      #expect(service.preparation == nil)
    }
    service.excludedBundleIDs = []
    service.setMouseEnabled(true)
    await service.preparation?.task.value
    #expect(await source.requests == [pid])
  }

  @Test(arguments: [("previous", true), ("current", false), ("lost", false)])
  func activationBeforeDeactivation(order: String, expected: Bool) async throws {
    let source = SelectionFixture()
    var pid: pid_t = 41
    let service = SelectionCaptureService(source: source, prepare: { source.prepare($0) }) {
      SelectionContext(pid: pid, bundleID: "com.google.Chrome", primaryHeight: 900, pointer: .zero)
    }
    service.setMouseEnabled(true)
    let queued = try #require(service.preparation?.task)
    let generation = service.generation
    if order == "lost" { pid = 42 }
    service.focusLost(previous: order == "current" ? 41 : 40)
    await queued.value
    #expect(service.generation != generation)
    #expect(await source.requests == (expected ? [41] : []))
    #expect(await source.reads == 0)
  }

  @Test(arguments: ["caughtUp", "timeout", "switch", "disable", "exclude", "exit", "lost"])
  func delayedForeground(reason: String) async throws {
    let source = SelectionFixture()
    var current: SelectionContext? = app
    let service = SelectionCaptureService(source: source, prepare: { source.prepare($0) }) {
      current
    }
    service.setMouseEnabled(true)
    service.activatedHost(41, bundleID: "com.google.Chrome")
    service.focusLost(previous: app.pid)
    let task = try #require(service.preparation?.task)
    try await Task.sleep(for: .milliseconds(5))
    #expect(await source.requests.isEmpty)
    switch reason {
    case "switch": service.activatedHost(nil, bundleID: nil)
    case "disable": service.setMouseEnabled(false)
    case "exclude": service.excludedBundleIDs = ["com.google.Chrome"]
    case "exit": service.forgetHost(41)
    case "lost": service.focusLost(previous: 41)
    default: break
    }
    if reason != "timeout" {
      current = SelectionContext(pid: 41, bundleID: "com.google.Chrome",
        primaryHeight: 900, pointer: .zero)
    }
    await task.value
    #expect(service.preparation == nil)
    #expect(await source.requests == (reason == "caughtUp" ? [41] : []))
    #expect(await source.reads == 0)
  }

  @Test func readinessTimeoutAllowsLaterActivation() async {
    let source = SelectionFixture()
    let service = SelectionCaptureService(source: source, prepare: { pid in
      _ = source.prepare(pid)
      return source.requests.count > 1
    }) {
      SelectionContext(pid: 41, bundleID: "com.google.Chrome", primaryHeight: 900, pointer: .zero)
    }
    service.setMouseEnabled(true)
    await service.preparation?.task.value
    service.activated()
    await service.preparation?.task.value
    service.activated()
    #expect(service.preparation == nil)
    #expect(await source.requests == [41, 41])
    #expect(await source.reads == 0)
  }

  @Test func geometry() {
    #expect(
      app.anchor(CGRect(x: -500, y: -200, width: 120, height: 30))
        == CGRect(x: -500, y: 1070, width: 120, height: 30))
    #expect(app.anchor(CGRect(x: 10, y: 920, width: 80, height: 20)).minY == -40)
    #expect(app.anchor(nil).origin == app.pointer)
    #expect(app.anchor(.zero).origin == app.pointer)
  }

  @Test func recheckEveryField() async throws {
    let source = SelectionFixture()
    let service = SelectionCaptureService(source: source) { app }
    for change in 0...5 {
      await source.set()
      let original = try #require(await service.capture())
      switch change {
      case 0: await source.set(pid: 12)
      case 1: await source.set(window: "other")
      case 2: await source.set(control: "other")
      case 3: await source.set(start: 3)
      case 4: await source.set(text: "abd")
      default: await source.set(editable: false)
      }
      #expect(await service.replace(original, with: "test") == false)
    }
    #expect(await source.writes == 0)
  }

  @Test(arguments: [
    "com.google.Chrome", "com.apple.Safari", "com.openai.codex", "com.alibaba.DingTalkMac",
    "com.stablyai.orca", "com.google.antigravity", "dev.zcode.app",
  ])
  func unverifiedBrowserSelectionRemainsReadOnly(_ bundle: String) async throws {
    let source = SelectionFixture()
    await source.set()
    let service = SelectionCaptureService(source: source) {
      SelectionContext(pid: 10, bundleID: bundle, primaryHeight: 900, pointer: .zero)
    }
    if bundle == "com.google.Chrome" { await source.setNativeField(true) }
    service.excludedBundleIDs = [bundle]
    #expect(await service.capture() == nil)
    #expect(await source.reads == 0)
    service.excludedBundleIDs = []
    let selection = try #require(await service.capture())
    #expect(selection.text == "abc")
    #expect(!selection.isEditable)
    #expect(await service.replace(selection, with: "ABC") == false)
    #expect(await source.writes == 0)
  }

  @Test func groupWithoutSelectionOnlyExplainsExplicitRequests() {
    for length in [nil, 0] as [Int?] {
      for role in ["AXGroup", "AXWebArea"] {
        #expect(SelectionAXSource.explainUnavailable(
          role: role, length: length, explainEmptyGroup: true))
      }
      #expect(!SelectionAXSource.explainUnavailable(
        role: "AXGroup", length: length, explainEmptyGroup: false))
      for role in ["AXTextField", "AXTextArea", "AXSecureTextField", "AXStaticText"] {
        #expect(!SelectionAXSource.explainUnavailable(
          role: role, length: length, explainEmptyGroup: true))
      }
    }
    for length in [-1, 1, 4097] {
      #expect(!SelectionAXSource.explainUnavailable(
        role: "AXGroup", length: length, explainEmptyGroup: true))
    }
  }

  @Test func embeddedUnsupportedRequiresExplicitCompatibility() async throws {
    let source = SelectionFixture()
    await source.set(text: "", editable: false, unsupported: true)
    let service = SelectionCaptureService(source: source) {
      SelectionContext(pid: 10, bundleID: "com.openai.codex", primaryHeight: 900, pointer: .zero)
    }
    #expect(await service.capture() == nil)
    #expect(service.unavailable?.supportsManualCopy == true)
    let manual = try #require(await service.capture(allowManualCopy: true))
    #expect(manual.needsManualCopy && !manual.isEditable)
    #expect(service.unavailable == nil)
    service.focusLost()
    #expect(await service.valid(manual) == false)
  }

  @Test func safariToolbarRequiresPositiveAncestryAtWrite() async throws {
    #expect(SelectionAXSource.nativeToolbarPath(["AXTextField", "AXGroup", "AXToolbar", "AXWindow"]))
    for path in [
      ["AXTextArea", "AXWebArea", "AXWindow"], ["AXTextField", "AXToolbar"],
      ["AXTextField", "AXWebArea", "AXToolbar", "AXWindow"], ["AXTextField", "AXWindow"],
      ["AXTextArea", "AXToolbar", "AXWindow"], []
    ] { #expect(!SelectionAXSource.nativeToolbarPath(path)) }

    let source = SelectionFixture()
    await source.set()
    let service = SelectionCaptureService(source: source) {
      SelectionContext(pid: 10, bundleID: "com.apple.Safari", primaryHeight: 900, pointer: .zero)
    }
    await source.setNativeField(true)
    let old = try #require(await service.capture())
    #expect(old.isEditable)
    await source.setNativeField(false)
    #expect(await service.replace(old, with: "ABC") == false)
    #expect(await source.writes == 0)
    await source.setNativeField(true)
    let fresh = try #require(await service.capture())
    #expect(await service.replace(fresh, with: "ABC"))
    #expect(await source.writes == 1)
  }

  @Test func singleUse() async throws {
    let source = SelectionFixture()
    await source.set()
    let service = SelectionCaptureService(source: source) { app }
    var invalidations = 0
    service.onInvalidated = { invalidations += 1 }
    let old = try #require(await service.capture())
    let new = try #require(await service.capture())
    #expect(await service.replace(old, with: "test") == false)
    async let first = service.replace(new, with: "test")
    async let second = service.replace(new, with: "test")
    let results = await [first, second]
    #expect(results.filter { $0 }.count == 1)
    #expect(await source.writes == 1)
    #expect(invalidations == 2)
  }

  @Test func deniedAndExpired() async throws {
    let source = SelectionFixture()
    await source.set()
    let denied = SelectionCaptureService(source: source) { nil }
    #expect(await denied.capture() == nil)
    let service = SelectionCaptureService(source: source, lifetime: .zero) { app }
    service.excludedBundleIDs = ["test.app"]
    #expect(await service.capture() == nil)
    #expect(await source.reads == 0)
    service.excludedBundleIDs = []
    let stale = try #require(await service.capture())
    #expect(await service.replace(stale, with: "test") == false)
    service.maximumLength = 2
    #expect(await service.capture() == nil)
    await source.set(text: " ")
    #expect(await service.capture() == nil)
    #expect(await source.writes == 0)
  }

  // Compare the real debounce and capture timers without unrelated UI work between them.
  @Test func delayedWake() async {
    await #expect(processExitsWith: .success) {
      try await SelectionCaptureTests().checkDelayedWake()
    }
  }

  private func checkDelayedWake() async throws {
    let source = SelectionFixture()
    await source.set()
    let service = SelectionCaptureService(source: source) { app }
    var events: [SelectionTriggers.Trigger] = []
    let triggers = SelectionTriggers(service: service) { _, reason in events.append(reason) }
    triggers.keyDownCount = { 0 }
    triggers.wake(.mouse)
    await Task.yield()
    service.invalidate()
    try await Task.sleep(for: .milliseconds(350))
    #expect(await source.reads == 0)
    triggers.wake(.mouse)
    triggers.hotkey()
    try await Task.sleep(for: .milliseconds(350))
    #expect(events == [.hotkey])
    triggers.wake(.mouse)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await source.reads == 1)
    try await Task.sleep(for: .milliseconds(300))
    #expect(events == [.hotkey, .mouse])
    triggers.stop()
  }

  @Test(.timeLimit(.minutes(1)), arguments: [2, 3])
  func keyboardActivityCancelsMouseCapture(at observation: Int) async throws {
    let source = SelectionFixture()
    await source.set()
    let service = SelectionCaptureService(source: source) { app }
    var events: [SelectionTriggers.Trigger] = []
    // Await the injected interruption, not a timer competing for MainActor.
    // An unexpected delivery also releases the waiter so the assertions fail.
    let (signal, completion) = AsyncStream<Void>.makeStream()
    let triggers = SelectionTriggers(service: service) { _, reason in
      events.append(reason)
      completion.finish()
    }
    triggers.delayMilliseconds = 0
    var checks = 0
    triggers.keyDownCount = {
      checks += 1
      if checks == observation { completion.finish() }
      return checks < observation ? 7 : 8
    }
    triggers.wake(.mouse)
    var waiter = signal.makeAsyncIterator()
    _ = await waiter.next()
    #expect(checks == observation)
    #expect(events.isEmpty)
    #expect(await source.reads == (observation == 2 ? 0 : 1))
    triggers.stop()
  }

  @Test func mouseCaptureWaitsForPendingSelectionNotifications() {
    let service = SelectionCaptureService(source: SelectionFixture()) { app }
    let triggers = SelectionTriggers(service: service) { _, _ in }
    for (configured, expected) in [(0, 32), (50, 50), (300, 300), (1500, 1500), (1501, 1500)] {
      triggers.delayMilliseconds = configured
      #expect(triggers.mouseCaptureDelay == .milliseconds(expected))
    }
  }

  @Test func mouseGestures() {
    var mouse = SelectionMouseGesture()
    func release() -> Bool { mouse.up() }
    #expect(!release())
    mouse.down(at: .zero, clickCount: 1)
    mouse.drag(to: CGPoint(x: 2, y: 2))
    #expect(!release())
    mouse.down(at: .zero, clickCount: 1)
    mouse.drag(to: CGPoint(x: 0, y: -3))
    mouse.drag(to: .zero)
    #expect(release())
    mouse.down(at: .zero, clickCount: 2)
    #expect(release())
    #expect(!release())
    mouse.down(at: .zero, clickCount: 3)
    #expect(!release())
    mouse.down(at: .zero, clickCount: 2)
    mouse.down(at: .zero, clickCount: 1)
    #expect(!release())
  }

  @Test func taps() {
    for count: UInt32 in [0, 1] {
      var taps = SelectionOptionTaps()
      let step0 = taps.change(optionOnly: true, released: false, time: 0, keyCount: 0)
      #expect(!step0)
      let step1 = taps.change(optionOnly: false, released: true, time: 0.1, keyCount: 0)
      #expect(!step1)
      let step2 = taps.change(optionOnly: true, released: false, time: 0.2, keyCount: 0)
      #expect(!step2)
      let fired = taps.change(optionOnly: false, released: true, time: 0.3, keyCount: count)
      #expect(fired == (count == 0))
    }
  }
}

@AXWorker struct ChromeFocusWakeTests {
  @Test func signalledBeforeWaiting() async throws {
    let wake = ChromeFocusWake()
    wake.signal()
    #expect(try await wake.wait(until: .now + .seconds(1)))
    wake.signal()
    #expect(try await !wake.wait(until: .now))
  }

  @Test func timerThenEvent() async throws {
    let wake = ChromeFocusWake()
    #expect(try await !wake.wait(until: .now))
    let wait = Task { @AXWorker in try await wake.wait(until: .now + .seconds(1)) }
    try await Task.sleep(for: .milliseconds(10))
    wake.signal()
    #expect(try await wait.value)
    #expect(try await !wake.wait(until: .now))
  }

  @Test(arguments: ["stop", "cancel", "afterEvent"])
  func concurrentStopAndSignal(order: String) async throws {
    let wake = ChromeFocusWake()
    if order == "afterEvent" {
      wake.signal()
      #expect(try await wake.wait(until: .now))
    }
    let wait = Task { @AXWorker in try await wake.wait(until: .now + .seconds(1)) }
    try await Task.sleep(for: .milliseconds(5))
    if order == "cancel" {
      wake.signal()
      wait.cancel()
    } else {
      wake.stop()
    }
    wake.signal()
    wake.signal()
    do {
      _ = try await wait.value
      Issue.record("Stopped wake must never cause another probe")
    } catch is CancellationError {}
    wake.stop()
    wake.stop()
    wake.signal()
    await #expect(throws: CancellationError.self) { try await wake.wait(until: .now) }
  }

  @Test func cancellationDoesNotProbe() async throws {
    let wake = ChromeFocusWake()
    let wait = Task { @AXWorker in try await wake.wait(until: .now + .seconds(1)) }
    try await Task.sleep(for: .milliseconds(10))
    wait.cancel()
    do {
      _ = try await wait.value
      Issue.record("Expected cancellation")
    } catch is CancellationError {}
  }
}
