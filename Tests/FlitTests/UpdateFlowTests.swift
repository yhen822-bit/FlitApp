import AppKit
import CryptoKit
import Foundation
import Testing

@testable import Flit

@Test @MainActor func manualCheckKeepsTheAutomaticSchedule() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let start = rig.clock
  rig.schedule.started(now: start)

  // An hour later a manual check reports and records, but leaves the next automatic time alone.
  rig.advance(3600)
  rig.updates.check()
  await rig.settle()
  #expect(rig.checks == 1 && rig.schedule.next == start.addingTimeInterval(14_400))
  #expect(rig.updates.status == "已是最新版本")
  #expect(rig.updates.last == start.addingTimeInterval(3600))
  #expect(rig.updates.lastSummary == UpdateStamp.text(start.addingTimeInterval(3600)) + " · 已是最新版本")
  #expect(rig.updates.plan == UpdateStamp.text(start.addingTimeInterval(14_400)))
  #expect(rig.updates.events.map(\.label) == ["手动检查"])
  #expect(rig.updates.events.first?.result == "已是最新版本")

  // A failed manual check moves nothing either.
  rig.offline = true
  rig.advance(60)
  rig.updates.check()
  await rig.settle()
  #expect(rig.checks == 2 && rig.schedule.next == start.addingTimeInterval(14_400))
  #expect(rig.schedule.failures == 0)
  #expect(rig.updates.status == UpdateFailure.connection.rawValue)
  #expect(rig.updates.plan == UpdateStamp.text(start.addingTimeInterval(14_400)))

  // Once the automatic time has passed, a manual check stands in for it instead of doubling up.
  rig.offline = false
  rig.advance(14_400 - 3660)
  rig.updates.check()
  await rig.settle()
  #expect(rig.checks == 3 && rig.schedule.next == start.addingTimeInterval(28_800))
  #expect(rig.updates.events.first?.label == "手动检查")
}

@Test @MainActor func automaticFailuresBackOffAndRecover() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let schedule = rig.schedule
  rig.offline = true
  rig.updates.tick()
  await rig.settle()
  #expect(rig.checks == 1 && schedule.failures == 1)
  #expect(schedule.next == rig.clock.addingTimeInterval(60))
  #expect(rig.updates.status == "暂时无法连接更新服务器，请检查网络，1 分钟后自动重试。")
  #expect(rig.updates.plan == UpdateStamp.text(rig.clock.addingTimeInterval(60)) + " 自动重试")
  #expect(rig.updates.lastResult == UpdateFailure.connection.rawValue)

  // Nothing before each retry time; then the next step of the backoff.
  for (attempt, delay) in [(2, 120.0), (3, 240.0), (4, 480.0)] {
    let retry = schedule.next!
    rig.clock = retry.addingTimeInterval(-1)
    rig.updates.tick()
    await rig.settle()
    #expect(rig.checks == attempt - 1)
    rig.clock = retry
    rig.updates.tick()
    await rig.settle()
    #expect(rig.checks == attempt && schedule.failures == attempt)
    #expect(schedule.next == retry.addingTimeInterval(delay))
  }
  #expect(rig.updates.status == "暂时无法连接更新服务器，请检查网络，8 分钟后自动重试。")

  // Waking from sleep retries a transient failure at once instead of waiting out the backoff.
  rig.updates.woke()
  await rig.settle()
  #expect(rig.checks == 5 && schedule.failures == 1)
  #expect(schedule.next == rig.clock.addingTimeInterval(60))

  // Success clears the failures and returns to the four-hour cadence.
  rig.offline = false
  rig.clock = schedule.next!
  rig.updates.tick()
  await rig.settle()
  #expect(rig.checks == 6 && schedule.failures == 0)
  #expect(schedule.next == rig.clock.addingTimeInterval(14_400))
  #expect(rig.updates.status == "已是最新版本")
  #expect(rig.updates.events.first?.label == "自动检查")
  rig.updates.tick()
  await rig.settle()
  #expect(rig.checks == 6)
}

@Test @MainActor func serverLimitsKeepTheirOwnTime() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let schedule = rig.schedule
  let until = rig.clock.addingTimeInterval(120)
  rig.updates.fetchLatest = { _, _ in
    rig.checks += 1
    throw RateLimit(endpoint: .latest, until: until)
  }
  rig.updates.tick()
  await rig.settle()
  #expect(rig.checks == 1)
  #expect(schedule.limit(.latest, now: rig.clock)?.until == until)
  #expect(schedule.next == rig.clock.addingTimeInterval(3600))
  #expect(rig.updates.status == "GitHub 暂时限制请求，请在 " + until.formatted() + " 后重试。")
  #expect(rig.updates.plan == "GitHub 限制请求，" + UpdateStamp.text(until) + " 后重试")

  // Sleep, wake and a relaunch all wait for the server.
  rig.clock = until
  rig.updates.woke()
  await rig.settle()
  let relaunched = UpdateRig.make(home)
  relaunched.clock = rig.clock.addingTimeInterval(60)
  relaunched.updates.fetchLatest = { _, _ in
    relaunched.checks += 1
    throw RateLimit(endpoint: .latest, until: until)
  }
  relaunched.updates.tick()
  await relaunched.settle()
  #expect(relaunched.checks == 0)
  relaunched.clock = schedule.next!
  relaunched.updates.tick()
  await relaunched.settle()
  #expect(relaunched.checks == 1)
}

@Test @MainActor func manualAndAutomaticWorkNeverOverlap() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  let (requests, answer) = AsyncStream<Void>.makeStream()
  rig.updates.fetchLatest = { current, _ in
    rig.checks += 1
    if rig.checks == 1 { for await _ in requests {} }
    return unchanged(current)
  }

  // An automatic check is in flight: manual, automatic and install requests are all dropped.
  rig.updates.tick()
  var running = rig.updates.task
  rig.updates.check()
  rig.updates.tick()
  rig.updates.download()
  #expect(rig.updates.task == running && rig.updates.background)
  answer.finish()
  await rig.settle()
  #expect(rig.checks == 1 && !rig.updates.busy)

  // A manual check in flight is not joined by the automatic timer.
  let (held, release) = AsyncStream<Void>.makeStream()
  rig.home.defaults.set(rig.clock.addingTimeInterval(-5), forKey: "publicUpdateNext")
  rig.updates.fetchLatest = { current, _ in
    rig.checks += 1
    if rig.checks == 2 { for await _ in held {} }
    return unchanged(current)
  }
  let start = rig.clock
  rig.updates.check()
  running = rig.updates.task
  rig.updates.tick()
  #expect(rig.updates.task == running && !rig.updates.background)
  release.finish()
  await rig.settle()
  #expect(rig.checks == 2)
  // The overdue automatic check was satisfied by that manual one.
  #expect(rig.schedule.next == start.addingTimeInterval(14_400))
}

@Test @MainActor func manualCheckInstallsWhenIdleInstallIsOn() async throws {
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  var rules: [Bool] = []
  rig.updates.canRestart = { background in
    rules.append(background)
    return true
  }
  rig.updates.check()
  await rig.settle()
  #expect(rig.checks == 1 && rig.stages == ["v0.2.17"])
  // The install follows the idle preference, so it waits for the settings window to close.
  #expect(rules == [true, true])
  #expect(rig.validated == ["0.2.17"])
  #expect(rig.handed == ["0.2.17"] && rig.terminated == 1)
  #expect(rig.request?.helper == 4_242)
  #expect(rig.updates.events.map(\.label) == ["自动安装", "手动检查"])

  // With idle install off, a manual check only reports the release.
  let quietHome = try UpdateHome.make()
  defer { quietHome.clean() }
  let quiet = UpdateRig.make(quietHome)
  quiet.latest = published("v0.2.18")
  quiet.updates.check()
  await quiet.settle()
  #expect(quiet.stages.isEmpty && quiet.request == nil)
  #expect(quiet.updates.release?.tag_name == "v0.2.18")
  #expect(quiet.updates.status == "发现正式版 0.2.18" && quiet.announced == [true])
  // With no schedule yet, that manual check started the automatic one.
  #expect(quiet.updates.plan == UpdateStamp.text(quiet.clock.addingTimeInterval(14_400)))
}

@Test @MainActor func waitsForIdleAndRevalidatesAfterABusyMoment() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  var probes = 0
  rig.updates.canRestart = { _ in
    probes += 1
    return [true, false, true, true][probes - 1]
  }
  rig.updates.release = published()
  rig.updates.download()
  await rig.settle()
  // Idle, then busy again at the revalidation, then idle: two validations, one handoff.
  #expect(probes == 4 && rig.validated == ["0.2.17", "0.2.17"])
  #expect(rig.handed == ["0.2.17"] && !rig.updates.background)
}

@Test @MainActor func turningIdleInstallOffCancelsAWaitingInstall() async throws {
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in false }
  rig.updates.tick()
  await rig.wait { rig.updates.waiting }
  #expect(rig.updates.plan == "等待空闲后安装 0.2.17")
  #expect(rig.updates.lastSummary.hasSuffix("发现正式版 0.2.17"))
  #expect(FileManager.default.fileExists(atPath: rig.folder.path))
  rig.updates.autoInstall = false
  await rig.settle()
  #expect(rig.updates.status == "已取消" && rig.request == nil)
  #expect(home.leftovers.isEmpty && home.defaults.data(forKey: "updatePending") == nil)
  #expect(rig.handed.isEmpty && !home.defaults.bool(forKey: "installWhenIdle"))
}

@Test @MainActor func quittingKeepsTheVerifiedCopyAndRelaunchResumes() async throws {
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in false }
  rig.updates.tick()
  await rig.quitWhileWaiting()
  let request = rig.request
  #expect(request?.source == .automatic && rig.handed.isEmpty)
  #expect(home.leftovers == [".flit-" + request!.id.uuidString])
  #expect(home.defaults.data(forKey: "updatePending") != nil)

  // Relaunch: the same defaults and folder, a new process.
  let again = UpdateRig.make(home)
  again.clock = rig.clock.addingTimeInterval(600)
  again.latest = published()
  again.checksum = rig.checksum
  again.updates.canRestart = { _ in true }
  #expect(again.request == request)
  #expect(again.updates.plan == "即将继续安装 0.2.17")
  again.updates.tick()
  await again.settle()
  // The published release, its checksum and the staged copy were all read again; nothing downloaded.
  #expect(again.checks == 1 && again.stages.isEmpty)
  #expect(again.validated == ["0.2.17", "0.2.17"])
  #expect(again.handed == ["0.2.17"] && again.terminated == 1)
  #expect(again.updates.release?.tag_name == "v0.2.17" && again.announced == [true])
}

@Test(arguments: ["gone", "corrupt", "tampered"]) @MainActor
func relaunchDownloadsAgainWhenTheCopyIsUnusable(_ damage: String) async throws {
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in false }
  rig.updates.tick()
  await rig.quitWhileWaiting()
  let request = rig.request

  switch damage {
  case "gone": try FileManager.default.removeItem(at: rig.folder)
  case "corrupt": try Data("truncated".utf8).write(to: rig.folder.appending(path: "package.dmg"))
  default: break
  }

  let again = UpdateRig.make(home)
  again.latest = published()
  again.checksum = rig.checksum
  again.updates.canRestart = { _ in true }
  if damage == "tampered" {
    // The copy on disk no longer matches its signature; the fresh download validates fine.
    again.updates.revalidate = { _, version in
      again.validated.append(version)
      if again.validated.count == 1 { throw UpdateFailure.invalid }
    }
  }
  again.updates.tick()
  await again.settle()
  #expect(again.checks == 1 && again.stages == ["v0.2.17"])
  #expect(again.handed == ["0.2.17"] && again.terminated == 1)
  // The request keeps its identity; only the copy is replaced.
  #expect(again.request?.id == request?.id)
  #expect(again.updates.events.contains { $0.result.hasPrefix("已验证，等待空闲") })
}

@Test @MainActor func relaunchDropsStaleOrUnwantedRequests() async throws {
  // A newer release replaced the one that was waiting: install that instead.
  var home = try UpdateHome.make(installWhenIdle: true)
  var rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in false }
  rig.updates.tick()
  await rig.quitWhileWaiting()
  let stale = rig.request!
  var again = UpdateRig.make(home)
  again.latest = published("v0.2.18")
  again.updates.canRestart = { _ in true }
  again.updates.tick()
  await again.settle()
  #expect(again.stages == ["v0.2.18"] && again.handed == ["0.2.18"])
  #expect(again.request?.tag == "v0.2.18")
  #expect(!FileManager.default.fileExists(atPath: home.root.appending(path: ".flit-" + stale.id.uuidString).path))
  home.clean()

  // The release was withdrawn: nothing is installed and the copy is removed.
  home = try UpdateHome.make(installWhenIdle: true)
  rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in false }
  rig.updates.tick()
  await rig.quitWhileWaiting()
  again = UpdateRig.make(home)
  again.updates.tick()
  await again.settle()
  #expect(again.stages.isEmpty && again.handed.isEmpty && again.request == nil)
  #expect(again.updates.status == "已是最新版本" && home.leftovers.isEmpty)
  home.clean()

  // A manual request survives with idle install off; an automatic one needs the switch.
  home = try UpdateHome.make()
  rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in false }
  rig.updates.release = published()
  rig.updates.download()
  await rig.quitWhileWaiting()
  again = UpdateRig.make(home)
  again.latest = published()
  again.checksum = rig.checksum
  again.updates.canRestart = { _ in true }
  again.updates.tick()
  await again.settle()
  #expect(again.stages.isEmpty && again.handed == ["0.2.17"])
  #expect(again.updates.background == false && again.request?.helper == 4_242)
  home.clean()

  home = try UpdateHome.make(installWhenIdle: true)
  rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in false }
  rig.updates.tick()
  await rig.quitWhileWaiting()
  home.defaults.set(false, forKey: "installWhenIdle")
  again = UpdateRig.make(home)
  again.updates.tick()
  await again.wait { again.request == nil && home.leftovers.isEmpty }
  await again.settle()
  #expect(again.request == nil && again.stages.isEmpty && again.checks == 0)
  #expect(again.updates.status == "已关闭自动安装，取消等待中的更新。" && home.leftovers.isEmpty)
  home.clean()
}

// Keep the actual notification deadline on an independent main actor.
@Test func runningVersionConfirmsTheHandoffOnce() async {
  await #expect(processExitsWith: .success) {
    try await checkRunningVersionConfirmsTheHandoffOnce()
  }
}

@MainActor private func checkRunningVersionConfirmsTheHandoffOnce() async throws {
  // The new version starts: confirm quietly, drop the request and its folder, then stay silent.
  var home = try UpdateHome.make(installWhenIdle: true)
  let request = PendingInstall(id: UUID(), tag: "v0.2.17", source: .automatic)
  try home.defaults.write(request, key: "updatePending")
  let folder = home.root.appending(path: ".flit-" + request.id.uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  var rig = UpdateRig.make(home, current: "0.2.17")
  // Subscribe before tick. An early callback is buffered; a missing callback ends
  // the stream at the original deadline. Count all deliveries, including repeats.
  let (events, sender) = AsyncStream<ContinuousClock.Instant>.makeStream()
  let record = rig.updates.upgraded
  rig.updates.upgraded = { version in
    record(version)
    sender.yield(.now)
  }
  let deadline = ContinuousClock.now + .seconds(5)
  let timeout = Task {
    try await Task.sleep(until: deadline, clock: .continuous)
    sender.finish()
  }
  defer { timeout.cancel(); sender.finish() }
  rig.updates.tick()
  var iterator = events.makeAsyncIterator()
  let delivery = await iterator.next()
  #expect(delivery.map { $0 < deadline } == true)
  #expect(rig.notices == ["0.2.17"] && rig.request == nil)
  await rig.wait { !FileManager.default.fileExists(atPath: folder.path) }
  #expect(!FileManager.default.fileExists(atPath: folder.path))
  #expect(rig.updates.events.first?.label == "更新")
  #expect(rig.updates.events.first?.result == "已更新到 0.2.17")
  #expect(rig.updates.events.first?.date == rig.clock)
  #expect(rig.schedule.next == rig.clock.addingTimeInterval(14_400))
  rig.updates.tick()
  await rig.settle()
  #expect(rig.notices.count == 1 && rig.checks == 0 && rig.stages.isEmpty)
  home.clean()

  // The finishing process still owns the folder while it watches the new version.
  home = try UpdateHome.make()
  var watching = request
  watching.helper = getpid()
  try home.defaults.write(watching, key: "updatePending")
  let kept = home.root.appending(path: ".flit-" + request.id.uuidString)
  try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
  rig = UpdateRig.make(home, current: "0.2.17")
  rig.updates.tick()
  await rig.settle()
  #expect(rig.request == watching && FileManager.default.fileExists(atPath: kept.path))
  #expect(rig.notices.isEmpty && rig.updates.events.isEmpty)
  home.clean()

  // An older request is dropped without a word; nothing ever swaps backwards.
  home = try UpdateHome.make(installWhenIdle: true)
  let older = PendingInstall(id: UUID(), tag: "v0.2.15", source: .automatic)
  try home.defaults.write(older, key: "updatePending")
  let leftover = home.root.appending(path: ".flit-" + older.id.uuidString)
  try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
  rig = UpdateRig.make(home)
  rig.latest = published("v0.2.15")
  rig.updates.tick()
  await rig.settle()
  #expect(rig.request == nil && rig.notices.isEmpty && rig.stages.isEmpty)
  await rig.wait { !FileManager.default.fileExists(atPath: leftover.path) }
  #expect(!FileManager.default.fileExists(atPath: leftover.path))
  home.clean()
}

@Test(arguments: [UpdateFailure.checksum, UpdateFailure.invalid]) @MainActor
func rejectedPackagesStopUntilARetryIsDeliberate(_ failure: UpdateFailure) async throws {
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in true }
  rig.stageError = failure
  rig.updates.tick()
  await rig.settle()
  #expect(rig.stages.count == 1 && rig.handed.isEmpty)
  #expect(rig.updates.status == failure.rawValue)
  #expect(rig.request == nil && rig.updates.blocked == "v0.2.17")
  #expect(home.leftovers.isEmpty && rig.schedule.failures == 0)

  // Later automatic checks find the same release and leave it alone.
  for _ in 0..<2 {
    rig.clock = rig.schedule.next!
    rig.updates.tick()
    await rig.settle()
  }
  #expect(rig.stages.count == 1 && rig.updates.release?.tag_name == "v0.2.17")
  #expect(rig.updates.status == "上次安装未通过验证，已停止自动重试。可手动更新。")

  // Enabling idle install again does not repeat it either; the button does, on purpose.
  rig.updates.autoInstall = false
  rig.updates.autoInstall = true
  await rig.settle()
  #expect(rig.stages.count == 1)
  rig.stageError = nil
  rig.updates.download()
  await rig.settle()
  #expect(rig.stages.count == 2 && rig.updates.blocked == nil)
  #expect(rig.handed == ["0.2.17"] && home.defaults.string(forKey: "updateBlocked") == nil)
}

@Test @MainActor func transientDownloadFailuresRetryWithBackoff() async throws {
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in true }
  rig.stageError = URLError(.networkConnectionLost)
  rig.updates.tick()
  await rig.settle()
  #expect(rig.stages.count == 1 && rig.request?.tag == "v0.2.17")
  #expect(rig.updates.status == "暂时无法连接更新服务器，请检查网络，1 分钟后重试安装 0.2.17。")
  #expect(rig.schedule.pendingRetry == rig.clock.addingTimeInterval(60))
  #expect(home.leftovers.isEmpty)

  // The request waits for its retry time, then starts over with the release and hash checks.
  rig.advance(30)
  rig.updates.tick()
  await rig.settle()
  #expect(rig.stages.count == 1)
  rig.stageError = nil
  rig.advance(30)
  rig.updates.tick()
  await rig.settle()
  #expect(rig.checks == 2 && rig.stages.count == 2 && rig.handed == ["0.2.17"])

  // A server limit on downloads holds the request until the stated time.
  let limitedHome = try UpdateHome.make(installWhenIdle: true)
  defer { limitedHome.clean() }
  let limited = UpdateRig.make(limitedHome)
  limited.latest = published("v0.2.18")
  limited.updates.canRestart = { _ in true }
  let until = limited.clock.addingTimeInterval(120)
  limited.updates.stage = { _, _, _ in throw RateLimit(endpoint: .downloads, until: until) }
  limited.updates.tick()
  await limited.settle()
  #expect(limited.request?.tag == "v0.2.18" && limited.handed.isEmpty)
  #expect(limitedHome.defaults.object(forKey: "updatePendingRetry") as? Date == until)
  #expect(limitedHome.defaults.object(forKey: UpdateEndpoint.downloads.key) as? Date == until)
  limited.advance(60)
  limited.updates.tick()
  await limited.settle()
  #expect(limited.stages.isEmpty)
  limited.updates.stage = { release, installer, _ in try limited.stageFiles(for: release, id: installer.id) }
  limited.advance(60)
  limited.updates.tick()
  await limited.settle()
  #expect(limited.handed == ["0.2.18"])
}

@Test @MainActor func cancelAndLaterClearTheRequest() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  let rig = UpdateRig.make(home)
  rig.latest = published()
  let (parts, finish) = AsyncStream<Void>.makeStream()
  rig.updates.stage = { release, _, _ in
    rig.stages.append(release.tag_name)
    for await _ in parts {}
  }
  rig.updates.release = published()
  rig.updates.download()
  await rig.wait { rig.stages.count == 1 }
  rig.updates.task?.cancel()
  finish.finish()
  await rig.settle()
  #expect(rig.request == nil && rig.updates.status == "已取消")
  #expect(home.leftovers.isEmpty && home.defaults.data(forKey: "updatePending") == nil)

  // Later drops a request that is waiting for its relaunch, along with the release.
  rig.updates.stage = { release, installer, _ in
    rig.stages.append(release.tag_name)
    try rig.stageFiles(for: release, id: installer.id)
  }
  rig.updates.canRestart = { _ in false }
  rig.updates.download()
  await rig.quitWhileWaiting()
  let waiting = rig.request
  rig.updates.release = published()
  rig.updates.deferUpdate()
  await rig.wait { rig.request == nil && home.leftovers.isEmpty }
  #expect(waiting?.tag == "v0.2.17" && rig.updates.release == nil)
  #expect(rig.updates.status == "已推迟更新" && rig.announced.last == false)
  #expect(rig.updates.events.first?.result == "已推迟 0.2.17")
  rig.updates.tick()
  await rig.settle()
  #expect(rig.stages.count == 2 && rig.handed.isEmpty)
}

@Test @MainActor func failedLaunchNeverRepeatsTheRolledBackPackage() async throws {
  let home = try UpdateHome.make(installWhenIdle: true)
  defer { home.clean() }
  let request = PendingInstall(id: UUID(), tag: "v0.2.17", source: .automatic, helper: 1)
  try home.defaults.write(request, key: "updatePending")
  let folder = home.root.appending(path: ".flit-" + request.id.uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let rig = UpdateRig.make(home)
  rig.latest = published()
  rig.updates.canRestart = { _ in true }
  rig.updates.failedLaunch()
  await rig.settle()
  #expect(!rig.updates.autoInstall && rig.updates.automatic)
  #expect(!home.defaults.bool(forKey: "installWhenIdle"))
  #expect(rig.updates.blocked == "v0.2.17")
  #expect(rig.updates.status == "更新未成功，已恢复旧版并关闭自动安装。请重新检查更新。")
  await rig.wait { home.leftovers.isEmpty }
  #expect(rig.request == nil && home.leftovers.isEmpty)
  #expect(rig.updates.events.first?.result == "未成功，已恢复旧版")

  // Neither the timer nor the switch installs that package again.
  rig.updates.tick()
  await rig.settle()
  rig.updates.autoInstall = true
  await rig.settle()
  #expect(rig.stages.isEmpty && rig.handed.isEmpty && rig.checks == 1)
  #expect(rig.updates.release?.tag_name == "v0.2.17")
}

// The workspace observer and reconnect delay both run on the main actor.
// Keep their real timing independent of other tests' synchronous UI work.
@Test func wakingCatchesUpOnAnOverdueCheck() async {
  await #expect(processExitsWith: .success) {
    try await checkWakingCatchesUpOnAnOverdueCheck()
  }
}

@MainActor private func checkWakingCatchesUpOnAnOverdueCheck() async throws {
  let home = try UpdateHome.make()
  defer { home.clean() }
  // The previous session checked four hours before this launch.
  let rig = UpdateRig.make(home)
  rig.home.defaults.set(rig.clock, forKey: "updateCheck")
  rig.home.defaults.set(rig.clock.addingTimeInterval(14_400), forKey: "publicUpdateNext")
  rig.updates.start()
  await rig.settle()
  #expect(rig.checks == 0 && rig.home.defaults.double(forKey: "updateCadence") == UpdateSchedule.interval)

  // The Mac sleeps past the due time; the wake notification checks right away.
  rig.advance(18_000)
  NSWorkspace.shared.notificationCenter.post(
    Notification(name: NSWorkspace.didWakeNotification))
  await rig.wait { rig.checks == 1 && rig.updates.task == nil }
  #expect(rig.checks == 1 && rig.updates.task == nil)
  #expect(rig.updates.last == rig.clock)
  #expect(rig.schedule.next == rig.clock.addingTimeInterval(14_400))

  // A transient failure before sleeping is retried on wake, not left in backoff.
  rig.offline = true
  rig.clock = rig.schedule.next!
  rig.updates.tick()
  await rig.settle()
  #expect(rig.schedule.failures == 1)
  rig.offline = false
  rig.advance(120)
  NSWorkspace.shared.notificationCenter.post(
    Notification(name: NSWorkspace.screensDidWakeNotification))
  await rig.wait { rig.checks == 3 && rig.updates.task == nil }
  #expect(rig.checks == 3 && rig.updates.task == nil)
  #expect(rig.schedule.failures == 0)
}
