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
  var authorized = Preferences.current.bool(forKey: "updateKeySaved")
  var release: Release?
  var status = ""
  var progress: Double?
  var task: Task<Void, Never>?
  var background = false
  var savingKey = false
  var busy: Bool { task != nil }
  var canRestart: () -> Bool = { false }
  var announce: (Bool) -> Void = { _ in }

  func tick() {
    guard automatic, authorized, !busy,
      last.map({ Date().timeIntervalSince($0) >= 86400 }) ?? true
    else { return }
    check(silent: true)
  }

  func check(silent: Bool = false) {
    guard !busy, Preferences.testSuite == nil else { return }
    guard authorized else {
      status = "请先在下方保存只读令牌。"
      return
    }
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
        let result = try await Transfer.latest(token: UpdateKey.readAsync(silent: silent))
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

  func key(_ value: String?) {
    guard !busy, Preferences.testSuite == nil else { return }
    savingKey = true
    task = Task {
      defer { savingKey = false }
      do {
        try await Task.detached { try UpdateKey.store(value) }.value
        authorized = value != nil
        Preferences.current.set(authorized, forKey: "updateKeySaved")
        release = nil
        announce(false)
        status = "已移除本机凭据"
        task = nil
        if authorized && !Task.isCancelled { check() }
      } catch {
        fail(error)
        task = nil
      }
    }
  }

  private func fail(_ error: Error) {
    status = Task.isCancelled ? "已取消" : (error as? UpdateFailure ?? .network).rawValue
  }

  func download() {
    guard !busy, let release, Preferences.testSuite == nil else { return }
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

extension UpdateKey {
  static func readAsync(silent: Bool) async throws -> String {
    try await Task.detached { try read(silent: silent) }.value
  }
}

extension Release {
  func prepare(_ installer: Installer, progress: @escaping UpdateProgress) async throws {
    let token = try await UpdateKey.readAsync(silent: false)
    let sum = try await asset(".sha256").download(token: token)
    defer { try? FileManager.default.removeItem(at: sum) }
    let file = try await asset().download(token: token, progress: progress)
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
  @State private var key = ""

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
            if !model.savingKey { Button("取消") { model.task?.cancel() } }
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
      Section("私有仓库授权") {
        Text("在 GitHub 创建细粒度令牌，仅选择 yhen822-bit/FlitApp 仓库，将 Contents 设为只读。令牌保存在本机钥匙串，到期后请更换。")
        Link(
          "在 GitHub 创建令牌",
          destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
        SecureField("细粒度令牌", text: $key)
        HStack {
          Button(model.authorized ? "更换并检查" : "保存并检查") {
            model.key(key.trimmingCharacters(in: .whitespacesAndNewlines))
            key = ""
          }.disabled(key.isEmpty)
          if model.authorized {
            Button("移除本机凭据") {
              model.key(nil)
              key = ""
            }
          }
        }.disabled(model.busy)
      }
    }.formStyle(.grouped).onDisappear { key = "" }
  }
}
