import SwiftUI

struct UpdateSchedule {
  static let interval: TimeInterval = 4 * 3600
  static let legacyInterval: TimeInterval = 24 * 3600
  static let retryBase: TimeInterval = 60
  let defaults: UserDefaults

  func limit(_ endpoint: UpdateEndpoint, now: Date = Date()) -> RateLimit? {
    guard let until = defaults.object(forKey: endpoint.key) as? Date, until > now else { return nil }
    return RateLimit(endpoint: endpoint, until: until)
  }

  var next: Date? { defaults.object(forKey: "publicUpdateNext") as? Date }
  var failures: Int { defaults.integer(forKey: "updateFailures") }
  var pendingRetry: Date? { defaults.object(forKey: "updatePendingRetry") as? Date }

  func due(now: Date = Date()) -> Bool {
    // Legacy updateCheck includes REST failures. Start the public schedule independently.
    (next ?? .distantPast) <= now && limit(.latest, now: now) == nil
  }

  func started(now: Date = Date()) {
    defaults.set(now.addingTimeInterval(Self.interval), forKey: "publicUpdateNext")
  }

  func record(_ limit: RateLimit, checking: Bool, now: Date = Date()) {
    defaults.set(limit.until, forKey: limit.endpoint.key)
    defaults.removeObject(forKey: "updateFailures")
    if checking {
      defaults.set(max(limit.until, now.addingTimeInterval(3600)), forKey: "publicUpdateNext")
    }
  }

  // One minute doubling up to the regular interval.
  static func retryDelay(after failures: Int) -> TimeInterval {
    min(retryBase * pow(2, Double(max(failures, 1) - 1)), interval)
  }

  @discardableResult
  func failed(pending: Bool, now: Date = Date()) -> TimeInterval {
    let count = failures + 1
    let delay = Self.retryDelay(after: count)
    defaults.set(count, forKey: "updateFailures")
    defaults.set(
      now.addingTimeInterval(delay), forKey: pending ? "updatePendingRetry" : "publicUpdateNext")
    return delay
  }

  func recovered() {
    guard failures != 0 || pendingRetry != nil else { return }
    defaults.removeObject(forKey: "updateFailures")
    defaults.removeObject(forKey: "updatePendingRetry")
  }

  // A launch or wake is a new attempt after a transient failure, never around a server limit.
  func retryNow(now: Date = Date()) {
    guard failures != 0 else { return }
    recovered()
    defaults.set(now, forKey: "publicUpdateNext")
  }

  // Earlier releases scheduled a day ahead. Bring a pending day in line once.
  func migrate(now: Date = Date()) {
    guard defaults.object(forKey: "updateCadence") == nil else { return }
    defaults.set(Self.interval, forKey: "updateCadence")
    guard let next, limit(.latest, now: now) == nil,
      let last = defaults.object(forKey: "updateCheck") as? Date
    else { return }
    let shortened = last.addingTimeInterval(Self.interval)
    if shortened < next { defaults.set(shortened, forKey: "publicUpdateNext") }
  }
}

enum UpdateSource: String, Codable, Sendable {
  case manual, automatic

  var title: String { self == .manual ? "手动" : "自动" }
}

// Saved before downloading so that quitting during the wait resumes after a relaunch.
// It only names a release: the folder, package and signature are all verified again.
struct PendingInstall: Codable, Equatable, Sendable {
  let id: UUID
  let tag: String
  let source: UpdateSource
  var helper: pid_t?

  var version: String { tag.hasPrefix("v") ? String(tag.dropFirst()) : tag }
}

struct UpdateEvent: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  let date: Date
  let label: String
  let result: String
}

enum UpdateStamp {
  static func text(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
    return [parts.month, parts.day].compactMap { $0.map(pad) }.joined(separator: "-") + " "
      + [parts.hour, parts.minute].compactMap { $0.map(pad) }.joined(separator: ":")
  }

  static func wait(_ delay: TimeInterval) -> String {
    if delay.truncatingRemainder(dividingBy: 3600) == 0 { return "\(Int(delay / 3600)) 小时" }
    return "\(max(1, Int(delay / 60))) 分钟"
  }

  private static func pad(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
}

extension UserDefaults {
  func read<T: Decodable>(_ key: String, fallback: T) -> T {
    guard let data = data(forKey: key) else { return fallback }
    return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
  }

  func write<T: Encodable>(_ value: T, key: String) throws {
    set(try JSONEncoder().encode(value), forKey: key)
  }
}

@MainActor @Observable
final class Updates {
  nonisolated static let title = "软件更新"
  static let checkTitle = "检查更新…"
  private static let pendingKey = "updatePending", blockedKey = "updateBlocked"
  private static let logKey = "updateLog", resultKey = "updateResult"
  let defaults: UserDefaults
  var current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
  var automatic: Bool {
    didSet {
      defaults.set(automatic, forKey: "automaticUpdates")
      if automatic {
        tick()
      } else {
        autoInstall = false
        rearm()
      }
    }
  }
  var autoInstall: Bool {
    didSet {
      defaults.set(autoInstall, forKey: "installWhenIdle")
      guard autoInstall != oldValue else { return }
      if autoInstall {
        if !automatic { automatic = true }
        if !busy {
          if pending != nil {
            tick()
          } else if release != nil {
            download(silent: true)
          } else {
            check(silent: true)
          }
        }
      } else if observing {
        rearm()
      } else if background {
        task?.cancel()
        if let pending, pending.source == .automatic, activeID != pending.id { dropPending() }
      } else if pending?.source == .automatic {
        dropPending("已关闭自动安装，取消等待中的更新。")
      }
    }
  }
  var last: Date?
  var lastResult: String?
  let notes = ReleaseNotes()
  var release: Release?
  var availableStatus: String { release.map { "发现正式版 " + $0.version } ?? "" }
  var status = ""
  var progress: Double?
  var task: Task<Void, Never>?
  var background = false
  var busy: Bool { task != nil }
  var canRestart: @MainActor (Bool) -> Bool = { _ in false }
  var restartButtonVisible = false
  private var activeID: UUID?
  private(set) var waiting = false
  var announce: @MainActor (Bool) -> Void = { _ in }
  var upgraded: @MainActor (String) -> Void = { _ in }
  private(set) var pending: PendingInstall?
  private(set) var blocked: String?
  private(set) var events: [UpdateEvent] = []

  // Tests and previews replace the clock, the location and the transport.
  var now: @MainActor () -> Date = { Date() }
  var appURL: @MainActor () -> URL = { Bundle.main.bundleURL }
  var idlePoll: Duration = .seconds(1)
  var wakeDelay: Duration = .seconds(3)
  var confirmationDelay: Duration = .seconds(8)
  var allowsRequests = Preferences.testSuite == nil
  var fetchLatest: @MainActor (String, RateLimit?) async throws -> Release = {
    try await Transfer.latest(current: $0, blockedDownload: $1)
  }
  var fetchChecksum: @MainActor (Release) async throws -> Data = { try await $0.checksum() }
  var stage: @MainActor (Release, Installer, @escaping UpdateProgress) async throws -> Void = {
    release, installer, progress in
    try await release.prepare(installer, progress: progress)
  }
  var revalidate: @MainActor (Installer, String) async throws -> Void = { installer, version in
    try await Task.detached { try installer.validate(installer.staged, version: version) }.value
  }
  var verifyImage: @MainActor (Release, URL, Data) async throws -> Void = { release, image, sum in
    try await Task.detached { try release.verify(image, checksum: sum) }.value
  }
  var discardStaging: @MainActor (Installer) async -> Void = { installer in
    await Task.detached { installer.discard() }.value
  }
  var handoff: @MainActor (Installer, String) throws -> pid_t = { try $0.handoff(version: $1) }
  var terminate: @MainActor () -> Void = { NSApp.terminate(nil) }

  private var schedule: UpdateSchedule { UpdateSchedule(defaults: defaults) }
  private var started = false
  private var quitting = false
  private var resumeWhenIdle = false
  private var timer: Task<Void, Never>?

  init(defaults: UserDefaults = Preferences.current) {
    self.defaults = defaults
    automatic = defaults.object(forKey: "automaticUpdates") as? Bool ?? true
    autoInstall = defaults.bool(forKey: "installWhenIdle")
    last = defaults.object(forKey: "updateCheck") as? Date
    lastResult = defaults.string(forKey: Updates.resultKey)
    pending = defaults.read(Self.pendingKey, fallback: nil)
    blocked = defaults.string(forKey: Self.blockedKey)
    events = Array((defaults.read(Self.logKey, fallback: [UpdateEvent]())).prefix(5))
  }

  var lastSummary: String {
    [last.map(UpdateStamp.text) ?? "尚未检查", lastResult].compactMap { $0 }.joined(separator: " · ")
  }

  // When the updater next acts, or what it is waiting for.
  var plan: String {
    if waiting, let release { return "等待空闲后安装 " + release.version }
    let moment = now()
    if let limit = schedule.limit(.latest, now: moment) {
      return "GitHub 限制请求，" + UpdateStamp.text(limit.until) + " 后重试"
    }
    if let pending {
      if busy { return "正在恢复安装 " + pending.version }
      if let retry = schedule.pendingRetry, retry > moment {
        return UpdateStamp.text(retry) + " 重试安装 " + pending.version
      }
      return "即将继续安装 " + pending.version
    }
    guard automatic else { return "已关闭自动检查" }
    guard let next = schedule.next else { return "即将检查" }
    return UpdateStamp.text(next) + (schedule.failures > 0 ? " 自动重试" : "")
  }

  // Launch: adopt the schedule, catch up on anything due, then wake with the machine.
  func start() {
    guard !started else { return }
    started = true
    schedule.migrate(now: now())
    if pending == nil { schedule.retryNow(now: now()) }
    let center = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
      center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
        // Give the network a moment to reconnect after sleep.
        Task { @MainActor in
          try? await Task.sleep(for: self?.wakeDelay ?? .seconds(3))
          self?.woke()
        }
      }
    }
    tick()
    rearm()
  }

  func woke() {
    guard !quitting, automatic || pending != nil else { return }
    if pending == nil, schedule.limit(.latest, now: now()) == nil { schedule.retryNow(now: now()) }
    tick()
    rearm()
  }

  // One sleeping timer at a time, always aimed at the next moment the updater is due.
  func rearm() {
    timer?.cancel()
    timer = nil
    guard started, !busy, !quitting else { return }
    let moment = now()
    let latest = schedule.limit(.latest, now: moment)?.until ?? moment
    let target: Date
    if observing {
      target = moment.addingTimeInterval(1)
    } else if let pending {
      guard resumable(pending) || !isNewer(pending.version) else { return }
      target = !isNewer(pending.version) ? moment : max(
        latest, schedule.pendingRetry ?? moment, schedule.limit(.downloads, now: moment)?.until ?? moment)
    } else if automatic {
      target = max(latest, schedule.next ?? moment)
    } else {
      return
    }
    let delay = max(target.timeIntervalSince(moment), 1)
    timer = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled else { return }
      self?.tick()
    }
  }

  private var observing: Bool {
    guard let record = pending, record.version == current, let pid = record.helper, pid > 1
    else { return false }
    return kill(pid, 0) == 0
  }

  func tick() {
    guard !busy, !quitting, allowsRequests else { return }
    let moment = now()
    if let record = pending, !isNewer(record.version) {
      if observing { rearm(); return }
      // The handoff finished: the running version confirms it once.
      resume()
      return
    }
    if let record = pending {
      guard resumable(record) else {
        if record.source == .automatic {
          dropPending("已关闭自动安装，取消等待中的更新。")
        }
        return
      }
      // A request for a package that failed verification is dropped, not left to poll.
      if blocked == record.tag {
        dropPending()
        return
      }
      if let limit = [schedule.limit(.latest, now: moment), schedule.limit(.downloads, now: moment)]
        .compactMap({ $0 }).max(by: { $0.until < $1.until }) {
        status = limitMessage(limit)
      } else if (schedule.pendingRetry ?? .distantPast) <= moment {
        resume()
        return
      }
    } else if automatic, schedule.due(now: moment) {
      check(silent: true)
      return
    }
    rearm()
  }

  private func finishTask() {
    if resumeWhenIdle {
      quitting = false
      resumeWhenIdle = false
    }
    task = nil
    background = false
    rearm()
  }

  func check(silent: Bool = false) {
    let liveProbe = CommandLine.arguments.contains("--smoke-test")
      && CommandLine.arguments.contains("--check-public-update")
    guard !quitting, !busy, !observing, allowsRequests || liveProbe, mayRequest(.latest) else { return }
    // A manual check replaces an automatic one only when that was already due.
    // Otherwise the automatic schedule keeps its own time.
    let start = now()
    let standsIn = schedule.due(now: start)
    if silent || standsIn { schedule.started(now: start) }
    background = silent
    last = start
    defaults.set(last, forKey: "updateCheck")
    status = "正在检查更新…"
    task = Task {
      defer { finishTask() }
      do {
        let result = try await fetchLatest(current, schedule.limit(.downloads, now: now()))
        try Task.checkCancellation()
        if pending == nil { schedule.recovered() }
        try await accept(result, source: silent ? .automatic : .manual)
      } catch {
        fail(error, checking: true, automatic: silent || standsIn, source: silent ? .automatic : .manual)
      }
    }
  }

  // Quitting keeps a verified copy and its request for the next launch.
  func suspend() {
    resumeWhenIdle = false
    quitting = true
    timer?.cancel()
    timer = nil
  }

  func resumeAfterCancelledQuit() {
    // Keep the verified package while a cancelled update is still settling.
    if busy {
      resumeWhenIdle = true
    } else {
      quitting = false
      rearm()
    }
  }

  // The finishing process restored this version: never repeat that package automatically.
  func failedLaunch(arguments: [String] = CommandLine.arguments) {
    if let index = arguments.firstIndex(of: "--update-failed"),
      let version = arguments.dropFirst(index + 1).first, (try? Release.numbers(version)) != nil {
      block("v" + version)
    } else if let record = pending {
      block(record.tag)
    }
    if let record = pending {
      // Cleared before the switch below, so that only one note is written.
      save(nil)
      Task { await discardStaging(Installer(app: appURL(), id: record.id)) }
    }
    autoInstall = false
    status = "更新未成功，已恢复旧版并关闭自动安装。请重新检查更新。"
    log(nil, "更新", "未成功，已恢复旧版")
  }

  func download(silent: Bool = false) {
    guard !quitting, !busy, !observing, let release, allowsRequests, mayRequest(.downloads) else { return }
    // Only a deliberate retry repeats a package that failed verification.
    if silent, blocked == release.tag_name { return }
    if !silent {
      blocked = nil
      defaults.removeObject(forKey: Self.blockedKey)
    }
    install(release, source: silent ? .automatic : .manual)
  }

  func deferUpdate() {
    guard !observing else { return }
    release = nil
    status = "已推迟更新"
    announce(false)
    if let pending {
      log(.manual, "安装", "已推迟 " + pending.version)
      dropPending()
    }
  }

  private func limitMessage(_ limit: RateLimit) -> String {
    "GitHub 暂时限制请求，请在 " + limit.until.formatted() + " 后重试。"
  }

  private func mayRequest(_ endpoint: UpdateEndpoint) -> Bool {
    guard let limit = schedule.limit(endpoint, now: now()) else { return true }
    status = limitMessage(limit)
    return false
  }

  private func isNewer(_ version: String) -> Bool {
    (try? Release.numbers(current).lexicographicallyPrecedes(Release.numbers(version))) == true
  }

  private func resumable(_ record: PendingInstall) -> Bool {
    record.source == .manual || (automatic && autoInstall)
  }

  private func resume() {
    guard let record = pending else { return }
    activeID = record.id
    background = record.source == .automatic
    task = Task {
      defer { finishTask() }
      defer { activeID = nil }
      await restore(record)
    }
  }

  private func accept(_ result: Release, source: UpdateSource) async throws {
    if try !result.newer(than: current) {
      release = nil
      status = "已是最新版本"
      log(source, "检查", "已是最新版本")
    } else {
      _ = try result.asset()
      _ = try result.asset(".sha256")
      release = result
      status = availableStatus
      log(source, "检查", availableStatus)
    }
    lastResult = status
    defaults.set(lastResult, forKey: Self.resultKey)
    announce(release != nil)
    guard let release, autoInstall, blocked != release.tag_name else {
      if let release, autoInstall, blocked == release.tag_name {
        status = "上次安装未通过验证，已停止自动重试。可手动更新。"
        log(source, "检查", release.version + " 上次安装失败，等待手动重试")
      }
      return
    }
    if pending == nil, mayRequest(.downloads) { await begin(release, source: .automatic) }
  }

  // A manual or automatic install started on its own owns its task.
  private func install(_ release: Release, source: UpdateSource) {
    background = source == .automatic
    task = Task {
      defer { finishTask() }
      await begin(release, source: source)
    }
  }

  // Runs inside whichever task asked for the install, so the updater stays busy throughout.
  private func begin(_ release: Release, source: UpdateSource) async {
    let record = PendingInstall(id: UUID(), tag: release.tag_name, source: source)
    activeID = record.id
    background = source == .automatic
    let previous = pending
    save(record)
    if let previous, previous.id != record.id {
      await discardStaging(Installer(app: appURL(), id: previous.id))
    }
    await run(release, record: record, staged: false)
  }

  private func restore(_ record: PendingInstall) async {
    guard pending?.id == record.id else { return }
    let installer = Installer(app: appURL(), id: record.id)
    guard isNewer(record.version) else {
      // Already running this version or newer: never swap backwards.
      complete(record, installer: installer)
      return
    }
    guard resumable(record), blocked != record.tag else {
      await discard(record, installer)
      return
    }
    do {
      try validateOwner(record)
      if let limit = schedule.limit(.latest, now: now()) ?? schedule.limit(.downloads, now: now()) { throw limit }
      // The published release, its source, the package hash and the signature are read again.
      let result = try await fetchLatest(current, nil)
      try validateOwner(record)
      let stillPublished = try result.newer(than: current)
      if result.tag_name != record.tag || !stillPublished {
        await discard(record, installer)
        try Task.checkCancellation()
        schedule.recovered()
        try await accept(result, source: .automatic)
        return
      }
      _ = try result.asset()
      _ = try result.asset(".sha256")
      release = result
      status = availableStatus
      announce(true)
      let sum = try await fetchChecksum(result)
      try validateOwner(record)
      var ready = false
      if (try? await verifyImage(result, installer.package, sum)) != nil {
        try validateOwner(record)
        ready = (try? await revalidate(installer, result.version)) != nil
      }
      try validateOwner(record)
      if !ready { await discardStaging(installer) }
      await run(result, record: record, staged: ready)
    } catch {
      await settle(error, installer: installer, record: record, staged: false, restoring: true)
    }
  }

  // Downloads and stages unless `staged`, then waits for an idle moment and hands off.
  private func run(_ release: Release, record: PendingInstall, staged: Bool) async {
    let installer = Installer(app: appURL(), id: record.id)
    background = record.source == .automatic
    var ready = staged
    activeID = installer.id
    defer {
      activeID = nil
      waiting = false
      progress = nil
    }
    do {
      try validateOwner(record)
      if !staged {
        progress = 0
        status = "正在下载…"
        try validateOwner(record)
        try await stage(release, installer) { [weak self] value in
          Task { @MainActor in
            guard let self, self.activeID == installer.id, let old = self.progress else { return }
            self.progress = max(old, value)
            if value >= 1 { self.status = "正在验证安装包…" }
          }
        }
        try validateOwner(record)
      }
      progress = nil
      ready = true
      waiting = true
      status = background
        ? "已验证。请保存工作，关闭钉图、设置和其他 Flit 面板，空闲后将自动重启 Flit。"
        : "已验证。完成编辑、截图和保存后，关闭钉图和其他面板，返回软件更新即可重启 Flit。"
      log(record.source, "安装", (staged ? "已重新验证，继续等待 " : "已验证，等待空闲 ") + release.version)
      while true {
        try validateOwner(record)
        if canRestart(background) {
          // Revalidate after a potentially long wait, then check UI state without yielding.
          try await revalidate(installer, release.version)
          try validateOwner(record)
          if canRestart(background) && (!background || (automatic && autoInstall)) { break }
        }
        try await Task.sleep(for: idlePoll)
      }
      let helper = try handoff(installer, release.version)
      save(PendingInstall(id: record.id, tag: record.tag, source: record.source, helper: helper))
      schedule.recovered()
      task = nil
      terminate()
    } catch {
      progress = nil
      waiting = false
      await settle(error, installer: installer, record: record, staged: ready)
    }
  }

  private enum Kind {
    case cancelled, transient, integrity(UpdateFailure), stopped(UpdateFailure)
  }

  private func kind(of error: Error) -> Kind {
    if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
      return .cancelled
    }
    if let failure = error as? UpdateFailure {
      switch failure {
      case .checksum, .invalid: return .integrity(failure)
      case .install, .path: return .stopped(failure)
      default: return .transient
      }
    }
    return .transient
  }

  private static func message(_ error: Error) -> String {
    (error as? UpdateFailure)?.rawValue ?? UpdateFailure.connection.rawValue
  }

  // The same failure without its final stop, ready for a retry suffix.
  private static func reason(_ error: Error) -> String {
    let text = message(error)
    return text.hasSuffix("。") ? String(text.dropLast()) : text
  }

  private func fail(
    _ error: Error, checking: Bool, automatic: Bool, source: UpdateSource
  ) {
    if let limit = error as? RateLimit {
      schedule.record(limit, checking: checking, now: now())
      lastResult = "GitHub 限制请求"
      defaults.set(lastResult, forKey: Self.resultKey)
      _ = mayRequest(limit.endpoint)
      log(source, "检查", "GitHub 限制请求")
      return
    }
    switch kind(of: error) {
    case .cancelled:
      status = "已取消"
    case .integrity(let failure), .stopped(let failure):
      status = failure.rawValue
      log(source, "检查", failure.rawValue)
    case .transient:
      let message = Self.message(error)
      lastResult = message
      defaults.set(lastResult, forKey: Self.resultKey)
      if automatic {
        let delay = schedule.failed(pending: false, now: now())
        status = Self.reason(error) + "，" + UpdateStamp.wait(delay) + "后自动重试。"
        log(source, "检查", Self.reason(error) + "，" + UpdateStamp.wait(delay) + "后重试")
      } else {
        status = message
        log(source, "检查", message)
      }
    }
  }

  private func settle(
    _ error: Error, installer: Installer, record: PendingInstall, staged: Bool,
    restoring: Bool = false
  ) async {
    guard pending?.id == record.id else { return }
    if !Task.isCancelled, let limit = error as? RateLimit {
      schedule.record(limit, checking: false, now: now())
      defaults.set(max(schedule.pendingRetry ?? .distantPast, limit.until), forKey: "updatePendingRetry")
      _ = mayRequest(limit.endpoint)
      log(record.source, "安装", "GitHub 限制请求，等待至 " + UpdateStamp.text(limit.until))
      return
    }
    switch kind(of: error) {
    case .cancelled where quitting && (staged || restoring):
      // Quitting keeps the verified copy and its request; the next launch verifies them again.
      return
    case .cancelled:
      await discard(record, installer)
      status = "已取消"
      log(record.source, "安装", "已取消")
    case .integrity(let failure):
      await discard(record, installer)
      block(record.tag)
      status = failure.rawValue
      log(record.source, "安装", failure.rawValue)
    case .stopped(let failure):
      await discard(record, installer)
      status = failure.rawValue
      log(record.source, "安装", failure.rawValue)
    case .transient:
      if !staged && !restoring { await discardStaging(installer) }
      let delay = schedule.failed(pending: true, now: now())
      status = Self.reason(error) + "，" + UpdateStamp.wait(delay) + "后重试安装 " + record.version + "。"
      log(record.source, "安装", Self.reason(error) + "，" + UpdateStamp.wait(delay) + "后重试")
    }
  }

  // The running version is the one that was handed off: confirm it once, without a dialog.
  private func complete(_ record: PendingInstall, installer: Installer) {
    let updated = record.version == current
    guard !observing else { return }
    Task { await discardStaging(installer) }
    save(nil)
    schedule.recovered()
    if updated {
      schedule.started(now: now())
      log(nil, "更新", "已更新到 " + current)
      Task {
        try? await Task.sleep(for: confirmationDelay)
        upgraded(current)
      }
    }
  }

  private func dropPending(_ note: String? = nil) {
    guard let record = pending else { return }
    if activeID == record.id { task?.cancel() }
    save(nil)
    let installer = Installer(app: appURL(), id: record.id)
    Task { await discardStaging(installer) }
    if let note { status = note }
    rearm()
  }

  private func validateOwner(_ record: PendingInstall) throws {
    try Task.checkCancellation()
    guard activeID == record.id, pending?.id == record.id, resumable(record)
    else { throw CancellationError() }
  }

  private func discard(_ record: PendingInstall, _ installer: Installer, _ note: String? = nil) async
  {
    if pending == record { save(nil) }
    await discardStaging(installer)
    if let note { status = note }
  }

  private func save(_ record: PendingInstall?) {
    pending = record
    if let record {
      try? defaults.write(record, key: Self.pendingKey)
    } else {
      defaults.removeObject(forKey: Self.pendingKey)
    }
  }

  private func block(_ tag: String) {
    blocked = tag
    defaults.set(tag, forKey: Self.blockedKey)
  }

  private func log(_ source: UpdateSource?, _ action: String, _ result: String) {
    events.insert(
      UpdateEvent(id: UUID(), date: now(), label: (source?.title ?? "") + action, result: result),
      at: 0)
    events = Array(events.prefix(5))
    try? defaults.write(events, key: Self.logKey)
  }
}

struct UpdateSettings: View {
  @Bindable var model: Updates
  let notesHeight: CGFloat
  let notesResized: () -> Void
  let check: () -> Void

  var body: some View {
    Toggle("每 4 小时自动检查更新", isOn: $model.automatic)
    Toggle(isOn: $model.autoInstall) {
      Text("自动下载并在空闲时安装")
      Text("同时开启定时检查。关闭设置和其他面板并完成保存后，仅重启 Flit。")
    }
    .disabled(model.busy && !model.autoInstall)
    LabeledContent("最近检查", value: model.lastSummary)
    LabeledContent("下次检查", value: model.plan)
    HStack {
      Button(Updates.checkTitle, action: check).disabled(model.busy)
      if model.busy {
        if let value = model.progress {
          ProgressView(value: value).frame(width: 80)
        } else {
          ProgressView().controlSize(.small)
        }
        Button("取消") { model.task?.cancel() }
      }
      Spacer()
      Text(model.status).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        .fixedSize(horizontal: false, vertical: true)
    }
    if let release = model.release {
      ReleaseNotesView(notes: model.notes, tag: release.tag_name, height: notesHeight)
        .id(release.tag_name)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in notesResized() }
      HStack {
        Button("更新并重启") { model.download() }.buttonStyle(.borderedProminent)
        Button("稍后") { model.deferUpdate() }
        if model.status != model.availableStatus {
          Spacer()
          Text("正式版 " + release.version).foregroundStyle(.secondary)
        }
      }
      .disabled(model.busy)
      .onGeometryChange(for: Bool.self) { proxy in
        guard let viewport = proxy.bounds(of: .scrollView) else { return false }
        return viewport.contains(CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2))
      } action: { model.restartButtonVisible = $0 }
      .onDisappear { model.restartButtonVisible = false }
    }
    if !model.events.isEmpty {
      VStack(alignment: .leading, spacing: 3) {
        Text("更新记录").font(.caption.weight(.semibold))
        ForEach(model.events) { event in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(UpdateStamp.text(event.date)).monospacedDigit()
            Text(event.label)
            Text(event.result).lineLimit(2)
          }
        }
      }
      .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }
  }
}
