import Carbon.HIToolbox
import SwiftUI

private final class SearchPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  var handle: ((NSEvent) -> Bool)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, handle?(event) == true { return }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.modifierFlags.contains(.command), handle?(event) == true { return true }
    return super.performKeyEquivalent(with: event)
  }
}

@MainActor
final class Launcher: NSObject, NSWindowDelegate, NSTextFieldDelegate {
  let state: AppState
  let front = Frontmost()
  let results = Results()
  let search = NSTextField()
  private let panel = SearchPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
    backing: .buffered, defer: false)
  private let backdrop = NSVisualEffectView()
  private let magnifier = NSImageView()
  private lazy var list = NSHostingView(rootView: ResultsView(model: results))
  private var anchor: CGRect = .zero
  private var generation = 0
  private var previousQuery = ""
  private var previousIndex = 0
  var openSettings: (() -> Void)?
  var visible: Bool { panel.isVisible }

  init(state: AppState) {
    self.state = state
    super.init()
    panel.delegate = self
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isFloatingPanel = true
    backdrop.blendingMode = .behindWindow
    backdrop.material = .hudWindow
    backdrop.state = .active
    backdrop.wantsLayer = true
    backdrop.layer?.cornerRadius = 18
    backdrop.layer?.cornerCurve = .continuous
    backdrop.layer?.masksToBounds = true
    backdrop.layer?.borderWidth = 1
    backdrop.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
    panel.contentView = backdrop
    search.isBordered = false
    search.drawsBackground = false
    search.focusRingType = .none
    search.font = .systemFont(ofSize: 20)
    search.usesSingleLineMode = true
    search.delegate = self
    search.placeholderString = Strings.search
    magnifier.image = NSImage(
      systemSymbolName: "magnifyingglass", accessibilityDescription: Strings.search)?
      .withSymbolConfiguration(.init(pointSize: 19, weight: .regular))
    magnifier.contentTintColor = .secondaryLabelColor
    backdrop.addSubview(magnifier)
    backdrop.addSubview(search)
    list.sizingOptions = []
    backdrop.addSubview(list)
    panel.initialFirstResponder = search
    panel.handle = { [weak self] in self?.handle($0) ?? false }
    results.execute = { [weak self] in self?.execute($0) }
    results.actions = { [weak self] in self?.actions() }
  }

  func toggle() {
    if visible {
      hide()
      return
    }
    generation += 1
    let token = generation
    front.capture()
    let placement = UserDefaults.standard.integer(forKey: "screen")
    let screens = NSScreen.screens
    let pointer = screens.first { $0.frame.contains(NSEvent.mouseLocation) }
    anchor = ((placement == 2 ? screens.first : pointer) ?? NSScreen.main)?.visibleFrame ?? .zero
    if placement == 1, let window = front.window, let primary = screens.first {
      Task {
        guard let frame = await window.value?.frame(), generation == token, visible else { return }
        let center = CGPoint(x: frame.midX, y: primary.frame.maxY - frame.midY)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
          anchor = screen.visibleFrame
          layout()
        }
      }
    }
    results.actionMode = false
    search.placeholderString = Strings.search
    search.stringValue = ""
    update()
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(search)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0.3
      fade.toValue = 1
      fade.duration = 0.12
      backdrop.layer?.add(fade, forKey: "show")
      let scale = CABasicAnimation(keyPath: "transform.scale")
      scale.fromValue = 0.985
      scale.toValue = 1
      scale.duration = 0.12
      backdrop.layer?.add(scale, forKey: "scale")
    }
  }

  private var searchTask: Task<[ResultRow], Never>?
  private var request = 0
  private var pendingEnter = false
  private var actionTarget: ResultRow?

  private var parameters: ParameterSession?

  func hide() {
    parameters = nil
    search.isEditable = true
    searchTask?.cancel()
    request += 1
    generation += 1
    panel.orderOut(nil)
  }

  func windowDidResignKey(_ notification: Notification) {
    let token = generation
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard let self, self.generation == token, !self.panel.isKeyWindow, self.visible else {
        return
      }
      self.hide()
    }
  }

  func controlTextDidChange(_ obj: Notification) {
    if let session = parameters {
      session.values[session.index] = search.stringValue
    } else {
      update()
    }
  }

  private func application(_ row: ResultRow) -> IndexedApp? {
    guard row.id.hasPrefix("app:") else { return nil }
    return state.catalog.apps.first { "app:" + $0.id == row.id }
  }

  func update(restoring index: Int = 0) {
    guard parameters == nil else { return }
    let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    request += 1
    let token = request
    searchTask?.cancel()
    searchTask = nil
    pendingEnter = false
    results.selection.index = 0
    let apps = state.catalog.apps
    let ranking = state.catalog.ranking
    let commands: [ResultRow] = [.settings, .create]
    if results.actionMode, let target = actionTarget {
      let menu =
        application(target)?.actions ?? link(target).map { item in
          LinkAction.allCases.map { $0.row(item) }
        } ?? [target]
      results.rows = query.isEmpty ? menu : Fuzzy.search(menu, query: query)
    } else if query.isEmpty {
      results.rows =
        Array(Fuzzy.search(ranking.rows(apps), query: "", ranking: ranking).prefix(8)) + commands
    } else {
      let links = state.links.rows
      let work = Task.detached(priority: .userInitiated) {
        Fuzzy.search(ranking.rows(apps) + links + commands, query: query, ranking: ranking)
      }
      searchTask = work
      Task {
        let rows = await work.value
        guard token == request else { return }
        searchTask = nil
        results.rows = rows
        results.selection.index = min(index, max(0, rows.count - 1))
        layout()
        if pendingEnter { execute(0) }
      }
      return
    }
    results.selection.index = min(index, max(0, results.rows.count - 1))
    layout()
  }

  private func layout() {
    let width = min(anchor.width - 20, 680)
    let groupCount = Set(results.rows.map(\.group)).count
    let ideal = 112 + 44 * results.rows.count + 24 * groupCount
    let height = min(anchor.height - 20, 480, max(180, CGFloat(ideal)))
    let top = min(anchor.maxY - 10, anchor.midY + min(270, anchor.height * 0.37))
    let y = max(anchor.minY + 10, top - height)
    panel.setFrame(
      NSRect(x: anchor.midX - width / 2, y: y, width: width, height: height).integral, display: true
    )
    search.frame = CGRect(x: 52, y: height - 44, width: width - 74, height: 28)
    magnifier.frame = CGRect(x: 18, y: height - 42, width: 24, height: 24)
    list.frame = CGRect(x: 0, y: 0, width: width, height: height - 60)
  }

  private func actions() {
    guard parameters == nil, results.current != nil, !results.actionMode else { return }
    guard searchTask == nil else { return }
    actionTarget = results.current
    previousQuery = search.stringValue
    previousIndex = results.selection.index
    results.actionMode = true
    search.placeholderString = Strings.actions
    search.stringValue = ""
    update()
    panel.makeFirstResponder(search)
  }

  private func execute(_ index: Int) {
    if let session = parameters {
      if session.argument.options.indices.contains(index) {
        session.values[session.index] = session.argument.options[index]
      }
      submit(session)
      return
    }
    if searchTask != nil {
      pendingEnter = true
      return
    }
    guard results.rows.indices.contains(index) else {
      NSSound.beep()
      return
    }
    let row = results.rows[index]
    let target = results.actionMode ? actionTarget ?? row : row
    if target.id == "create" {
      hide()
      state.links.edit(apps: state.catalog.apps)
    } else if let item = link(target) {
      let action = results.actionMode ? Int(row.id).flatMap(LinkAction.init(rawValue:)) : .open
      guard let action else { return }
      if action == .open || action == .choose {
        guard let template = try? Template(item.link) else {
          hide()
          Dialog.message(Strings.invalidLink)
          return
        }
        let session = ParameterSession(item, template, action == .choose)
        if template.arguments.isEmpty {
          submit(session)
          return
        }
        if !results.actionMode {
          previousQuery = search.stringValue
          previousIndex = index
        }
        results.actionMode = false
        parameters = session
        display(session)
      } else {
        hide()
        state.links.perform(action, item: item, apps: state.catalog.apps)
      }
    } else if let app = application(target) {
      let action = results.actionMode ? Int(row.id).flatMap(AppAction.init(rawValue:)) : .open
      guard let action else {
        NSSound.beep()
        return
      }
      let query = results.actionMode ? previousQuery : search.stringValue
      hide()
      state.catalog.perform(action, on: app, query: query)
    } else if row.id == "settings" {
      hide()
      openSettings?()
    }
  }

  func handle(_ event: NSEvent) -> Bool {
    if (search.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
    if let session = parameters { return handleParameter(event, session) }
    let command = event.modifierFlags.contains(.command)
    switch Int(event.keyCode) {
    case kVK_UpArrow, kVK_DownArrow:
      results.selection.move(
        event.keyCode == kVK_UpArrow ? -1 : 1,
        groups: results.rows.map(\.group), jump: command)
    case kVK_Return, kVK_ANSI_KeypadEnter: execute(results.selection.index)
    case kVK_ANSI_K where command: actions()
    case kVK_ANSI_Comma where command:
      hide()
      openSettings?()
    case kVK_Escape:
      if !search.stringValue.isEmpty {
        search.stringValue = ""
        update()
      } else if results.actionMode {
        results.actionMode = false
        search.placeholderString = Strings.search
        search.stringValue = previousQuery
        update(restoring: previousIndex)
      } else {
        hide()
      }
    default: return false
    }
    return true
  }
}

extension Launcher {
  func checkInput() {
    toggle()
    precondition(visible && search.currentEditor() != nil, "Missing field editor")
    func key(_ code: Int, _ characters: String) {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: UInt16(code))!
      panel.sendEvent(event)
    }
    key(kVK_ANSI_S, "s")
    precondition(search.stringValue == "s", "First character dropped")
    key(kVK_Escape, "\u{1B}")
    precondition(visible && search.stringValue.isEmpty, "First Esc")
    key(kVK_Escape, "\u{1B}")
    precondition(!visible, "Second Esc")
    print("PASS: first character and two-stage Escape")
  }
}

private final class ParameterSession {
  let item: Quicklink
  let template: Template
  let choose: Bool
  var values: [String]
  var index = 0
  var argument: Template.Argument { template.arguments[index] }
  init(_ item: Quicklink, _ template: Template, _ choose: Bool) {
    self.item = item
    self.choose = choose
    self.template = template
    values = template.arguments.map { $0.initial ?? "" }
  }
}

extension Launcher {
  private func link(_ row: ResultRow) -> Quicklink? {
    state.links.items.first { row.id == "link:" + $0.id }
  }

  private func display(_ session: ParameterSession) {
    let arg = session.argument
    search.placeholderString = arg.name
    search.stringValue = session.values[session.index]
    results.rows = session.template.arguments.enumerated().map { i, arg in
      ResultRow(
        id: "arg-\(i)", title: arg.name, subtitle: session.values[i],
        symbol: i == session.index ? "pencil" : "text.cursor", group: session.item.name)
    }
    results.selection.index = session.index
    if !arg.options.isEmpty {
      results.rows = arg.options.map {
        ResultRow(id: $0, title: $0, subtitle: "", symbol: "chevron.down", group: arg.name)
      }
      results.selection.index = arg.options.firstIndex(of: search.stringValue) ?? 0
      search.stringValue = arg.options[results.selection.index]
      session.values[session.index] = search.stringValue
    }
    layout()
    panel.makeFirstResponder(search)
    search.selectText(nil)
  }

  private func submit(_ session: ParameterSession) {
    if let missing = session.values.indices.first(where: {
      session.values[$0].isEmpty && session.template.arguments[$0].initial == nil
    }) {
      session.index = missing
      display(session)
      search.placeholderString = Strings.missingArgument + " · " + session.argument.name
      NSSound.beep()
      return
    }
    do {
      let url = try session.template.url(values: session.values)
      hide()
      state.links.open(url, with: session.item.openWith, choose: session.choose)
    } catch {
      NSSound.beep()
      search.placeholderString = Strings.invalidLink
    }
  }

  private func handleParameter(_ event: NSEvent, _ session: ParameterSession) -> Bool {
    let count = session.values.count
    switch Int(event.keyCode) {
    case kVK_Escape:
      parameters = nil
      search.placeholderString = Strings.search
      search.stringValue = previousQuery
      update(restoring: previousIndex)
    case kVK_Tab:
      session.index =
        (session.index + (event.modifierFlags.contains(.shift) ? count - 1 : 1)) % count
      display(session)
    case kVK_Return, kVK_ANSI_KeypadEnter: submit(session)
    case kVK_UpArrow, kVK_DownArrow:
      guard !session.argument.options.isEmpty else { return false }
      results.selection.move(
        event.keyCode == kVK_UpArrow ? -1 : 1, groups: results.rows.map(\.group), jump: false)
      search.stringValue = session.argument.options[results.selection.index]
      session.values[session.index] = search.stringValue
      search.selectText(nil)
    default: return !session.argument.options.isEmpty && !event.modifierFlags.contains(.command)
    }
    return true
  }
}
