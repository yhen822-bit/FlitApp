import SwiftUI

struct UpdateSchedule {
  let defaults: UserDefaults

  func limit(_ endpoint: UpdateEndpoint, now: Date = Date()) -> RateLimit? {
    guard let until = defaults.object(forKey: endpoint.key) as? Date, until > now else { return nil }
    return RateLimit(endpoint: endpoint, until: until)
  }

  func due(now: Date = Date()) -> Bool {
    // Legacy updateCheck includes REST failures. Start the public schedule independently.
    let next = defaults.object(forKey: "publicUpdateNext") as? Date ?? .distantPast
    return next <= now && limit(.latest, now: now) == nil
  }

  func started(now: Date = Date()) {
    defaults.set(now.addingTimeInterval(86400), forKey: "publicUpdateNext")
  }

  func record(_ limit: RateLimit, checking: Bool, now: Date = Date()) {
    defaults.set(limit.until, forKey: limit.endpoint.key)
    if checking {
      defaults.set(max(limit.until, now.addingTimeInterval(3600)), forKey: "publicUpdateNext")
    }
  }
}

@MainActor @Observable
final class Updates {
  nonisolated static let title = "软件更新"
  static let checkTitle = "检查更新…"
  let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
  var automatic = Preferences.current.object(forKey: "automaticUpdates") as? Bool ?? true {
    didSet {
      Preferences.current.set(automatic, forKey: "automaticUpdates")
      if automatic {
        tick()
      } else {
        autoInstall = false
      }
    }
  }
  var autoInstall = Preferences.current.bool(forKey: "installWhenIdle") {
    didSet {
      Preferences.current.set(autoInstall, forKey: "installWhenIdle")
      if autoInstall {
        if !automatic { automatic = true }
        if !busy {
          if release != nil { download(silent: true) } else { check(silent: true) }
        }
      } else if background {
        task?.cancel()
      }
    }
  }
  var last = Preferences.current.object(forKey: "updateCheck") as? Date
  let notes = ReleaseNotes()
  var release: Release?
  var availableStatus: String { release.map { "发现正式版 " + $0.version } ?? "" }
  var status = ""
  var progress: Double?
  var task: Task<Void, Never>?
  var background = false
  var busy: Bool { task != nil }
  var canRestart: (Bool) -> Bool = { _ in false }
  var restartButtonVisible = false
  private var activeID: UUID?
  private(set) var waiting = false
  var announce: (Bool) -> Void = { _ in }

  private var schedule: UpdateSchedule { UpdateSchedule(defaults: Preferences.current) }

  func tick() {
    guard automatic, !busy,
      schedule.due()
    else { return }
    check(silent: true)
  }

  func check(silent: Bool = false) {
    let liveProbe = CommandLine.arguments.contains("--smoke-test")
      && CommandLine.arguments.contains("--check-public-update")
    guard !busy, Preferences.testSuite == nil || liveProbe else { return }
    guard mayRequest(.latest) else { return }
    background = silent
    schedule.started()
    last = Date()
    Preferences.current.set(last, forKey: "updateCheck")
    status = "正在检查更新…"
    task = Task {
      defer {
        task = nil
        background = false
      }
      do {
        let result = try await Transfer.latest(current: current, blockedDownload: schedule.limit(.downloads))
        try Task.checkCancellation()
        if try result.newer(than: current) {
          _ = try result.asset()
          _ = try result.asset(".sha256")
          release = result
          status = availableStatus
        } else {
          release = nil
          status = "已是最新版本"
        }
        announce(release != nil)
        if silent, autoInstall, let release, mayRequest(.downloads) {
          await install(release)
        }
      } catch { fail(error, checking: true) }
    }
  }

  private func mayRequest(_ endpoint: UpdateEndpoint) -> Bool {
    guard let limit = schedule.limit(endpoint) else { return true }
    status = "GitHub 暂时限制请求，请在 " + limit.until.formatted() + " 后重试。"
    return false
  }

  private func fail(_ error: Error, checking: Bool = false) {
    if let limit = error as? RateLimit {
      schedule.record(limit, checking: checking)
      _ = mayRequest(limit.endpoint)
      return
    }
    status = Task.isCancelled ? "已取消" : (error as? UpdateFailure ?? .network).rawValue
  }

  func download(silent: Bool = false) {
    guard !busy, let release, Preferences.testSuite == nil, mayRequest(.downloads) else { return }
    background = silent
    task = Task {
      defer {
        task = nil
        background = false
      }
      await install(release)
    }
  }

  private func install(_ release: Release) async {
    let installer = Installer(app: Bundle.main.bundleURL, id: UUID())
    activeID = installer.id
    progress = 0
    status = "正在下载…"
    defer {
      activeID = nil
      waiting = false
      progress = nil
    }
    do {
      try Task.checkCancellation()
      try await release.prepare(installer) { [weak self] value in
        Task { @MainActor in
          guard let self, self.activeID == installer.id, let old = self.progress else { return }
          self.progress = max(old, value)
          if value >= 1 { self.status = "正在验证安装包…" }
        }
      }
      progress = nil
      waiting = true
      status = background
        ? "已验证。请保存工作，关闭钉图、设置和其他 Flit 面板，空闲后将自动重启 Flit。"
        : "已验证。完成编辑、截图和保存后，关闭钉图和其他面板，返回软件更新即可重启 Flit。"
      while true {
        try Task.checkCancellation()
        if canRestart(background) {
          // Revalidate after a potentially long wait, then check UI state without yielding.
          try await Task.detached {
            try installer.validate(installer.staged, version: release.version)
          }.value
          try Task.checkCancellation()
          if canRestart(background) && (!background || (automatic && autoInstall)) { break }
        }
        try await Task.sleep(for: .seconds(1))
      }
      do { try installer.handoff(version: release.version) } catch { throw UpdateFailure.install }
      task = nil
      NSApp.terminate(nil)
    } catch {
      progress = nil
      waiting = false
      await Task.detached { installer.cleanup() }.value
      fail(error)
    }
  }
}

extension Release {
  func prepare(_ installer: Installer, progress: @escaping UpdateProgress) async throws {
    let sum = try await asset(".sha256").download()
    defer { try? FileManager.default.removeItem(at: sum) }
    try Task.checkCancellation()
    let file = try await asset().download(progress: progress)
    defer { try? FileManager.default.removeItem(at: file) }
    try Task.checkCancellation()
    try verify(file, checksum: Data(contentsOf: sum))
    try Task.checkCancellation()
    do { try installer.prepare(image: file, release: self) } catch let error as UpdateFailure {
      throw error
    } catch { throw UpdateFailure.install }
  }
}

struct UpdateSettings: View {
  @Bindable var model: Updates
  let notesHeight: CGFloat
  let notesResized: () -> Void
  let check: () -> Void

  var body: some View {
    Toggle("每天自动检查更新", isOn: $model.automatic)
    Toggle(isOn: $model.autoInstall) {
      Text("自动下载并在空闲时安装")
      Text("同时开启每日检查。关闭设置和其他面板并完成保存后，仅重启 Flit。")
    }
    .disabled(model.busy && !model.autoInstall)
    LabeledContent("最近检查", value: model.last?.formatted() ?? "尚未检查")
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
        Button("稍后") {
          model.release = nil
          model.status = "已推迟更新"
          model.announce(false)
        }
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
  }
}
