import SwiftUI

@MainActor @Observable
final class Updates {
  nonisolated static let title = "软件更新"
  static let checkTitle = "检查更新…"
  let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
  var automatic = Preferences.current.object(forKey: "automaticUpdates") as? Bool ?? true {
    didSet {
      Preferences.current.set(automatic, forKey: "automaticUpdates")
      if automatic { tick() } else if background { task?.cancel() }
    }
  }
  var last = Preferences.current.object(forKey: "updateCheck") as? Date
  var release: Release?
  var status = ""
  var progress: Double?
  var task: Task<Void, Never>?
  var background = false
  var busy: Bool { task != nil }
  var canRestart: () -> Bool = { false }
  var announce: (Bool) -> Void = { _ in }

  func tick() {
    guard automatic, !busy,
      last.map({ Date().timeIntervalSince($0) >= 86400 }) ?? true
    else { return }
    check(silent: true)
  }

  func check(silent: Bool = false) {
    let liveProbe = CommandLine.arguments.contains("--smoke-test")
      && CommandLine.arguments.contains("--check-public-update")
    guard !busy, Preferences.testSuite == nil || liveProbe else { return }
    guard mayRequest() else { return }
    background = silent
    last = Date()
    Preferences.current.set(last, forKey: "updateCheck")
    status = "正在检查更新…"
    task = Task {
      defer {
        task = nil
        background = false
      }
      do {
        let result = try await Transfer.latest()
        try Task.checkCancellation()
        if try result.newer(than: current) {
          _ = try result.asset()
          _ = try result.asset(".sha256")
          release = result
          status = "发现正式版 " + result.version
        } else {
          release = nil
          status = "已是最新版本"
        }
        announce(release != nil)
      } catch { fail(error) }
    }
  }

  private func mayRequest() -> Bool {
    guard let until = Preferences.current.object(forKey: "updateRetryAfter") as? Date,
      until > Date()
    else { return true }
    status = "GitHub 暂时限制请求，请在 " + until.formatted() + " 后重试。"
    return false
  }

  private func fail(_ error: Error) {
    if let limit = error as? RateLimit {
      Preferences.current.set(limit.until, forKey: "updateRetryAfter")
      _ = mayRequest()
      return
    }
    status = Task.isCancelled ? "已取消" : (error as? UpdateFailure ?? .network).rawValue
  }

  func download() {
    guard !busy, let release, Preferences.testSuite == nil, mayRequest() else { return }
    progress = 0
    status = "正在下载…"
    let installer = Installer(app: Bundle.main.bundleURL, id: UUID())
    task = Task {
      defer {
        task = nil
        progress = nil
      }
      do {
        try await release.prepare(installer) { [weak self] value in
          Task { @MainActor in
            guard let self, let old = self.progress else { return }
            self.progress = max(old, value)
            if value >= 1 { self.status = "正在验证安装包…" }
          }
        }
        var handedOff = false
        defer { if !handedOff { Task.detached { installer.cleanup() } } }
        try Task.checkCancellation()
        progress = nil
        guard canRestart() else {
          status = "请完成编辑、截图及保存操作，关闭其他 Flit 面板后重试。"
          return
        }
        let alert = NSAlert()
        alert.messageText = "安装 Flit " + release.version + " 并重新启动？"
        alert.informativeText = "已验证安装包。请确认工作已保存，Flit 将在原位置更新。"
        alert.addButton(withTitle: "安装并重启")
        alert.addButton(withTitle: "稍后")
        guard alert.runModal() == .alertFirstButtonReturn, canRestart(), !Task.isCancelled else {
          status = "已推迟安装"
          return
        }
        do { try installer.handoff(version: release.version) } catch { throw UpdateFailure.install }
        handedOff = true
        task = nil
        NSApp.terminate(nil)
      } catch { fail(error) }
    }
  }
}

extension Release {
  func prepare(_ installer: Installer, progress: @escaping UpdateProgress) async throws {
    let sum = try await asset(".sha256").download()
    defer { try? FileManager.default.removeItem(at: sum) }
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

  var body: some View {
    Form {
      Section {
        LabeledContent("当前版本", value: "Flit " + model.current)
        Toggle("每天自动检查更新", isOn: $model.automatic)
        LabeledContent("最近检查", value: model.last?.formatted() ?? "尚未检查")
        HStack {
          Button(Updates.checkTitle) { model.check() }.disabled(model.busy)
          if model.busy {
            ProgressView().controlSize(.small)
            Button("取消") { model.task?.cancel() }
          }
          Spacer()
          Text(model.status).foregroundStyle(.secondary)
        }
        if let value = model.progress { ProgressView(value: value) }
      }
      if let release = model.release {
        Section("正式版 " + release.version) {
          Text(verbatim: release.body ?? "此版本未提供更新说明。").textSelection(.enabled)
          HStack {
            Button("下载更新") { model.download() }.buttonStyle(.borderedProminent)
            Button("稍后") {
              model.release = nil
              model.status = "已推迟更新"
              model.announce(false)
            }
          }.disabled(model.busy)
        }
      }
    }.formStyle(.grouped)
  }
}
