import AppKit
import Carbon.HIToolbox
import NaturalLanguage

// Only compare aggregate counts. A routed toolbar action is not an input
// to the source app. A pasteboard change alone cannot establish its origin.
struct ManualCopySession {
  let start: Int
  var accountedKeys: UInt32
  var consumed: Int?

  func mayHavePendingWrite(keys: UInt32, count: Int) -> Bool {
    let unaccounted = keys &- accountedKeys
    if unaccounted == 0 { return false }
    return unaccounted != 1 || consumed != count || count == start
  }
}

@MainActor @Observable final class SelectionHost: NSObject {
  static let liveSelection = Preferences.testSuite == nil ||
    (Preferences.inspectionID != nil && CommandLine.arguments.contains("--inspect-selection"))
  typealias Action = SelectionTools.Action
  typealias Grant = SelectionServicesWeb.Grant
  private let storage: Preferences
  private let capture: SelectionCaptureService
  private let web: SelectionServicesWeb
  let toolbar = SelectionToolbarController()
  private weak var app: AppState?
  private weak var launcher: Launcher?
  private var work: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private var original: SelectionSnapshot?
  private var input = ""
  /// The language shown with the translation cell; the request translates from it.
  private var language: String?
  private var manualCopy: ManualCopySession?
  private var offered = Set<String>()
  private var version = UUID()
  var visible: Bool { toolbar.session != nil }
  var preferences: SelectionPreferences {
    didSet {
      try? storage.write(preferences, key: "selectionPreferences")
      configure()
    }
  }

  @ObservationIgnored private lazy var triggers = SelectionTriggers(service: capture) {
    [weak self] snapshot, trigger in
    guard let self else { return }
    if let snapshot {
      self.present(snapshot)
    } else if trigger != .mouse, let failure = self.capture.unavailable {
      let message = failure.supportsManualCopy
        ? "此静态文本不支持读取选区。可在划词设置中开启兼容模式后重新唤醒，或用截图识别。"
        : "当前应用未提供可验证的选区。请重新选词或用截图识别。"
      self.show(failure.anchor, [], .error(message))
    }
  }

  init(
    storage: Preferences = Preferences(),
    capture: SelectionCaptureService = SelectionCaptureService(),
    web: SelectionServicesWeb = SelectionServicesWeb()
  ) {
    self.storage = storage
    self.capture = capture
    self.web = web
    preferences = storage.read("selectionPreferences", fallback: SelectionPreferences())
    super.init()
    capture.onInvalidated = { [weak self] in self?.clear() }
    triggers.canWake = { [weak self] in self?.canWake == true }
    triggers.willWake = { [weak self] in self?.clear() }
    toolbar.onDismiss = { [weak self] in self?.clear() }
    toolbar.receive = { [weak self] id, result in
      guard let self, self.toolbar.request?.id == id, let session = self.toolbar.session else {
        return
      }
      self.toolbar.request = nil
      switch result {
      case .success(let value): self.output(value, session)
      case .failure(let error):
        self.toolbar.update(.error(error.localizedDescription), session: session)
      }
    }
    configure()
  }

  func attach(_ app: AppState, launcher: Launcher? = nil) {
    self.app = app
    self.launcher = launcher
    app.shots.selectionHost = self
    app.links.selectionChanged = { [weak self] in self?.reconcile() }
    if !Self.liveSelection { return }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(cancel),
      name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
    configure()
  }

  private var canShow: Bool {
    preferences.enabled && app?.shots.capturing != true && app?.keys.recording == nil
  }

  private var canWake: Bool { canShow && launcher?.ownsInput != true }

  private func configure() {
    cancel()
    capture.excludedBundleIDs = preferences.excludedApps
    triggers.delayMilliseconds = preferences.delayMilliseconds
    triggers.compatibility = preferences.compatibilityMode
    web.networkEnabled = preferences.networkEnabled
    if app != nil && Self.liveSelection {
      app?.keys.setSelectionEnabled(preferences.enabled)
      triggers.configure(
        mouse: preferences.enabled && preferences.mouseSelection,
        doubleOption: preferences.enabled && preferences.doubleOption)
    }
  }

  private var items: [Quicklink] { app?.links.items ?? [] }
  private var candidates: [(Grant, String)] { app?.links.index.selectionLinks ?? [] }
  var linkOptions: [SelectionUIButton] {
    candidates.map { grant, template in
      return SelectionUIButton(
        id: grant.id, title: grant.name + " · " + grant.host + "\n" + template,
        symbol: "link")
    }
  }

  private func reconcile() {
    let valid = preferences.allowedLinks.intersection(linkOptions.map(\.id))
    if valid != preferences.allowedLinks { preferences.allowedLinks = valid }
  }

  private func button(_ action: Action) -> SelectionUIButton {
    let symbol: String =
      switch action {
      case .openURL, .lookupIP: "globe"
      case .qr: "qrcode"
      case .revealPath: "folder"
      case .calculate: "equal"
      case .utc, .localDate, .seconds, .milliseconds: "clock"
      case .rgb: "paintpalette"
      case .hex: "number"
      case .removeSpaces: "arrow.left.and.right"
      case .removeBlankLines: "arrow.up.and.down"
      case .fullWidth: "arrow.left.and.right.square"
      case .halfWidth: "arrow.right.to.line"
      case .camel: "textformat.abc"
      case .snake: "underline"
      case .kebab: "minus"
      case .prettyJSON: "curlybraces"
      case .compactJSON: "arrow.down.right.and.arrow.up.left"
      case .uppercase: "textformat.size.larger"
      case .lowercase: "textformat.size.smaller"
      case .capitalize: "textformat"
      case .urlEncode, .base64Encode, .unicodeEncode: "lock"
      case .urlDecode, .base64Decode, .unicodeDecode: "lock.open"
      case .mergeLines: "arrow.merge"
      case .cleanWhitespace: "eraser"
      case .convertUnits: "arrow.left.arrow.right.circle"

      }
    return .init(id: action.id, title: action.title, symbol: symbol)
  }

  var catalog: [SelectionUIButton] {
    [
      .init(id: "original", title: "复制原文", symbol: "doc.text"),
      .init(id: "translate", title: "本机翻译", symbol: "character.bubble"),
    ]
      + Action.allCases.map(button)
      + candidates.compactMap { grant, _ in
        guard preferences.allowedLinks.contains(grant.id) else {
          return nil
        }
        return SelectionUIButton(
          id: grant.id, title: "发送到 " + grant.name + " · " + grant.host, symbol: "link")
      }
  }

  private static let navigation = [
    kVK_Escape, kVK_LeftArrow, kVK_RightArrow,
    kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter,
  ]
  private static let prefix = "selection.key."
  private func navigation(_ active: Bool) {
    guard Self.liveSelection else { return }
    for code in Self.navigation {
      let key = Shortcut(code: UInt32(code), modifiers: 0, label: "")
      if !CarbonRegistry.shared.replace(Self.prefix + String(code), active ? key : nil),
        active, code != kVK_ANSI_KeypadEnter {
        // A partial keyboard route could deliver Return to the source editor.
        toolbar.dismiss()
        return
      }
    }
  }

  func route(_ name: String) -> Bool {
    if name == SelectionPreferences.shortcutName {
      if canWake { triggers.hotkey() }
      return true
    }
    guard name.hasPrefix(Self.prefix) else { return false }
    guard visible else { return false }
    if let code = UInt16(name.dropFirst(Self.prefix.count)) {
      manualCopy?.accountedKeys &+= 1
      _ = toolbar.handleKey(code)
    }
    return true
  }

  func stop() {
    triggers.stop()
    clear()
  }

  @objc func cancel() {
    triggers.cancel()
    clear()
  }

  private func clear() {
    version = UUID()
    work?.cancel()
    work = nil
    expiry?.cancel()
    expiry = nil
    if let session = manualCopy {
      manualCopy = nil
      let pending = session.mayHavePendingWrite(
        keys: triggers.keyDownCount(), count: Board.current.changeCount)
      app?.clipboard.pauseForSelection(false, pendingCopy: pending)
    }
    original = nil
    input = ""
    language = nil
    offered = []
    if visible {
      toolbar.dismiss()
      return
    }
    navigation(false)
    capture.invalidate()
  }

  func ocr(_ text: String, anchor: CGRect, fromCapture: Bool = false) {
    cancel()
    guard canShow, fromCapture || canWake else { return }
    analyze(text, anchor: anchor, readOnly: true, fromCapture: fromCapture)
  }

  func present(_ snapshot: SelectionSnapshot) {
    guard canWake else { return }
    original = snapshot
    if snapshot.needsManualCopy {
      guard preferences.compatibilityMode else {
        cancel()
        return
      }
      manualCopy = ManualCopySession(start: Board.current.changeCount, accountedKeys: triggers.keyDownCount())
      app?.clipboard.pauseForSelection(true)
      show(
        snapshot.anchor, [.init(id: "manual", title: "读取已复制文本", symbol: "doc.on.clipboard")],
        .error("请先按 ⌘C 自行复制，再点按右侧按钮读取。仅在本机处理。"))
    } else {
      analyze(snapshot.text, anchor: snapshot.anchor, readOnly: false)
    }
  }

  private func analyze(_ text: String, anchor: CGRect, readOnly: Bool, fromCapture: Bool = false) {
    guard !text.isEmpty, text.utf8.count <= SelectionTools.maxBytes else {
      cancel()
      return
    }
    input = text
    language = nil
    let token = version
    work = Task { [weak self] in
      guard let info = try? await SelectionTools.analyze(text), !Task.isCancelled,
        let self, self.version == token
      else { return }
      let offered = self.session(info, readOnly: readOnly)
      self.language = info.language
      // A customized order ranks the contextual actions; otherwise relevance does.
      var recommended = info.recommendations.map(\.id).filter { id in offered.contains { $0.id == id } }
      if !self.preferences.order.isEmpty {
        recommended.sort { lhs, rhs in
          (offered.firstIndex { $0.id == lhs } ?? 0) < (offered.firstIndex { $0.id == rhs } ?? 0)
        }
      }
      // A result is the output of a catalog action. When the user hid that action
      // its result is not shown either, so nothing can copy or replace with it.
      let answer = info.inlineResult.flatMap { value in
        info.resultAction.map { action in offered.contains { $0.id == action.id } ? value : nil } ?? value
      }
      var result: SelectionUIResult
      var capsule = Set<String>()
      if let value = answer ?? (readOnly ? text : nil) {
        result = .value(value, canReplace: self.editable(value))
      } else if let language = info.language, Self.family(language) != Self.family(self.preferences.targetLanguage),
        let translate = offered.first(where: { $0.id == "translate" })
      {
        // Foreign text leads with an on-device translation; it only runs on request.
        let names = [language, self.preferences.targetLanguage].map {
          Locale(identifier: "zh-Hans").localizedString(forIdentifier: $0) ?? $0
        }
        result = .hint(names.joined(separator: " → "), .action(translate.id))
        capsule.insert(translate.id)
      } else {
        result = .idle
      }
      self.show(
        anchor, offered, result, featured: recommended.filter { !capsule.contains($0) },
        editable: self.original?.isEditable == true, swatch: answer == nil ? nil : info.swatch,
        fromCapture: fromCapture)
    }
  }

  /// Traditional and Simplified Chinese share a family; a capsule would guess.
  private static func family(_ language: String) -> Substring {
    language.split(separator: "-").first ?? Substring(language)
  }

  /// Everything the bar may offer for this selection: the user's visible and
  /// ordered catalog, limited to actions that are authorized and can do something.
  private func session(_ info: SelectionTools.Analysis, readOnly: Bool) -> [SelectionUIButton] {
    let external = preferences.networkEnabled && !readOnly
    return preferences.ordered(catalog).filter { item in
      guard !preferences.hidden.contains(item.id) else { return false }
      if item.id.hasPrefix("link.") { return external }
      guard let action = Action(id: item.id) else { return true }
      switch action {
      case .openURL: return external && info.kind == .url
      case .lookupIP: return external && info.kind == .ip
      case .revealPath: return !readOnly && info.kind == .path
      case .qr: return true
      default: return info.applicable.contains(action)
      }
    }
  }

  private func show(
    _ anchor: CGRect, _ actions: [SelectionUIButton], _ result: SelectionUIResult,
    featured: [String] = [], editable: Bool = false, swatch: SelectionTools.Color? = nil,
    fromCapture: Bool = false
  ) {
    guard canShow, fromCapture || canWake else {
      cancel()
      return
    }
    let screen =
      NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }
      ?? NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
    guard let screen else {
      cancel()
      return
    }
    offered = Set(actions.map(\.id))
    let session = toolbar.show(
      anchor: anchor, visibleFrame: screen.visibleFrame,
      actions: actions, featured: featured, editable: editable, swatch: swatch, result: result
    ) { [weak self] in self?.run($0) }
    guard let session else {
      cancel()
      return
    }
    navigation(true)
    guard visible else { return }
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(30)) } catch { return }
      if self?.toolbar.session == session { self?.cancel() }
    }
  }

  private func editable(_ value: String) -> Bool {
    original?.isEditable == true && !value.isEmpty && value.utf16.count <= capture.maximumLength
  }

  private func output(_ value: String, _ session: UUID) {
    toolbar.update(.value(value, canReplace: editable(value)), session: session)
  }

  func run(_ command: SelectionUICommand) {
    guard let session = toolbar.session, let result = toolbar.state?.result else { return }
    if case .action(let id) = command, !offered.contains(id) { return }
    work?.cancel()
    toolbar.request = nil
    work = Task { [weak self] in
      guard let self, !Task.isCancelled else { return }
      if let snapshot = self.original, !(await self.capture.valid(snapshot)) {
        if !Task.isCancelled && self.toolbar.session == session { self.cancel() }
        return
      }
      guard !Task.isCancelled, self.toolbar.session == session else { return }
      do {
        switch command {
        case .copy:
          switch result {
          case .image(let png):
            Board.current.clearContents()
            guard Board.current.setData(png, forType: .png) else {
              throw SelectionServicesError.opening
            }
            Board.ownCount = Board.current.changeCount
          case .value(let value, _): Board.copy(value)
          default: return
          }
          self.cancel()
        case .replace:
          guard let original = self.original, case .value(let value, true) = result else { return }
          _ = await self.capture.replace(original, with: value)
        case .action(let id): try await self.perform(id, session)
        case .expand, .more: break
        }
      } catch {
        guard !Task.isCancelled else { return }
        let message =
          (error as? SelectionServicesError)?.localizedDescription
          ?? (error as? SelectionTools.Failure)?.localizedDescription ?? "无法处理选中文字"
        self.toolbar.update(.error(message), session: session)
      }
    }
  }

  private func perform(_ id: String, _ session: UUID) async throws {
    if id == "manual" {
      let board = Board.current
      let count = board.changeCount
      guard let start = manualCopy?.start, count > start, original?.needsManualCopy == true,
        app?.clipboard.canReadSelection(changeCount: count) == true,
        preferences.compatibilityMode, let anchor = original?.anchor,
        let items = board.pasteboardItems, !items.isEmpty, board.changeCount == count
      else { throw SelectionServicesError.empty }
      guard items.count == 1 else { throw SelectionServicesError.multipleItems }
      guard let text = Board.linkText(board, expected: count),
        text.utf16.count <= capture.maximumLength,
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw SelectionServicesError.empty
      }
      manualCopy?.consumed = count
      cancel()
      analyze(text, anchor: anchor, readOnly: true)
      return
    }
    if id == "original" {
      Board.copy(input)
      cancel()
      return
    }
    toolbar.update(.loading, session: session)
    if id == "translate" {
      // A known English word is translated as English: the recognizer would
      // take words such as "cache" or "thread" for another language.
      guard let language = language ?? NLLanguageRecognizer.dominantLanguage(for: input)?.rawValue
      else {
        throw SelectionServicesError.unsupported
      }
      toolbar.request = SelectionServicesTranslation(
        text: input, source: .init(identifier: language),
        target: .init(identifier: preferences.targetLanguage))
      return
    }
    if id.hasPrefix("link.") {
      web.grants = candidates.map { $0.0 }.filter { preferences.allowedLinks.contains($0.id) }
      guard let grant = web.grants.first(where: { $0.id == id }) else {
        throw SelectionServicesError.denied
      }
      try web.openQuicklink(grant, in: items, text: input)
      cancel()
      return
    }
    guard let action = Action.allCases.first(where: { $0.id == id }) else { return }
    let converted = try await SelectionTools.perform(action, on: input)
    guard !Task.isCancelled, toolbar.session == session else { return }
    switch converted {
    case .text(let text):
      output(text, session)
      return
    case .qrPNG(let png):
      toolbar.update(.image(png), session: session)
      return
    case .openURL(let url): try web.openAddress(url.absoluteString)
    case .ip(let address): try web.openAddress(address)
    case .revealPath(let path):
      try await SelectionServicesLocal.reveal(
        (path as NSString).expandingTildeInPath, userRequested: true)
    }
    cancel()
  }
}
