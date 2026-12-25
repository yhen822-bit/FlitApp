import Carbon.HIToolbox
import ScreenCaptureKit
import SwiftUI

// A bundle identifier or a link name can be reused for a different destination.
private enum SearchTarget: Equatable {
  case application(IndexedApp)
  case link(Quicklink)
  case bookmark(Bookmark)
  case command(String)
  case awake(AwakeRequest)

  init?(_ row: ResultRow, apps: [IndexedApp], links: LinkIndex, bookmarks: BookmarkIndex) {
    if let request = row.awake {
      self = .awake(request)
    } else if row.id.hasPrefix("app:") {
      guard let app = apps.first(where: { "app:" + $0.id == row.id }) else { return nil }
      self = .application(app)
    } else if row.id.hasPrefix("link:") {
      guard let entry = links.entries[row.id] else { return nil }
      self = .link(entry.item)
    } else if row.id.hasPrefix(BookmarkIndex.prefix) {
      // The address is part of the identity: a bookmark saved again elsewhere is a new target.
      guard let bookmark = bookmarks.bookmark(forRow: row.id) else { return nil }
      self = .bookmark(bookmark)
    } else {
      self = .command(row.id)
    }
  }
}

private final class SearchPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  var captureActive = false
  var handle: ((NSEvent) -> Bool)?

  override func sendEvent(_ event: NSEvent) {
    guard !captureActive else { return }
    if event.type == .keyDown, handle?(event) == true { return }
    super.sendEvent(event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard !captureActive else { return true }
    if event.modifierFlags.contains(.command), handle?(event) == true { return true }
    return super.performKeyEquivalent(with: event)
  }
}

@MainActor
final class Launcher: NSObject, NSWindowDelegate, NSTextFieldDelegate {
  let state: AppState
  let front = Frontmost()
  let windowActions = WindowActions()
  let results = Results()
  let search = NSTextField()
  private let side = SidePreview()
  private let panel = SearchPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
    backing: .buffered, defer: false)
  private let backdrop = NSView()
  private let settingsButton = NSButton()
  private let material = FrostedSurface(.launcher)
  private let solidBackground = NSBox()
  private let magnifier = NSImageView()
  private lazy var list = NSHostingView(rootView: ResultsView(model: results))
  // Set by a toggle to the screen it opens on; an offscreen fixture names its own.
  var anchor: CGRect = .zero
  private var layoutPreferences = LauncherPreferences()
  private var generation = 0
  private var previousQuery = ""
  private var previousIndex = 0
  var openSettings: (() -> Void)?
  var visible: Bool { panel.isVisible && panel.contentView === backdrop }

  init(state: AppState) {
    self.state = state
    super.init()
    state.shots.launcher = self
    panel.delegate = self
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    // The content layer owns the fade and scale. Avoid a second AppKit transition.
    panel.animationBehavior = .none
    panel.hidesOnDeactivate = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isFloatingPanel = true
    backdrop.wantsLayer = true
    backdrop.layer?.cornerRadius = PanelMetrics.radius
    backdrop.layer?.cornerCurve = .continuous
    backdrop.layer?.masksToBounds = true
    panel.contentView = backdrop
    material.frame = backdrop.bounds
    material.autoresizingMask = [.width, .height]
    backdrop.addSubview(material)
    solidBackground.boxType = .custom
    solidBackground.borderWidth = 0
    solidBackground.fillColor = .windowBackgroundColor
    solidBackground.frame = backdrop.bounds
    solidBackground.autoresizingMask = [.width, .height]
    backdrop.addSubview(solidBackground)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(displayOptionsChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    displayOptionsChanged()
    search.isBordered = false
    search.drawsBackground = false
    search.focusRingType = .none
    search.font = .systemFont(ofSize: 21, weight: .regular)
    search.usesSingleLineMode = true
    search.delegate = self
    search.placeholderString = Strings.search
    magnifier.contentTintColor = .secondaryLabelColor
    settingsButton.bezelStyle = .circular
    settingsButton.image = NSImage(
      systemSymbolName: "slider.horizontal.3", accessibilityDescription: Strings.settings)
    settingsButton.imagePosition = .imageOnly
    settingsButton.toolTip = Strings.settings + "  ⌘,"
    settingsButton.target = self
    settingsButton.action = #selector(showPreferences)
    settingsButton.refusesFirstResponder = true
    backdrop.addSubview(settingsButton)
    backdrop.addSubview(magnifier)
    backdrop.addSubview(search)
    list.sizingOptions = []
    results.icons = state.bookmarks.icons
    backdrop.addSubview(list)
    results.hoverImage = { [weak self] id, inside in
      self?.side.hover(id, inside: inside, at: NSEvent.mouseLocation)
    }
    results.closePreview = { [weak self] in
      self?.results.preview = nil
      self?.layout()
    }
    results.filterChanged = { [weak self] kind in
      guard let self, self.results.filter != kind else { return }
      self.results.filter = kind
      self.update(keeping: self.results.preview?.id)
      self.panel.makeFirstResponder(self.search)
    }
    state.commands.changed = { [weak self] in self?.commandsChanged() }
    state.catalog.changed = { [weak self] in self?.catalogChanged() }
    state.links.changed = { [weak self] in self?.catalogChanged() }
    state.bookmarks.invalidated = { [weak self] in
      guard let self, !results.history else { return }
      if results.actionMode, actionTarget?.id.hasPrefix(BookmarkIndex.prefix) == true {
        leaveActions(restore: false)
        results.rows = []
      }
      if results.mainSearch {
        cancelSearch()
        results.rows.removeAll { $0.id.hasPrefix(BookmarkIndex.prefix) }
      }
    }
    state.bookmarks.changed = { [weak self] in self?.catalogChanged(bookmarksOnly: true) }
    state.clipboard.changed = { [weak self] in
      guard let self, self.visible, self.results.history, !self.results.actionMode,
        self.renaming == nil
      else { return }
      self.side.clear()
      let selected = self.results.preview?.id ?? self.results.current?.id
      if let preview = self.results.preview,
        !self.state.clipboard.entries.contains(where: { $0.id == preview.id })
      {
        self.results.preview = nil
      }
      self.update(restoring: self.results.selection.index, keeping: selected)
    }
    panel.initialFirstResponder = search
    panel.handle = { [weak self] in self?.handle($0) ?? false }
    results.execute = { [weak self] index in
      // A click on the previous results must not queue Return for a new search.
      guard let self, !self.results.mainSearch || self.searchTask == nil else { return }
      self.execute(index)
    }
    results.actions = { [weak self] in self?.actions() }
  }

  @objc private func showPreferences() {
    hide()
    openSettings?()
  }

  private var renaming: Clip? { didSet { results.renaming = renaming != nil } }
  private var confirming = false

  func toggle() {
    guard panel.contentView === backdrop else { return }
    guard !state.shots.capturing else { return }
    // A recognized result owns the keyboard until it closes.
    state.shots.text.dismiss()
    state.selectionBar.dismiss()
    if visible {
      hide()
      return
    }
    generation += 1
    let token = generation
    front.capture()
    layoutPreferences = LauncherPreferences.read()
    let placement = Preferences.current.integer(forKey: "screen")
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
    applyDisplayOptions(
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
      opening: true)
  }

  @objc private func displayOptionsChanged() {
    applyDisplayOptions(
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
      opening: false)
  }

  private func applyDisplayOptions(reduceMotion: Bool, reduceTransparency: Bool, opening: Bool) {
    material.isHidden = reduceTransparency
    material.increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    solidBackground.isHidden = !reduceTransparency
    if reduceMotion {
      backdrop.layer?.removeAnimation(forKey: "show")
      backdrop.layer?.removeAnimation(forKey: "scale")
    } else if opening {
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
  private enum PendingReturn { case primary, nonBookmark }
  private var pendingEnter: PendingReturn?
  private var refreshAfterSearch = false
  private var expectedTarget: SearchTarget?
  private var actionTarget: ResultRow?

  private var parameters: ParameterSession?

  private func cancelSearch() {
    request += 1
    searchTask?.cancel()
    searchTask = nil
    pendingEnter = nil
    refreshAfterSearch = false
    expectedTarget = nil
  }

  func runWindowCommand(_ command: WindowCommand, success: @escaping () -> Void = {}) {
    guard panel.contentView === backdrop else { return }
    let wasVisible = visible
    if !wasVisible { front.capture() }
    // Keep the same key window across Return. Trading two nonactivating
    // panels can briefly route rapid typing back to the source document.
    windowActions.run(command, front: front, host: wasVisible ? panel : nil, success: success)
    if wasVisible { hide() }
  }

  func hide() {
    side.clear()
    awakeQuery = nil
    if results.rows.contains(where: { $0.instantInput != nil }) { results.rows = [] }
    parameters = nil
    results.parameterShortcut = nil
    results.history = false
    results.targetTitle = ""
    results.preview = nil
    results.filter = .all
    renaming = nil
    search.isEditable = true
    cancelSearch()
    generation += 1
    backdrop.layer?.removeAnimation(forKey: "show")
    backdrop.layer?.removeAnimation(forKey: "scale")
    if panel.contentView === backdrop { panel.orderOut(nil) }
  }

  private var restoreKey = false
  func beginCapture() {
    guard visible else { return }
    generation += 1
    side.clear()
    panel.captureActive = true
    restoreKey = panel.isKeyWindow
    pendingEnter = nil
  }

  func endCapture() {
    guard panel.captureActive else { return }
    panel.captureActive = false
    if visible && restoreKey { panel.makeKey() }
    restoreKey = false
  }

  private var resigned = false

  func windowDidBecomeKey(_ notification: Notification) {
    resigned = false
    refreshSide()
  }

  func windowDidChangeScreen(_ notification: Notification) { refreshSide() }

  private func refreshSide() {
    guard panel.isKeyWindow, !panel.captureActive, results.showsFilters,
      results.preview == nil, searchTask == nil, let store = results.storage,
      let screen = panel.screen,
      let frame = SidePreview.frame(beside: panel.frame, in: screen.visibleFrame)
    else { side.clear(); return }
    let row = results.current
    side.select(row?.clipImage == true ? row?.id : nil, parent: panel, frame: frame, store: store)
  }

  func windowDidResignKey(_ notification: Notification) {
    resigned = true
    pendingEnter = nil
    side.clear()
    guard !panel.captureActive else { return }
    let token = generation
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard let self, !self.confirming, self.generation == token, !self.panel.isKeyWindow,
        self.visible
      else {
        return
      }
      self.hide()
    }
  }

  func controlTextDidBeginEditing(_ obj: Notification) {
    magnifier.contentTintColor = .controlAccentColor
  }

  func controlTextDidEndEditing(_ obj: Notification) {
    magnifier.contentTintColor = .secondaryLabelColor
  }

  func controlTextDidChange(_ obj: Notification) {
    if let session = parameters {
      session.values[session.index] = search.stringValue
    } else {
      // Typing is never a request for the Chrome folder: a session that reads on demand is
      // asked for by its own command, listed last while it waits.
      update()
    }
  }

  private func application(_ row: ResultRow) -> IndexedApp? {
    guard row.id.hasPrefix("app:") else { return nil }
    return state.catalog.apps.first { "app:" + $0.id == row.id }
  }

  private func bookmark(_ row: ResultRow) -> Bookmark? {
    state.bookmarks.index.bookmark(forRow: row.id)
  }

  private func bookmarkMenu(_ row: ResultRow) -> [ResultRow]? {
    bookmark(row).map { _ in
      BookmarkAction.allCases.map { $0.row(installed: state.bookmarks.chromeInstalled) }
    }
  }

  private var keyboardID: String?
  private var awakeQuery: String?

  private func catalogChanged(bookmarksOnly: Bool = false) {
    guard visible, !results.history, !state.shots.capturing else { return }
    if let session = parameters {
      if !isCurrent(session) { restoreQuery(after: session) }
      return
    }
    if bookmarksOnly && results.actionMode {
      // The menu belongs to one bookmark. It follows a renamed one and closes with a removed one.
      guard let target = actionTarget, target.id.hasPrefix(BookmarkIndex.prefix) else { return }
      guard let current = bookmark(target) else {
        leaveActions()
        return
      }
      results.targetTitle = current.title
    }
    // Keep the original search just long enough to identify what Return meant.
    // Coalesce notifications and check that destination against a fresh search.
    if results.mainSearch, searchTask != nil, pendingEnter != nil {
      refreshAfterSearch = true
      return
    }
    if let keyboardID, results.mainSearch {
      update(restoring: results.selection.index, keeping: keyboardID)
    } else if bookmarksOnly {
      update(restoring: results.selection.index, keeping: results.current?.id)
    } else {
      update()
    }
  }

  private func commandsChanged() {
    guard visible, !results.history, parameters == nil else { return }
    if results.actionMode {
      guard let target = actionTarget, !state.commands.isVisible(target) else { return }
      leaveActions(restore: false)
    }
    // Drop stale rows before the replacement search can suspend.
    results.rows = []
    update(keeping: keyboardID)
  }

  func update(restoring index: Int = 0, keeping id: String? = nil) {
    guard parameters == nil, renaming == nil else { return }
    // The previous rows may stay visible while a fuzzy search is in flight.
    results.parameterShortcut = nil
    let input = search.stringValue
    let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
    cancelSearch()
    let token = request
    if let answer = results.rows.first(where: { $0.instantInput != nil }),
      answer.instantInput != input || !results.mainSearch
    {
      results.rows = []
    }
    if id == nil {
      keyboardID = nil
      results.selection.index = 0
      results.preview = nil
    }
    if results.mainSearch { awakeQuery = input }
    if results.history {
      updateHistory(query, restoring: index, keeping: id)
      return
    }
    let candidates = state.catalog.candidates
    let ranking = state.catalog.ranking
    let commands = state.commands.visible
    let bookmarks = state.bookmarks.index
    // The command that asks for the bookmarks of a session that waits, last of the list.
    let asking = state.bookmarks.readCommand()
    if results.actionMode, let target = actionTarget {
      let menu =
        application(target)?.actions ?? link(target).map { item in
          LinkAction.allCases.map { $0.row(item) }
        } ?? bookmarkMenu(target) ?? [target]
      results.rows = query.isEmpty ? menu : Fuzzy.search(menu, query: query)
    } else if query.isEmpty {
      results.rows = compact ? [] : state.catalog.favorites + commands + (asking.map { [$0] } ?? [])
    } else if !query.hasPrefix("="), let match = state.links.match(query) {
      results.rows = [match]
      offerParameterShortcut(for: match)
    } else {
      let requestedAt = state.awake.now
      let apps = state.catalog.apps
      let links = state.links.index
      let work = Task.detached(priority: .userInitiated) {
        // Rank the parsed request alongside exact names and aliases. Never
        // leave the manual fallback in the list for a malformed duration.
        var searchable = commands
        if var match = AwakeRequest.match(query, visible: commands, now: requestedAt) {
          searchable.removeAll { $0.awake != nil }
          match.terms = [Fuzzy.normalize(query)]
          searchable.append(match)
        }
        var rows = Fuzzy.search(
          sections: [candidates, links.rows, searchable], query: query, ranking: ranking,
          prescored: bookmarks.matches(query))
        // The command that asks for the bookmarks of a session that waits comes after
        // everything a query finds, so that Return meets it only by choice.
        if asking != nil, Bookmarks.readCommand(matches: query) { rows.append(Bookmarks.read) }
        return InstantResults.merge(rows, input: input)
      }
      searchTask = work
      Task {
        let rows = await work.value
        guard token == request else { return }
        searchTask = nil
        let restored = id.flatMap { key in rows.firstIndex { $0.id == key } }
        let selected = restored ?? min(index, max(0, rows.count - 1))
        var target: SearchTarget?
        let intent = pendingEnter
        // A Return pressed before the search landed is kept for the row it meets, but never
        // for a bookmark or for the command that asks for the Chrome folder.
        if intent != nil, rows.indices.contains(selected), id == nil || restored != nil,
          intent == .primary || !rows[selected].id.hasPrefix(BookmarkIndex.prefix),
          rows[selected].id != Bookmarks.read.id
        {
          target = SearchTarget(rows[selected], apps: apps, links: links, bookmarks: bookmarks)
        }
        let canRun = target != nil && (expectedTarget == nil || expectedTarget == target)
          && acceptsReturn(for: input)
        pendingEnter = nil
        expectedTarget = nil
        if refreshAfterSearch {
          update(restoring: index, keeping: id)
          // A newly arrived exact shortcode is a different match. Show it without running it.
          if canRun, searchTask != nil {
            expectedTarget = target
            pendingEnter = intent
          }
          return
        }
        if restored == nil { keyboardID = nil }
        results.rows = rows
        results.selection.index = selected
        if restored != nil { offerParameterShortcut(for: rows[selected]) }
        layout()
        if canRun, token == request, acceptsReturn(for: input), let current = results.current,
          state.commands.isVisible(current),
          SearchTarget(
            current, apps: state.catalog.apps, links: state.links.index,
            bookmarks: state.bookmarks.index) == target
        {
          execute(results.selection.index)
        }
      }
      return
    }
    results.selection.index = min(index, max(0, results.rows.count - 1))
    layout()
  }

  private func acceptsReturn(for input: String, allowActions: Bool = false) -> Bool {
    guard results.mainSearch || (allowActions && results.actionMode),
      !panel.captureActive, search.stringValue == input,
      let editor = search.currentEditor() as? NSTextView, editor === panel.firstResponder
    else { return false }
    return editor.string == input && !editor.hasMarkedText()
  }

  private var compact: Bool { Preferences.current.bool(forKey: "compact") }

  private func layout() {
    results.enteringParameter = parameters != nil
    results.hasHistory = !state.clipboard.entries.isEmpty
    let layout = LauncherLayout(
      in: anchor, results: results, compact: compact,
      emptyQuery: search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      preferences: layoutPreferences)
    list.isHidden = layout.collapsed
    let header = layout.header
    let width = layout.frame.width
    let height = layout.frame.height
    magnifier.image = NSImage(
      systemSymbolName:
        results.actionMode
        ? "command"
        : results.history ? "clipboard" : parameters != nil ? "link" : "magnifyingglass",
      accessibilityDescription: search.placeholderString)?
      .withSymbolConfiguration(.init(pointSize: 21, weight: .medium))
    panel.setFrame(layout.frame, display: true)
    let center = height - header / 2
    search.frame = CGRect(x: 56, y: center - 15, width: width - 126, height: 30)
    magnifier.frame = CGRect(x: 20, y: center - 13, width: 26, height: 26)
    settingsButton.frame = CGRect(x: width - 54, y: center - 18, width: 36, height: 36)
    refreshSide()
    list.frame = CGRect(x: 0, y: 0, width: width, height: max(0, height - header))
  }

  private func leaveActions(restore: Bool = true) {
    actionTarget = nil
    results.actionMode = false
    results.targetTitle = ""
    search.placeholderString = results.history ? Strings.clipboard : Strings.search
    search.stringValue = previousQuery
    if restore { update(restoring: previousIndex) }
  }

  private func actions() {
    guard renaming == nil, parameters == nil, results.current != nil, !results.actionMode else {
      return
    }
    guard searchTask == nil, results.current?.instantInput == nil,
      results.current?.awake != .invalid else { return }
    actionTarget = results.current
    results.targetTitle = actionTarget?.title ?? Strings.actions
    previousQuery = search.stringValue
    previousIndex = results.selection.index
    results.actionMode = true
    search.placeholderString = Strings.actions
    search.stringValue = ""
    update()
    panel.makeFirstResponder(search)
  }

  private func execute(_ index: Int, copyBookmark: Bool = false) {
    guard !panel.captureActive else { return }
    if let clip = renaming {
      finishRename(clip, save: true)
      return
    }
    if let session = parameters {
      if session.argument.options.indices.contains(index) {
        session.values[session.index] = session.argument.options[index]
      }
      submit(session)
      return
    }
    if searchTask != nil {
      // A shortcut must never open a bookmark that has not been selected yet.
      pendingEnter = copyBookmark ? .nonBookmark : .primary
      return
    }
    guard results.rows.indices.contains(index) else {
      NSSound.beep()
      return
    }
    results.selection.index = index
    let row = results.rows[index]
    if let input = row.instantInput {
      guard acceptsReturn(for: input), !resigned else { return }
      if Board.write(ClipPayload(items: [], text: row.title), plain: true) != nil {
        hide()
      } else {
        NSSound.beep()
      }
      return
    }
    let target = results.actionMode ? actionTarget ?? row : row
    if target.id == Bookmarks.read.id {
      // The command of a session that waits, met on its own row by Return or a click. It is
      // not one of the settings' visible commands, so it is answered before those are asked.
      guard let command = state.bookmarks.readCommand(), command.id == target.id else { return }
      hide()
      Task { await state.bookmarks.request() }
      return
    }
    let success = results.history ? {} : state.catalog.success(
      target.id, query: results.actionMode ? previousQuery : search.stringValue)
    if results.history {
      if let clip = selectedClip(),
        let action = results.actionMode ? ClipAction(rawValue: row.id) : .paste
      {
        clipAction(action, clip)
      }
    } else if !state.commands.isVisible(target) {
      commandsChanged()
      return
    } else if let request = target.awake {
      let query = results.actionMode ? previousQuery : search.stringValue
      guard request != .invalid, !resigned, acceptsReturn(for: search.stringValue, allowActions: true),
        query == awakeQuery, state.links.match(query) == nil else { return }
      if case .until(let end) = request, end <= state.awake.now {
        results.rows[index].awake = .invalid
        results.rows[index].subtitle = AwakeRequest.expired
        return
      }
      hide()
      if let error = state.awake.run(request) { Dialog.message(error) } else { success() }
    } else if let command = WindowCommand.allCases.first(where: { $0.id == target.id }) {
      runWindowCommand(command, success: success)
    } else if target.id == "history" {
      showHistory()
      if results.history { success() }
    } else if target.id == "create" {
      hide()
      state.links.edit(apps: state.catalog.apps, success: success)
    } else if let item = link(target) {
      let action = results.actionMode ? Int(row.id).flatMap(LinkAction.init(rawValue:)) : .open
      guard let action else { return }
      if action == .open || action == .choose {
        guard let template = state.links.index.entries[target.id]?.template else {
          hide()
          Dialog.message(Strings.invalidLink)
          return
        }
        let session = ParameterSession(item, template, action == .choose, success)
        if template.arguments.isEmpty {
          submit(session)
          return
        }
        beginParameters(session)
      } else {
        hide()
        state.links.perform(action, item: item, apps: state.catalog.apps)
      }
    } else if target.id.hasPrefix(BookmarkIndex.prefix) {
      // A row drawn before the bookmark was removed or saved elsewhere has nothing to open.
      guard let item = bookmark(target) else {
        NSSound.beep()
        update()
        return
      }
      let action = results.actionMode && !copyBookmark
        ? Int(row.id).flatMap(BookmarkAction.init(rawValue:)) : (copyBookmark ? .copyURL : .open)
      guard let action else { return }
      hide()
      state.bookmarks.perform(action, bookmark: item, success: success)
    } else if let app = application(target) {
      let action = results.actionMode ? Int(row.id).flatMap(AppAction.init(rawValue:)) : .open
      guard let action else {
        NSSound.beep()
        return
      }
      let query = results.actionMode ? previousQuery : search.stringValue
      hide()
      state.catalog.perform(action, on: app, query: query)
    } else if target.id == "capture" {
      hide()
      state.shots.start(success: success)
    } else if target.id == "settings" {
      showPreferences()
      if openSettings != nil { success() }
    }
  }

  private func moveSelection(_ event: NSEvent, jump: Bool) {
    results.selection.move(
      event.keyCode == kVK_UpArrow ? -1 : 1, groups: results.rows.lazy.map { $0.group }, jump: jump)
  }

  func handle(_ event: NSEvent) -> Bool {
    guard panel.contentView === backdrop else { return false }
    if (search.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
    if let session = parameters { return handleParameter(event, session) }
    if results.history && historyKey(event) { return true }
    let command = event.modifierFlags.contains(.command)
    switch Int(event.keyCode) {
    case kVK_Space:
      guard results.mainSearch, searchTask == nil, let shortcut = results.parameterShortcut,
        event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
        let editor = search.currentEditor() as? NSTextView, editor === panel.firstResponder,
        editor.string == shortcut.query,
        editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0),
        let row = results.current, link(row) == shortcut.item
      else { return false }
      beginParameters(ParameterSession(shortcut.item, shortcut.template, false,
        state.catalog.success(row.id, query: shortcut.query)))
    case kVK_UpArrow, kVK_DownArrow:
      if results.mainSearch { pendingEnter = nil }
      moveSelection(event, jump: command)
      if results.mainSearch, searchTask == nil, let row = results.current {
        keyboardID = row.id
        offerParameterShortcut(for: row)
      }
      if results.preview != nil { results.preview = selectedClip() }
      if results.history { refreshSide() }
    case kVK_Return, kVK_ANSI_KeypadEnter:
      let copy = !results.history && event.keyCode == kVK_Return
        && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
      let target = results.actionMode ? actionTarget : results.current
      if copy, target?.id.hasPrefix(BookmarkIndex.prefix) == true {
        guard visible, acceptsReturn(for: search.stringValue, allowActions: true) else { return false }
        if event.isARepeat || resigned || searchTask != nil {
          pendingEnter = nil
          return true
        }
      }
      execute(results.selection.index, copyBookmark: copy)
    case kVK_ANSI_K where command: actions()
    case kVK_ANSI_Comma where command:
      showPreferences()
    case kVK_Escape:
      if !search.stringValue.isEmpty {
        search.stringValue = ""
        update()
      } else if results.actionMode {
        leaveActions()
      } else {
        hide()
      }
    default: return false
    }
    return true
  }
}

extension Launcher {
  func checkCaptureFocus() async throws {
    let shots = state.shots
    defer { shots.finish(); hide() }
    toggle()
    search.stringValue = "窗口"
    results.rows = Array(WindowCommand.supported.prefix(4)).map(\.row)
    results.selection.index = 1
    layout()
    let selected = results.current?.id
    let frame = panel.frame
    try await Task.sleep(for: .milliseconds(200))
    if let dir = ProcessInfo.processInfo.environment["FLIT_MODE_PREVIEW"] {
      applyDisplayOptions(reduceMotion: true, reduceTransparency: true, opening: false)
      backdrop.layoutSubtreeIfNeeded()
      guard let rep = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds) else {
        throw HistoryError.removed
      }
      backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: dir).appending(path: "launcher.png"))
      displayOptionsChanged()
    }
    let context = try ShotImage.bitmap(320, 200)
    guard let cg = context.makeImage() else { throw HistoryError.removed }
    let image = try ShotImage(cg)
    let rect = CGRect(x: frame.minX, y: frame.minY, width: 320, height: 200)
    let overlay = shots.prepare(image, frame: rect)
    shots.present()
    toggle()
    showHistory()
    try await Task.sleep(for: .milliseconds(250))
    precondition(overlay.isKeyWindow && !panel.isKeyWindow && visible && panel.frame == frame)
    shots.finish()
    precondition(panel.isKeyWindow && visible && panel.frame == frame)
    precondition(search.stringValue == "窗口" && results.current?.id == selected)
    precondition(search.currentEditor() != nil)
    // A recognized result takes the keyboard. Closing it returns the query to the
    // launcher, and neither step reaches the clipboard.
    let count = Board.current.changeCount
    shots.readShot = { _ in .init(text: "PUBLIC") }
    let read = shots.prepare(image, frame: rect, editing: true)
    (read.contentView as? SelectionView)?.recognizeShot()
    for _ in 0..<200 where !shots.text.visible { try await Task.sleep(for: .milliseconds(10)) }
    let result = shots.text.panel
    precondition(shots.text.text == "PUBLIC" && result.isKeyWindow && !read.isVisible)
    precondition(visible && !panel.isKeyWindow && panel.frame == frame)
    result.sendEvent(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: result.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!)
    precondition(!shots.text.visible && !result.isVisible && panel.isKeyWindow && visible)
    precondition(search.stringValue == "窗口" && results.current?.id == selected)
    precondition(Board.current.changeCount == count)
    print("PASS: a recognized result holds the keyboard and returns it without a board write")
    shots.prepare(image, frame: rect)
    hide()
    shots.finish()
    precondition(!visible)
    shots.prepare(image, frame: rect)
    shots.finish()
    precondition(!visible)
    print("PASS: capture preserves launcher focus, frame, query, selection and explicit dismissal")
  }

  func checkInput() async {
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
    let editor = search.currentEditor() as! NSTextView
    editor.setMarkedText(
      "zhong", selectedRange: NSRange(location: 5, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let enter = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: UInt16(kVK_Return))!
    precondition(editor.hasMarkedText() && !handle(enter) && visible)
    editor.insertText("中", replacementRange: editor.markedRange())
    precondition(!editor.hasMarkedText() && search.stringValue == "中")
    key(kVK_Escape, "\u{1B}")
    print("PASS: marked text bypass and Chinese commit")
    key(kVK_ANSI_S, "s")
    precondition(search.stringValue == "s", "First character dropped")
    key(kVK_Escape, "\u{1B}")
    precondition(visible && search.stringValue.isEmpty, "First Esc")
    key(kVK_Escape, "\u{1B}")
    precondition(!visible, "Second Esc")
    print("PASS: first character and two-stage Escape")
    toggle()
    let total = state.catalog.favorites.count + state.commands.visible.count
    precondition(results.rows.count == total && total > 10)
    for _ in 0..<10 { key(kVK_DownArrow, "\u{F701}") }
    precondition(results.selection.index == 10)
    print("PASS: Down selects candidate 11 of \(total) without truncation")
    results.selection.index = results.rows.firstIndex { $0.id == ResultRow.settings.id }!
    actions()
    precondition(results.actionMode)
    state.commands.setVisible(false, for: .settings)
    precondition(!results.actionMode && actionTarget == nil && results.selection.index == 0)
    precondition(!results.rows.contains { $0.id == ResultRow.settings.id })
    state.commands.setVisible(true, for: .settings)
    precondition(results.rows.contains { $0.id == ResultRow.settings.id })
    search.stringValue = WindowCommand.left.row.subtitle
    update()
    execute(0)
    precondition(pendingEnter != nil)
    state.commands.setVisible(false, for: .windows)
    precondition(pendingEnter == nil && results.rows.isEmpty)
    for _ in 0..<100 where searchTask != nil { try? await Task.sleep(for: .milliseconds(10)) }
    precondition(visible && searchTask == nil && !results.rows.contains { $0.windowCommand != nil })
    state.commands.setVisible(true, for: .windows)
    for _ in 0..<100 where searchTask != nil { try? await Task.sleep(for: .milliseconds(10)) }
    precondition(results.rows.contains { $0.id == WindowCommand.left.id })
    hide()
    print("PASS: launcher command visibility, action target and pending Return")

    let preferences = Preferences.current
    preferences.set(true, forKey: "compact")
    defer { preferences.removeObject(forKey: "compact") }
    toggle()
    precondition(list.isHidden && results.rows.isEmpty && panel.frame.height == 60)
    let fieldY = panel.frame.minY + search.frame.midY
    key(kVK_Return, "\r")
    precondition(visible)
    key(kVK_ANSI_S, "s")
    for _ in 0..<100 where list.isHidden { try? await Task.sleep(for: .milliseconds(10)) }
    precondition(!list.isHidden && panel.frame.height > 60 && !results.rows.isEmpty)
    precondition(panel.frame.minY + search.frame.midY == fieldY)
    key(kVK_Escape, "\u{1B}")
    precondition(list.isHidden && results.rows.isEmpty)
    precondition(panel.frame.minY + search.frame.midY == fieldY)
    hide()
    print("PASS: compact launcher collapse, expand and clear")

    let saved = state.links.items
    defer { state.links.items = saved }
    var fixture = Quicklink()
    fixture.name = "Fixture"
    fixture.link = #"https://example.org/?q={argument name="query"}"#
    fixture.shortcode = "ss"
    state.links.items = [fixture]
    toggle()
    key(kVK_ANSI_S, "s")
    key(kVK_ANSI_S, "s")
    await Task.yield()
    precondition(visible && parameters == nil && results.rows.count == 1)
    precondition(results.current?.id == "link:" + fixture.id)
    key(kVK_Return, "\r")
    precondition(visible && parameters?.item == fixture)
    hide()
    print("PASS: exact quicklink shortcode selects, Return requests arguments")

    toggle()
    key(kVK_ANSI_S, "s")
    key(kVK_ANSI_S, "s")
    key(kVK_Space, " ")
    precondition(parameters?.item == fixture && search.stringValue.isEmpty)
    precondition(search.currentEditor() === panel.firstResponder)
    key(kVK_ANSI_A, "a")
    key(kVK_Space, " ")
    key(kVK_ANSI_B, "b")
    await Task.yield()
    precondition(search.stringValue == "a b" && parameters?.values == ["a b"])
    key(kVK_Escape, "\u{1B}")
    precondition(visible && parameters == nil && search.stringValue == "ss")
    key(kVK_ANSI_X, "x")
    key(kVK_Space, " ")
    precondition(parameters == nil && search.stringValue == "ssx ")
    hide()
    print("PASS: shortcode + Space, immediate first key, word spaces, Escape and stale result")
  }
}

private final class ParameterSession {
  let item: Quicklink
  let template: Template
  let choose: Bool
  var values: [String]
  var index = 0
  var argument: Template.Argument { template.arguments[index] }
  let success: () -> Void
  init(_ item: Quicklink, _ template: Template, _ choose: Bool, _ success: @escaping () -> Void) {
    self.success = success
    self.item = item
    self.choose = choose
    self.template = template
    values = template.arguments.map { $0.initial ?? "" }
  }
}

extension Launcher {
  private func link(_ row: ResultRow) -> Quicklink? {
    state.links.index.entries[row.id]?.item
  }

  // Only an exact shortcode or deliberate navigation opts into Space.
  private func offerParameterShortcut(for row: ResultRow) {
    guard let entry = state.links.index.entries[row.id], let template = entry.template,
      !template.arguments.isEmpty
    else {
      results.parameterShortcut = nil
      return
    }
    results.parameterShortcut = (search.stringValue, entry.item, template)
  }

  private func beginParameters(_ session: ParameterSession) {
    if !results.actionMode {
      previousQuery = search.stringValue
      previousIndex = results.selection.index
    }
    results.actionMode = false
    results.parameterShortcut = nil
    parameters = session
    display(session)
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
    guard isCurrent(session) else {
      if parameters === session { restoreQuery(after: session) }
      return
    }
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
      var text: String?
      if session.template.usesClipboard {
        let count = Board.current.changeCount
        let excluded = state.clipboard.config.excludes(
          NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        hide()
        guard
          Dialog.confirm(
            Strings.useClipboard,
            detail: Strings.clipboardWarning + "\n\n" + session.item.link + "\n"
              + (session.item.openWith ?? ""))
        else { return }
        guard !excluded, let value = Board.linkText(Board.current, expected: count) else {
          Dialog.message(Strings.clipboardUnavailable)
          return
        }
        text = value
      }
      guard isCurrent(session) else { return }
      let url = try session.template.url(values: session.values, clipboard: text)
      if visible { hide() }
      state.links.open(url, with: session.item.openWith, choose: session.choose, success: session.success)
    } catch {
      NSSound.beep()
      if !visible { Dialog.message(Strings.invalidLink) }
      search.placeholderString = Strings.invalidLink
    }
  }

  private func isCurrent(_ session: ParameterSession) -> Bool {
    state.links.index.entries["link:" + session.item.id]?.item == session.item
  }

  private func restoreQuery(after session: ParameterSession) {
    parameters = nil
    search.placeholderString = Strings.search
    search.stringValue = previousQuery
    // A selected default value must not leave the restored query selected.
    search.currentEditor()?.selectedRange = NSRange(location: previousQuery.utf16.count, length: 0)
    update(restoring: previousIndex, keeping: "link:" + session.item.id)
  }

  private func handleParameter(_ event: NSEvent, _ session: ParameterSession) -> Bool {
    let count = session.values.count
    switch Int(event.keyCode) {
    case kVK_Escape:
      restoreQuery(after: session)
    case kVK_Tab:
      session.index =
        (session.index + (event.modifierFlags.contains(.shift) ? count - 1 : 1)) % count
      display(session)
    case kVK_Return, kVK_ANSI_KeypadEnter: submit(session)
    case kVK_UpArrow, kVK_DownArrow:
      guard !session.argument.options.isEmpty else { return false }
      moveSelection(event, jump: false)
      search.stringValue = session.argument.options[results.selection.index]
      session.values[session.index] = search.stringValue
      search.selectText(nil)
    default: return !session.argument.options.isEmpty && !event.modifierFlags.contains(.command)
    }
    return true
  }
}

extension Launcher {
  func showHistory() {
    guard panel.contentView === backdrop, !state.shots.capturing else { return }
    if visible && results.history {
      hide()
      return
    }
    if !visible { toggle() }
    parameters = nil
    results.storage = state.storage
    results.history = true
    results.actionMode = false
    search.placeholderString = Strings.clipboard
    search.stringValue = ""
    update()
    panel.makeFirstResponder(search)
  }

  private func selectedClip() -> Clip? {
    let id = results.actionMode ? actionTarget?.id : results.current?.id
    return state.clipboard.entries.first { $0.id == id }
  }

  private func updateHistory(_ query: String, restoring index: Int, keeping id: String?) {
    side.clear(whileFiltering: results.showsFilters && results.preview == nil)
    let model = state.clipboard
    results.message = model.message ?? (model.config.paused ? Strings.pause : nil)
    if results.actionMode, let clip = selectedClip() {
      let menu = ClipAction.available(clip).map { $0.row(for: clip) }
      results.rows = query.isEmpty ? menu : Fuzzy.search(menu, query: query)
    } else {
      let filter = results.filter
      let entries = model.entries
      let recognize = model.config.recognize
      let work = Task.detached(priority: .userInitiated) {
        filter.rows(entries, query: query, recognize: recognize)
      }
      let token = request
      searchTask = work
      Task {
        let rows = await work.value
        guard token == request else { return }
        searchTask = nil
        let kept = results.applyHistory(rows, entries: entries, restoring: index, keeping: id)
        layout()
        if pendingEnter != nil && !rows.isEmpty && (id == nil || kept) { execute(results.selection.index) }
      }
      return
    }
    layout()
  }

  private func finishRename(_ clip: Clip, save: Bool) {
    let name = search.stringValue
    renaming = nil
    search.stringValue = previousQuery
    search.placeholderString = Strings.clipboard
    if save {
      state.writes.submit { [state] in
        await state.clipboard.mutate(.rename, clip: clip, name: name)
      }
    }
    update(restoring: previousIndex)
  }

  private func historyKey(_ event: NSEvent) -> Bool {
    let code = Int(event.keyCode)
    if let clip = renaming {
      if code == kVK_Escape || code == kVK_Return {
        finishRename(clip, save: code == kVK_Return)
        return true
      }
      return false
    }
    if results.preview != nil && (code == kVK_Escape || code == kVK_ANSI_Y) {
      results.preview = nil
      layout()
      return true
    }
    guard !results.actionMode, event.modifierFlags.contains(.command) else { return false }
    if event.type == .keyDown,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .option],
      let index = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4].firstIndex(of: code),
      let editor = search.currentEditor(), editor === panel.firstResponder
    {
      results.filterChanged?(HistoryFilter.allCases[index])
      return true
    }
    if code == kVK_ANSI_F {
      results.filterChanged?(results.filter.next)
      return true
    }
    if searchTask != nil && code == kVK_Return {
      NSSound.beep()
      return true
    }
    guard let clip = selectedClip(), searchTask == nil else { return false }
    switch code {
    case kVK_Return: clipAction(.copy, clip)
    case kVK_ANSI_E: clipAction(.rename, clip)
    case kVK_ANSI_Period: clipAction(.pin, clip)
    case kVK_ANSI_X: clipAction(event.modifierFlags.contains(.shift) ? .clear : .delete, clip)
    case kVK_ANSI_Y:
      results.preview = clip
      layout()
    default: return false
    }
    return true
  }

  private func clipAction(_ action: ClipAction, _ clip: Clip) {
    let token = generation
    let searchID = request
    if [.openFiles, .reveal, .saveImage, .copyPNG, .copyText, .copyQR].contains(action) {
      hide()
      state.clipboard.media(action, clip: clip)
      return
    }
    if [.paste, .plain, .copy].contains(action) {
      Task {
        await state.clipboard.send(
          clip, action: action, front: front, dismiss: { self.hide() },
          active: {
            self.visible && self.generation == token && self.panel.isKeyWindow
              && self.request == searchID && self.selectedClip()?.id == clip.id
          })
      }
      return
    }
    if results.actionMode {
      leaveActions()
    } else {
      previousQuery = search.stringValue
      previousIndex = results.selection.index
    }
    if action == .rename {
      side.clear()
      renaming = clip
      search.placeholderString = Strings.rename
      search.stringValue = clip.name
      search.selectText(nil)
      return
    }
    if action == .clear {
      confirming = true
      let approved = Dialog.confirm(Strings.deleteAll, detail: Strings.deleteWarning)
      confirming = false
      panel.makeKeyAndOrderFront(nil)
      panel.makeFirstResponder(search)
      if !approved { return }
    }
    state.writes.submit { [state] in await state.clipboard.mutate(action, clip: clip) }
  }
}

extension Launcher {
  func measure(_ store: Storage) async throws {
    let actual = state.catalog.apps
    let board = Board.current
    try await state.clipboard.start(store, front: front, board: board)
    state.catalog.apps = (0..<1000).map { i in
      let name = String(format: "Sample %04d", i)
      return IndexedApp(
        id: "org.example.sample\(i)", name: name, version: "1",
        url: Bundle.main.bundleURL, terms: [name.lowercased()])
    }
    func now() -> Double { ProcessInfo.processInfo.systemUptime }
    var launch: [Double] = []
    var searchTimes: [Double] = []
    var inputTimes: [Double] = []
    var resultTimes: [Double] = []
    var displayTimes: [Double] = []
    var closeTimes: [Double] = []
    for i in 0..<110 {
      let start = now()
      CarbonRegistry.shared.action?("launcher")
      precondition(visible && search.currentEditor() != nil)
      let ready = now()
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ready,
        windowNumber: panel.windowNumber, context: nil, characters: "s",
        charactersIgnoringModifiers: "s",
        isARepeat: false, keyCode: UInt16(kVK_ANSI_S))!
      panel.sendEvent(event)
      let sent = now()
      precondition(search.stringValue == "s")
      while searchTask != nil { await Task.yield() }
      precondition(results.rows.count >= 1000)
      let matched = now()
      panel.displayIfNeeded()
      let done = now()
      if i >= 10 {
        launch.append((ready - start) * 1000)
        searchTimes.append((done - ready) * 1000)
        inputTimes.append((sent - ready) * 1000)
        resultTimes.append((matched - sent) * 1000)
        displayTimes.append((done - matched) * 1000)
      }
      hide()
      if i >= 10 { closeTimes.append((now() - done) * 1000) }
      try await Task.sleep(for: .milliseconds(25))
      if i >= 10 && (i + 1) % 10 == 0 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
          MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
          $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
          }
        }
        if status == KERN_SUCCESS { print("RSS MiB \(i-9): \(info.resident_size/1_048_576)") }
      }
    }
    print(
      "100 cycles, open p95 ms: \(launch.sorted()[94]), search p95 ms: \(searchTimes.sorted()[94])")
    print(
      "P95 ms: input \(inputTimes.sorted()[94]), results \(resultTimes.sorted()[94]), display \(displayTimes.sorted()[94]), close \(closeTimes.sorted()[94])"
    )
    state.catalog.apps = actual
    try await checkClipboard(board)
    state.catalog.start()
    try await Task.sleep(for: .seconds(2))
    let idle = clock()
    let idleStart = now()
    try await Task.sleep(for: .seconds(60))
    print("Idle CPU %: \(100*Double(clock()-idle)/Double(CLOCKS_PER_SEC)/(now()-idleStart))")
  }
}

extension Launcher {
  func checkClipboard(_ board: NSPasteboard) async throws {
    for i in 1...3 {
      if !visible { showHistory() }
      let sample = "Flit benchmark \(i)"
      let start = ProcessInfo.processInfo.systemUptime
      board.clearContents()
      precondition(board.setString(sample, forType: .string))
      while results.rows.first?.title != sample && ProcessInfo.processInfo.systemUptime - start < 2
      {
        try await Task.sleep(for: .milliseconds(5))
      }
      let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
      print(
        "Clipboard \(i): panel=\(visible), history=\(results.history), stored=\(state.clipboard.entries.count), match=\(results.rows.first?.title == sample), ms=\(ms)"
      )
      if results.rows.first?.title != sample {
        print(
          "Secure input: \(IsSecureEventInputEnabled()), excluded: \(state.clipboard.config.excludes(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)), paused: \(state.clipboard.config.paused)"
        )
      }
    }
    hide()
  }

  private func checkSidePreview(_ board: NSPasteboard, togglePreview: NSEvent) async throws {
    guard board !== NSPasteboard.general else { throw HistoryError.removed }
    func send(_ code: Int) throws {
      let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: UInt16(code))!
      guard handle(key) else { throw HistoryError.removed }
    }
    var samples: [Data] = []
    for (w, h) in [(1200, 600), (480, 960)] {
      let context = try ShotImage.bitmap(w, h)
      context.setFillColor(red: 0.12, green: w > h ? 0.55 : 0.25, blue: 0.85, alpha: 1)
      let rect = CGRect(x: 0, y: 0, width: w, height: h)
      context.fill(rect)
      context.setStrokeColor(gray: 1, alpha: 1)
      context.stroke(rect.insetBy(dx: 16, dy: 16), width: 10)
      context.setFillColor(red: 1, green: 0.74, blue: 0.14, alpha: 1)
      context.fillEllipse(in: CGRect(x: rect.midX - 160, y: rect.midY - 160, width: 320, height: 320))
      guard let cg = context.makeImage(),
        let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
      else { throw HistoryError.removed }
      samples.append(data)
      try ScreenshotController.copy(data)
      try await Task.sleep(for: .milliseconds(500))
    }
    results.filterChanged?(.image)
    try await Task.sleep(for: .milliseconds(350))
    guard results.rows.count == 3 else { throw HistoryError.removed }
    guard let screen = panel.screen,
      SidePreview.frame(beside: panel.frame, in: screen.visibleFrame) != nil
    else {
      guard side.displayed == nil, handle(togglePreview), results.preview != nil,
        handle(togglePreview) else { throw HistoryError.removed }
      print("PASS: narrow screen fallback to Command-Y")
      return
    }
    var frame = panel.frame
    let first = results.rows[0].id
    let second = results.rows[1].id
    let point = CGPoint(x: -50000, y: -50000)
    func verify(_ id: String, name: String) throws {
      guard side.displayed == id, panel.frame == frame, panel.isKeyWindow,
        search.currentEditor() != nil, results.current?.id == first,
        let child = panel.childWindows?.first(where: { $0.frame.width == 320 }),
        child.isVisible, !child.canBecomeKey, child.ignoresMouseEvents,
        let view = child.contentView else { throw HistoryError.removed }
      if let dir = ProcessInfo.processInfo.environment["FLIT_MODE_PREVIEW"],
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: dir).appending(path: name + ".png"))
      }
    }
    try verify(first, name: "portrait")
    let appearance = panel.appearance
    panel.appearance = NSAppearance(named: .darkAqua)
    refreshSide()
    try await Task.sleep(for: .milliseconds(150))
    try verify(first, name: "dark")
    panel.appearance = appearance
    refreshSide()
    side.hover(second, inside: true, at: point)
    try await Task.sleep(for: .milliseconds(100))
    guard side.displayed == first else { throw HistoryError.removed }
    try await Task.sleep(for: .milliseconds(400))
    try verify(second, name: "landscape")
    side.hover(second, inside: false, at: point)
    try await Task.sleep(for: .milliseconds(200))
    try verify(first, name: "restored")
    side.hover(second, inside: true, at: point)
    for _ in 0..<6 { try send(kVK_DownArrow); try send(kVK_UpArrow) }
    side.hover(second, inside: true, at: NSEvent.mouseLocation)
    try await Task.sleep(for: .milliseconds(450))
    try verify(first, name: "keyboard")
    guard handle(togglePreview), results.preview?.id == first, side.displayed == nil,
      handle(togglePreview) else { throw HistoryError.removed }
    side.hover(second, inside: true, at: point)
    results.filterChanged?(.text)
    try await Task.sleep(for: .milliseconds(400))
    guard side.displayed == nil, results.current?.clipImage == false else { throw HistoryError.removed }
    results.filterChanged?(.image)
    try await Task.sleep(for: .milliseconds(300))
    try send(kVK_DownArrow)
    try send(kVK_DownArrow)
    guard let last = selectedClip(), last.id != first, last.id != second else { throw HistoryError.removed }
    await state.clipboard.mutate(.delete, clip: last)
    try await Task.sleep(for: .milliseconds(300))
    frame = panel.frame
    guard results.rows.count == 2, side.displayed == second else { throw HistoryError.removed }
    try send(kVK_UpArrow)
    try await Task.sleep(for: .milliseconds(250))
    guard side.displayed == first else { throw HistoryError.removed }
    side.hover(second, inside: true, at: point)
    try await Task.sleep(for: .milliseconds(500))
    try verify(second, name: "before-return")
    board.clearContents()
    try send(kVK_Return)
    try await Task.sleep(for: .milliseconds(300))
    guard !visible, side.displayed == nil, board.data(forType: .png) == samples.last
    else { throw HistoryError.removed }
    print("PASS: side preview, hover delay, keyboard priority, focus, Command-Y and Return target")
    showHistory()
    results.filterChanged?(.image)
    for _ in 0..<100 where side.displayed != first { try await Task.sleep(for: .milliseconds(10)) }
    guard selectedClip()?.id == first, side.displayed == first else { throw HistoryError.removed }
    side.hover(second, inside: true, at: point)
    try await Task.sleep(for: .milliseconds(255))
    try send(kVK_DownArrow)
    try send(kVK_UpArrow)
    board.clearContents()
    try send(kVK_Return)
    try await Task.sleep(for: .milliseconds(300))
    guard !visible, side.displayed == nil, board.data(forType: .png) == samples.last
    else { throw HistoryError.removed }
    print("PASS: immediate keyboard paste after hovering uses the keyboard selection")
  }

  func checkHistorySelection(_ board: NSPasteboard) async throws {
    showHistory()
    defer { hide() }
    try await Task.sleep(for: .milliseconds(200))
    guard results.rows.count == 3 else { throw HistoryError.removed }
    results.selection.index = 1
    let selected = results.current?.id
    let key = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: .command,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
      context: nil, characters: "y", charactersIgnoringModifiers: "y", isARepeat: false,
      keyCode: UInt16(kVK_ANSI_Y))!
    guard handle(key), results.preview?.id == selected else { throw HistoryError.removed }
    board.clearContents()
    board.setString("New fixture", forType: .string)
    try await Task.sleep(for: .milliseconds(800))
    guard results.rows.count == 4, results.selection.index == 2,
      results.current?.id == selected, results.preview?.id == selected,
      handle(key), results.preview == nil, results.current?.id == selected
    else { throw HistoryError.removed }
    print("PASS: selection and preview follow clip identity on refresh")
    let bitmap = try ShotImage.bitmap(32, 24)
    bitmap.setFillColor(gray: 0.5, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
    guard let image = bitmap.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw HistoryError.removed }
    try ScreenshotController.copy(png)
    try await Task.sleep(for: .milliseconds(800))
    results.filterChanged?(.image)
    for _ in 0..<100 where searchTask != nil { try await Task.sleep(for: .milliseconds(10)) }
    guard board.data(forType: .png) == png, state.clipboard.entries.count == 5,
      results.rows.count == 1, results.current?.id == state.clipboard.entries.first?.id
    else { throw HistoryError.removed }
    results.filterChanged?(.files)
    hide()
    toggle()
    search.stringValue = "left half"
    update()
    for _ in 0..<100 where searchTask != nil { try await Task.sleep(for: .milliseconds(10)) }
    guard !results.showsFilters, results.rows.contains(where: { $0.id == WindowCommand.left.id })
    else { throw HistoryError.removed }
    showHistory()
    guard results.showsFilters, results.filter == .all else { throw HistoryError.removed }
    try await checkSidePreview(board, togglePreview: key)
    print("PASS: copied screenshot recorded once, history filters isolated from launcher")
  }

  func renderTest(settingsWindow: NSWindow) async throws {
    func render(_ view: NSView, name: String) async throws {
      view.layoutSubtreeIfNeeded()
      guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        throw HistoryError.removed
      }
      view.cacheDisplay(in: view.bounds, to: rep)
      let path = URL(fileURLWithPath: "build").appending(path: name + ".png")
      try rep.representation(using: .png, properties: [:])?.write(to: path)
      // Allow the window server to present this state before advancing the fixture.
      try await Task.sleep(for: .milliseconds(220))
    }
    try await Task.sleep(for: .milliseconds(300))
    for (appearance, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
      settingsWindow.appearance = NSAppearance(named: appearance)
      try await Task.sleep(for: .milliseconds(250))
      try await render(settingsWindow.contentView!, name: "settings" + suffix)
    }
    for page in SettingsPage.allCases where page != .general {
      state.settingsPage = page
      try await Task.sleep(for: .milliseconds(300))
      try await render(settingsWindow.contentView!, name: "settings-" + String(describing: page))
    }
    state.settingsPage = .general
    let sample = try await Task.detached {
      let ctx = try ShotImage.bitmap(1280, 720)
      ctx.setFillColor(CGColor(red: 0.13, green: 0.35, blue: 0.8, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
      guard let cg = ctx.makeImage() else { throw HistoryError.removed }
      return try ShotImage(cg)
    }.value
    let testWindow = settingsWindow.windowNumber
    print("Screen access: \(CGPreflightScreenCaptureAccess())")
    let editor = state.shots.prepare(sample, frame: CGRect(x: 120, y: 120, width: 960, height: 540))
    state.shots.present()
    try await Task.sleep(for: .milliseconds(200))
    guard let overlay = editor.contentView as? SelectionView else { throw HistoryError.removed }
    func send(_ type: NSEvent.EventType, _ x: Int, _ y: Int, _ clicks: Int = 1) throws {
      guard
        let event = NSEvent.mouseEvent(
          with: type, location: CGPoint(x: x, y: y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: editor.windowNumber,
          context: nil, eventNumber: 1, clickCount: clicks, pressure: 1)
      else { throw HistoryError.removed }
      editor.sendEvent(event)
    }
    try send(.leftMouseDown, 840, 465)
    try send(.leftMouseDragged, 120, 120)
    try send(.leftMouseUp, 120, 120)
    try await Task.sleep(for: .milliseconds(200))
    try send(.leftMouseDown, 250, 220)
    try send(.leftMouseDragged, 520, 340)
    try send(.leftMouseUp, 520, 340)
    try await Task.sleep(for: .milliseconds(150))
    guard overlay.state.history.marks.count == 1 else { throw HistoryError.removed }
    try await render(overlay, name: "shot-editor")
    let before = Board.current.changeCount
    try send(.leftMouseDown, 340, 250)
    try send(.leftMouseUp, 340, 250)
    try send(.leftMouseDown, 340, 250, 2)
    for _ in 0..<100 where editor.isVisible { try await Task.sleep(for: .milliseconds(30)) }
    guard !editor.isVisible, Board.current.changeCount != before,
      let data = Board.current.data(forType: .png), let bitmap = NSBitmapImageRep(data: data),
      bitmap.pixelsWide == 960, bitmap.pixelsHigh == 460,
      let red = bitmap.colorAt(x: 350, y: 246)?.usingColorSpace(.deviceRGB), red.redComponent > 0.7,
      overlay.state.history.marks.count == 1
    else { throw HistoryError.removed }
    print("PASS: inline selection, arrow and double click copied 960x460 PNG")
    if CommandLine.arguments.contains("--check-capture") {
      let content = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
      guard let fixture = content.windows.first(where: { $0.windowID == testWindow }) else {
        throw HistoryError.removed
      }
      let capture = try await Capture.snapshot(
        SCContentFilter(desktopIndependentWindow: fixture), size: fixture.frame.size)
      guard capture.original.width == Int(fixture.frame.width) else { throw HistoryError.removed }
      print("PASS: isolated ScreenCaptureKit capture")
    }
    state.links.edit(apps: state.catalog.apps)
    try await Task.sleep(for: .milliseconds(350))
    if let editor = NSApp.windows.first(where: { $0.title == Strings.createLink && $0.isVisible }),
      let view = editor.contentView
    {
      try await render(view, name: "link-editor")
    } else {
      throw HistoryError.removed
    }
    state.links.cancel()
    settingsWindow.close()
    toggle()
    try await Task.sleep(for: .milliseconds(350))
    try await render(backdrop, name: "home")
    search.stringValue = "left"
    update()
    try await Task.sleep(for: .milliseconds(350))
    for (appearance, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
      panel.appearance = NSAppearance(named: appearance)
      try await Task.sleep(for: .milliseconds(250))
      guard !material.isHidden || !solidBackground.isHidden else { throw HistoryError.removed }
      try await render(backdrop, name: "launcher" + suffix)
      applyDisplayOptions(reduceMotion: true, reduceTransparency: true, opening: true)
      guard material.isHidden, !solidBackground.isHidden, solidBackground.frame == backdrop.bounds,
        backdrop.layer?.animation(forKey: "show") == nil,
        backdrop.layer?.animation(forKey: "scale") == nil
      else { throw HistoryError.removed }
      try await Task.sleep(for: .milliseconds(100))
      try await render(backdrop, name: "launcher-reduced" + suffix)
      displayOptionsChanged()
      print("PASS: reduced transparency and motion" + suffix)
    }
    search.stringValue = "app"
    update()
    try await Task.sleep(for: .milliseconds(350))
    actions()
    try await Task.sleep(for: .milliseconds(250))
    try await render(backdrop, name: "actions")
    hide()
    if !state.clipboard.entries.isEmpty {
      showHistory()
      try await Task.sleep(for: .milliseconds(300))
      try await render(backdrop, name: "history")
      hide()
    }
  }
}

extension Launcher {
  func sendTestKey(_ code: Int, shift: Bool = false) -> Bool {
    guard let window = search.window else { return false }
    return handle(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
    )
  }

  func checkBrowser(port: UInt16) async throws {
    guard port >= 49152, Preferences.testSuite != nil else { throw LinkError.invalid }
    var link = Quicklink()
    link.name = "Flit Browser Fixture"
    link.link =
      "http://127.0.0.1:\(port)"
      + #"/check/{argument name="term"}?q={argument name="term"}&lang={argument name="lang" default="zh" options=["zh","en"]}"#
    try link.validate()
    state.links.commit([link])
    while state.links.busy { try await Task.sleep(for: .milliseconds(10)) }
    toggle()
    search.stringValue = link.name
    update()
    while searchTask != nil { try await Task.sleep(for: .milliseconds(10)) }
    guard results.current?.id == "link:" + link.id, sendTestKey(kVK_Return),
      let editor = search.currentEditor() as? NSTextView
    else { throw LinkError.invalid }
    editor.insertText("中文 &/%", replacementRange: editor.selectedRange())
    guard sendTestKey(kVK_Tab), search.stringValue == "zh", sendTestKey(kVK_DownArrow),
      search.stringValue == "en", sendTestKey(kVK_Tab, shift: true), search.stringValue == "中文 &/%",
      sendTestKey(kVK_Return), !visible
    else { throw LinkError.invalid }
    print("PASS: submitted browser quicklink")
  }
}

extension Launcher {
  /// Renders the panel on a solid background. Documentation previews and checks only.
  func renderPreview(dark: Bool) async throws -> NSBitmapImageRep {
    if anchor.isEmpty {
      // Offscreen fixtures have no presentation screen.
      anchor = CGRect(x: 0, y: 0, width: 1440, height: 900)
      layout()
    }
    let appearance = panel.appearance
    panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    applyDisplayOptions(reduceMotion: true, reduceTransparency: true, opening: false)
    backdrop.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    guard let rep = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds) else {
      throw HistoryError.removed
    }
    backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
    panel.appearance = appearance
    displayOptionsChanged()
    return rep
  }

  /// Writes the panel on a solid background. Documentation previews only.
  func writePreview(to url: URL, dark: Bool) async throws {
    let rep = try await renderPreview(dark: dark)
    try rep.representation(using: .png, properties: [:])?.write(to: url)
  }
}
