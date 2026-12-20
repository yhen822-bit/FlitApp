import AppKit
import Testing

@testable import Flit

// Keep the real five-second quit deadline independent of unrelated main-actor work.
@Test func terminationWaitsForFollowupsAndRepliesOnce() async {
  await #expect(processExitsWith: .success) {
    try await checkTerminationWaitsForFollowupsAndRepliesOnce()
  }
}

@MainActor private func checkTerminationWaitsForFollowupsAndRepliesOnce() async throws {
  try #require(Preferences.testSuite != nil)
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let clipboard = Clipboard()
  let writes = PendingWrites()
  let quit = Termination()
  var events = [String]()
  clipboard.pendingOperations = 1
  writes.submit {
    writes.submit {
      try? await Task.sleep(for: .milliseconds(70))
      events.append("saved")
    }
  }
  let first = quit.request(clipboard: clipboard, writes: writes, updates: rig.updates) {
    events.append($0 ? "yes" : "no")
  }
  let second = quit.request(clipboard: clipboard, writes: writes, updates: rig.updates) { _ in
    events.append("duplicate")
  }
  #expect(first == .terminateLater && second == .terminateLater)
  #expect(!quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
  clipboard.pendingOperations = 0
  await rig.wait { events.count >= 2 }
  #expect(events == ["saved", "yes"])
  #expect(quit.requested && writes.isEmpty)
  #expect(quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
  #expect(!quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
}

@Test @MainActor func terminationTimeoutAndRetry() async throws {
  try #require(Preferences.testSuite != nil)
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let clipboard = Clipboard()
  let writes = PendingWrites()
  let quit = Termination(timeout: .milliseconds(50))
  var replies = [Bool]()
  #expect(quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
  clipboard.pendingOperations = 1
  let response = quit.request(clipboard: clipboard, writes: writes, updates: rig.updates) {
    replies.append($0)
  }
  #expect(response == .terminateLater)
  rig.updates.check()
  #expect(!rig.updates.busy)
  await rig.wait { !replies.isEmpty }
  #expect(replies == [false] && !quit.requested)
  rig.latest = published()
  rig.updates.check()
  await rig.settle()
  #expect(rig.checks == 1)
  clipboard.pendingOperations = 0
  #expect(quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
  let retry = quit.request(clipboard: clipboard, writes: writes, updates: rig.updates) {
    replies.append($0)
  }
  #expect(retry == .terminateNow && replies == [false])
}

@Test @MainActor func terminationCancelKeepsStagedUpdate() async throws {
  try #require(Preferences.testSuite != nil)
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.tick()
  await rig.wait { rig.updates.waiting }
  let staged = try #require(rig.request)
  let clipboard = Clipboard()
  let quit = Termination()
  var replies = [Bool]()
  let response = quit.request(clipboard: clipboard, writes: PendingWrites(), updates: rig.updates) {
    replies.append($0)
  }
  #expect(response == .terminateLater)
  quit.cancel()
  await rig.settle()
  await rig.wait { !replies.isEmpty }
  #expect(replies == [false] && !quit.requested && rig.request == staged)
  rig.updates.canRestart = { _ in !quit.requested && clipboard.pendingOperations == 0 }
  rig.updates.tick()
  await rig.settle()
  #expect(rig.handed == ["0.2.17"] && rig.terminated == 1)
}

@Test @MainActor func terminationRejectsNewScreenshotHistory() async throws {
  try #require(Preferences.testSuite != nil)
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = try await Storage.open(at: root)
  let clipboard = Clipboard()
  clipboard.store = store
  clipboard.beginTermination()
  clipboard.copiedScreenshot(Data([1]), source: "fixture", secure: false)
  #expect(clipboard.pendingOperations == 0)
  #expect(try await store.history().isEmpty)
}

@Test @MainActor func terminationDrainsAcceptedScreenshot() async throws {
  try #require(Preferences.testSuite != nil)
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let root = home.root.appending(path: "History")
  let store = try await Storage.open(at: root)
  let clipboard = Clipboard()
  clipboard.store = store
  let png = try #require(Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
  clipboard.copiedScreenshot(png, source: "fixture", secure: false)
  let quit = Termination()
  var replies = [Bool]()
  let response = quit.request(clipboard: clipboard, writes: PendingWrites(), updates: rig.updates) {
    replies.append($0)
  }
  #expect(response == .terminateLater)
  clipboard.copiedScreenshot(Data([7]), source: "fixture", secure: false)
  #expect(clipboard.pendingOperations == 1)
  await rig.wait { !replies.isEmpty }
  #expect(replies == [true] && clipboard.pendingOperations == 0)
  let reopened = try await Storage.open(at: root)
  let clips = try await reopened.history()
  #expect(clips.count == 1)
  let clip = try #require(clips.first)
  #expect(try await reopened.payload(clip.id).items == [["public.png": png]])
  let folder = try await reopened.folder(clip.id)
  #expect(FileManager.default.fileExists(atPath: folder.appending(path: "thumbnail.png").path))
}

@Test @MainActor func terminationRetryWhileWriteIsStillPending() async throws {
  try #require(Preferences.testSuite != nil)
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let clipboard = Clipboard()
  let writes = PendingWrites()
  let quit = Termination(timeout: .milliseconds(75))
  var replies = [Bool]()
  #expect(quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
  clipboard.pendingOperations = 1
  func request() -> NSApplication.TerminateReply {
    quit.request(clipboard: clipboard, writes: writes, updates: rig.updates) { replies.append($0) }
  }
  #expect(request() == .terminateLater)
  await rig.wait { !replies.isEmpty }
  #expect(replies == [false] && !quit.requested && clipboard.pendingOperations == 1)
  #expect(request() == .terminateLater)
  #expect(request() == .terminateLater)
  clipboard.pendingOperations = 0
  await rig.wait { replies.count == 2 }
  #expect(replies == [false, true] && quit.requested)
}

@Test @MainActor func externalApprovalStillSchedulesOneQuit() throws {
  try #require(Preferences.testSuite != nil)
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let clipboard = Clipboard()
  let quit = Termination()
  let response = quit.request(clipboard: clipboard, writes: PendingWrites(), updates: rig.updates) {
    _ in Issue.record("Unexpected asynchronous reply")
  }
  #expect(response == .terminateNow && quit.requested)
  #expect(quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
  #expect(!quit.scheduleQuit(clipboard: clipboard, updates: rig.updates))
}
