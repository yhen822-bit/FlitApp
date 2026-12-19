import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

enum ShotLayout {
  static func toolbar(_ size: CGSize, selection: CGRect, bounds: CGRect) -> CGRect {
    let area = bounds.insetBy(dx: 8, dy: 8)
    let gap: CGFloat = 12
    var x = max(area.minX, min(selection.maxX - size.width, area.maxX - size.width))
    var y = selection.minY - gap - size.height
    if y < area.minY {
      y = selection.maxY + gap
      if y + size.height > area.maxY {
        // Even a full-height selection needs a reachable bottom edge.
        y = min(area.maxY - size.height, selection.minY + gap)
        if selection.maxX + gap + size.width <= area.maxX {
          x = selection.maxX + gap
        } else if selection.minX - gap - size.width >= area.minX {
          x = selection.minX - gap - size.width
        }
      }
    }
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
  }

  static func badge(_ size: CGSize, selection: CGRect, bounds: CGRect, toolbar: CGRect?) -> CGRect {
    let gap: CGFloat = 12
    let area = bounds.insetBy(dx: 4, dy: 4)
    let x = max(area.minX, min(selection.minX, area.maxX - size.width))
    let y = min(area.maxY - size.height, max(area.minY, selection.maxY - size.height))
    let inside = CGRect(x: selection.minX + gap, y: selection.maxY - gap - size.height,
      width: size.width, height: size.height)
    var candidates = [
      CGPoint(x: x, y: selection.maxY + gap),
      CGPoint(x: x, y: selection.minY - gap - size.height),
      CGPoint(x: selection.maxX + gap, y: y),
      CGPoint(x: selection.minX - gap - size.width, y: y),
    ]
    if selection.insetBy(dx: gap, dy: gap).contains(inside) { candidates.append(inside.origin) }
    if let toolbar {
      candidates.append(CGPoint(x: x, y: toolbar.maxY + gap))
      candidates.append(CGPoint(x: x, y: toolbar.minY - gap - size.height))
    }
    for origin in candidates {
      let rect = CGRect(origin: origin, size: size)
      if area.contains(rect), toolbar?.intersects(rect) != true { return rect }
    }
    return CGRect(x: x, y: y, width: size.width, height: size.height)
  }
}

@MainActor @Observable
final class DrawingState {
  var tool = MarkTool.rectangle
  var ink = Color.red
  var width: CGFloat = 4
  var palette = false
  var scrollSizeValid = false
  var text = ""
  var history = MarkHistory()
  weak var view: SelectionView?
  func undo() {
    history.undo()
    view?.needsDisplay = true
  }
  func redo() {
    history.redo()
    view?.needsDisplay = true
  }
}

final class SelectionView: NSView {
  let image: ShotImage
  let imageFrame: CGRect
  let windows: [CGRect]
  let editing: Bool
  let state = DrawingState()
  weak var controller: ScreenshotController?
  private(set) var selection = CGRect.zero
  private var start: CGPoint?
  private var resize: SelectionResize?
  private var draft: Mark?
  private var windowMode = false
  private var exportID: UUID?
  private var toolbar: NSView?
  private(set) var hint: ShotHint? {
    didSet {
      if let oldValue { setNeedsDisplay(oldValue.frame.insetBy(dx: -2, dy: -2)) }
      if let hint { setNeedsDisplay(hint.frame.insetBy(dx: -2, dy: -2)) }
    }
  }
  private var modes: ShotModeBar?
  var scrolling: Bool { modes?.scrolling == true }
  var review = false { didSet { needsDisplay = true } }

  func setScrolling(_ enabled: Bool) {
    reset()
    modes?.scrolling = enabled
  }

  func startScroll() {
    guard scrolling, toolbar != nil, resize == nil, state.scrollSizeValid else { return }
    controller?.startScroll(self)
  }
  private var scale: CGFloat { image.bounds.width / imageFrame.width }

  init(image: ShotImage, size: CGSize, windows: [CGRect], editing: Bool, usable: CGRect? = nil) {
    self.image = image
    self.windows = windows
    self.editing = editing
    let frame = CGRect(origin: .zero, size: size)
    if editing {
      let factor = min(
        (size.width - 40) / image.bounds.width, (size.height - 160) / image.bounds.height, 1)
      let width = image.bounds.width * factor
      let height = image.bounds.height * factor
      imageFrame = CGRect(
        x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    } else {
      imageFrame = frame
    }
    super.init(frame: frame)
    state.view = self
    // Non-key panels on secondary displays also need cursor updates.
    addTrackingArea(NSTrackingArea(rect: .zero,
      options: [.activeAlways, .inVisibleRect, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited],
      owner: self, userInfo: nil))
    if editing {
      selection = imageFrame
      showTools()
    } else {
      let control = ShotModeBar(area: usable ?? bounds)
      control.select = { [weak self] enabled in self?.controller?.setScrolling(enabled) }
      addSubview(control)
      modes = control
    }
  }
  required init?(coder: NSCoder) { nil }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private func handle(at point: CGPoint) -> SelectionHandle? {
    guard !editing, toolbar != nil, controller != nil, exportID == nil else { return nil }
    return SelectionHandle.hit(point, in: selection)
  }

  func pointer(at point: CGPoint) -> NSCursor {
    if let resize { return ShotCursor.resize(resize.handle) }
    if let draft { return draft.tool == .text ? .iBeam : .crosshair }
    if let modes, !modes.isHidden, modes.frame.contains(point) {
      return modes.pointer(at: modes.convert(point, from: self))
    }
    if toolbar == nil { return ShotCursor.aim }
    if let toolbar, toolbar.frame.contains(point) {
      let hit = toolbar.hitTest(point)
      return hit is NSTextView || hit is NSTextField ? .iBeam : .arrow
    }
    if let handle = handle(at: point) { return ShotCursor.resize(handle) }
    if scrolling || !selection.contains(point) { return .arrow }
    return state.tool == .text ? .iBeam : .crosshair
  }

  func refreshPointer(at location: CGPoint) {
    guard window?.isVisible == true, controller != nil else { return }
    let point = convert(location, from: nil)
    guard resize != nil || bounds.contains(point) else { return }
    let cursor = pointer(at: point)
    if NSCursor.current !== cursor { cursor.set() }
  }

  override func cursorUpdate(with event: NSEvent) {
    refreshPointer(at: event.locationInWindow)
  }

  private func pixels(_ p: CGPoint) -> CGPoint {
    CGPoint(
      x: (p.x - imageFrame.minX) * scale,
      y: (p.y - imageFrame.minY) * image.bounds.height / imageFrame.height)
  }
  var crop: CGRect {
    if editing { return image.bounds }
    let low = pixels(selection.origin)
    let high = pixels(CGPoint(x: selection.maxX, y: selection.maxY))
    return CGRect(
      x: low.x.rounded(), y: low.y.rounded(), width: high.x.rounded() - low.x.rounded(),
      height: high.y.rounded() - low.y.rounded())
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    NSColor.black.setFill()
    bounds.fill()
    ctx.draw(image.original, in: imageFrame)
    ctx.saveGState()
    ctx.addRect(bounds)
    if !selection.isEmpty { ctx.addRect(selection) }
    ctx.setFillColor(CGColor(gray: 0, alpha: 0.26))
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
    if selection.isEmpty {
      let hint = NSAttributedString(
        string: scrolling ? Strings.scrollHint : Strings.selectHint,
        attributes: [
          .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white,
        ])
      guard let modes else { return }
      let area = modes.area
      let width = min(hint.size().width, area.width - 48)
      let height = hint.size().height
      let below = modes.frame.minY - height - 20
      let y = below >= area.minY + 12 ? below : modes.frame.maxY + 20
      guard width > 0, y + height + 12 <= area.maxY else { return }
      let rect = CGRect(
        x: min(max(area.minX + 24, modes.frame.midX - width / 2), area.maxX - 24 - width),
        y: y, width: width, height: height)
      NSColor.black.withAlphaComponent(0.62).setFill()
      NSBezierPath(roundedRect: rect.insetBy(dx: -16, dy: -9), xRadius: 18, yRadius: 18).fill()
      hint.draw(with: rect, options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
      return
    }
    ctx.saveGState()
    ctx.clip(to: selection)
    ctx.translateBy(x: imageFrame.minX, y: imageFrame.minY)
    ctx.scaleBy(x: 1 / scale, y: imageFrame.height / image.bounds.height)
    for mark in state.history.marks { mark.draw(in: ctx, image: image) }
    draft?.draw(in: ctx, image: image)
    ctx.restoreGState()
    ctx.setStrokeColor(NSColor.systemBlue.cgColor)
    ctx.stroke(selection.insetBy(dx: -0.75, dy: -0.75)
      .intersection(bounds.insetBy(dx: 0.75, dy: 0.75)), width: 1.5)
    if !editing, toolbar != nil {
      SelectionHandle.draw(in: ctx, selection: selection, bounds: bounds, active: resize?.handle)
    }
    var label = "\(Int(crop.width)) × \(Int(crop.height))"
    if toolbar != nil {
      if !scrolling { label += "  ·  " + (review ? Strings.scrollReview : Strings.doubleCopy) }
      else if !state.scrollSizeValid { label += "  ·  " + Strings.scrollMinimum }
    }
    let badge = NSAttributedString(
      string: label,
      attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.white,
      ])
    let size = CGSize(width: min(bounds.width - 8, ceil(badge.size().width) + 14),
      height: ceil(badge.size().height) + 8)
    let rect = ShotLayout.badge(size, selection: selection, bounds: bounds, toolbar: toolbar?.frame)
    NSColor.black.withAlphaComponent(0.7).setFill()
    NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
    badge.draw(with: rect.insetBy(dx: 7, dy: 4), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])
    hint?.draw()
  }

  func updateHint(at location: CGPoint?) {
    var next: ShotHint?
    if let location, let toolbar, toolbar.frame.contains(convert(location, from: nil)) {
      func anchor(in view: NSView) -> ShotHintAnchor? {
        // SwiftUI can place anchors outside a non-clipping glass wrapper.
        guard !view.isHidden else { return nil }
        if let tag = view as? ShotHintAnchor {
          return tag.bounds.contains(tag.convert(location, from: nil)) ? tag : nil
        }
        for child in view.subviews {
          if let tag = anchor(in: child) { return tag }
        }
        return nil
      }
      if let tag = anchor(in: toolbar) {
        next = ShotHint(tag.label, x: convert(tag.bounds, from: tag).midX,
          toolbar: toolbar.frame, bounds: bounds)
      }
    }
    if hint != next { hint = next }
  }

  override func mouseExited(with event: NSEvent) { updateHint(at: nil) }

  func reset() {
    hint = nil
    exportID = nil
    state.palette = false
    toolbar?.removeFromSuperview()
    toolbar = nil
    modes?.isHidden = false
    selection = .zero
    state.history = MarkHistory()
    draft = nil
    start = nil
    resize = nil
    windowMode = false
    needsDisplay = true
  }

  private func showTools() {
    modes?.isHidden = true
    let host = NSHostingView(rootView: ShotToolbar(state: state))
    host.sizingOptions = []
    toolbar = host
    addSubview(host)
    positionTools()
    needsDisplay = true
  }
  func positionTools() {
    hint = nil
    if scrolling {
      state.scrollSizeValid = (try? ScrollTarget.local(selection, size: bounds.size)) != nil
    }
    let size = CGSize(
      width: min(scrolling ? 288 : 619, bounds.width - 16), height: state.tool == .text || state.palette ? 84 : 48)
    toolbar?.frame = ShotLayout.toolbar(size, selection: selection, bounds: bounds)
    needsDisplay = true
  }

  override func mouseMoved(with event: NSEvent) {
    refreshPointer(at: event.locationInWindow)
    guard windowMode else { return }
    hoverWindow(convert(event.locationInWindow, from: nil))
  }
  private func hoverWindow(_ point: CGPoint) {
    select(windows.first { $0.contains(point) } ?? bounds)
  }

  private func select(_ rect: CGRect) {
    let clipped = rect.intersection(bounds)
    selection = scrolling ? ScrollTarget.aligned(clipped) : clipped
    needsDisplay = true
  }

  override func mouseDown(with event: NSEvent) {
    guard exportID == nil, controller != nil else { return }
    let p = convert(event.locationInWindow, from: nil)
    guard toolbar?.frame.contains(p) != true else { return }
    controller?.choose(self)
    window?.makeFirstResponder(self)
    if toolbar == nil {
      if windowMode {
        hoverWindow(p)
        windowMode = false
        completeSelection()
      } else {
        modes?.isHidden = true
        start = p
      }
    } else if let handle = handle(at: p) {
      resize = SelectionResize(handle: handle, original: selection, press: p)
      refreshPointer(at: event.locationInWindow)
      needsDisplay = true
    } else if !scrolling && selection.contains(p) {
      if event.clickCount == 2 {
        export()
        return
      }
      draft = Mark(
        tool: state.tool, points: [pixels(p)], ink: NSColor(state.ink).cgColor,
        width: state.width * scale, text: state.text)
    }
  }
  override func mouseDragged(with event: NSEvent) {
    guard controller != nil else { return }
    let p = convert(event.locationInWindow, from: nil)
    if let resize {
      select(resize.rect(at: p, in: bounds))
      positionTools()
    } else if let start {
      select(CGRect(x: start.x, y: start.y, width: p.x - start.x, height: p.y - start.y).standardized)
    } else if let first = draft?.points.first {
      if state.tool == .pen {
        draft?.points.append(pixels(p))
      } else {
        draft?.points = [first, pixels(p)]
      }
      needsDisplay = true
    }
  }

  private func completeSelection() {
    if min(selection.width, selection.height) >= SelectionHandle.minimum { showTools() }
    else { reset() }
  }

  override func mouseUp(with event: NSEvent) {
    guard controller != nil else { return }
    if resize != nil {
      mouseDragged(with: event)
      resize = nil
    } else if start != nil {
      mouseDragged(with: event)
      start = nil
      completeSelection()
    } else if let mark = draft {
      if mark.tool == .text {
        if !mark.text.isEmpty {
          state.history.add(mark)
          state.text = ""
        }
      } else if mark.points.count > 1 {
        state.history.add(mark)
      }
      draft = nil
      needsDisplay = true
    }
  }
  func handle(_ event: NSEvent) -> Bool {
    if event.keyCode == kVK_Escape {
      controller?.finish()
      return true
    }
    guard exportID == nil, resize == nil else { return true }
    if window?.firstResponder is NSTextView { return false }
    if event.keyCode == kVK_Space && toolbar == nil && start == nil {
      windowMode.toggle()
      if windowMode { hoverWindow(convert(event.locationInWindow, from: nil)) } else { reset() }
      return true
    }
    guard toolbar != nil else { return false }
    if scrolling {
      if event.keyCode == kVK_Return { startScroll() }
      return true
    }
    if event.keyCode == kVK_Return {
      export()
      return true
    }
    if event.modifierFlags.contains(.command) {
      switch Int(event.keyCode) {
      case kVK_ANSI_C: export()
      case kVK_ANSI_S: save()
      case kVK_ANSI_Z: event.modifierFlags.contains(.shift) ? state.redo() : state.undo()
      default: return false
      }
      return true
    }
    return false
  }

  func save() {
    guard !scrolling, exportID == nil, resize == nil, controller != nil else { return }
    controller?.setHidden(true)
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = "Flit-" + String(Int(Date.now.timeIntervalSince1970)) + ".png"
    NSApp.activate()
    if panel.runModal() == .OK, let url = panel.url {
      export(.save(url))
    } else if controller != nil {
      controller?.setHidden(false)
      window?.makeKey()
    }
  }
  enum Destination: Sendable { case copy, save(URL), pin, recognize }

  func export(_ destination: Destination = .copy) {
    guard !scrolling, exportID == nil, resize == nil, controller != nil, !selection.isEmpty else { return }
    let id = UUID()
    exportID = id
    let marks = state.history.marks
    let rect = crop
    let owner = controller
    owner?.exports += 1
    Task {
      defer { owner?.exports -= 1 }
      do {
        switch destination {
        case .pin:
          let output = try await Task.detached(priority: .userInitiated) { [image] in
            try image.flattened(marks, selection: rect)
          }.value
          guard exportID == id, let controller, let window else { return }
          let frame = window.convertToScreen(convert(selection, to: nil))
          controller.completeExport()
          controller.pins.show(output, at: frame)
        case .copy, .save, .recognize:
          let data = try await Task.detached(priority: .userInitiated) { [image] in
            let data = try image.png(marks, selection: rect)
            if case .save(let url) = destination { try data.write(to: url, options: .atomic) }
            return data
          }.value
          guard exportID == id, controller != nil else { return }
          if case .recognize = destination {
            let output = try await SelectionServicesLocal.recognize(png: data)
            guard exportID == id, let controller, let window else { return }
            let frame = window.convertToScreen(convert(selection, to: nil))
            let host = controller.selectionHost
            controller.completeExport()
            host?.ocr(output.text, anchor: frame)
            return
          }
          if case .copy = destination { try ScreenshotController.copy(data) }
          controller?.completeExport()
        }
      } catch {
        guard exportID == id, controller != nil else { return }
        exportID = nil
        controller?.setHidden(true)
        Dialog.message((error as? SelectionServicesError)?.localizedDescription ?? Strings.shotFailed)
        guard controller != nil else { return }
        controller?.setHidden(false)
        window?.makeKey()
      }
    }
  }
}

private struct ShotToolbar: View {
  @Bindable var state: DrawingState
  var body: some View {
    if state.view?.scrolling == true {
      HStack {
        Button(Strings.scrollStart) { state.view?.startScroll() }
          .buttonStyle(.borderedProminent).disabled(!state.scrollSizeValid).shotHint(Strings.scrollStart)
        Button(Strings.selectAgain) { state.view?.reset() }.shotHint(Strings.selectAgain)
        Button(Strings.cancel) { state.view?.controller?.finish() }.shotHint(Strings.cancel)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .flitGlass(radius: 19)
    } else {
      markup
    }
  }

  private var markup: some View {
    VStack(spacing: 5) {
      if let view = state.view, view.bounds.width < 604 {
        ScrollView(.horizontal) { tools }.frame(height: 36)
      } else {
        tools
      }
      if state.palette {
        HStack(spacing: 16) {
          let colors: [Color] = [.red, .orange, .yellow, .green, .blue, .purple, .white, .black]
          ForEach(colors.indices, id: \.self) { index in
            let color = colors[index]
            Button {
              state.ink = color
              state.palette = false
              state.view?.positionTools()
            } label: {
              Circle().fill(color).frame(width: 20, height: 20).overlay(Circle().stroke(.secondary))
            }.buttonStyle(.plain).shotHint(Strings.shotColors[index])
          }
        }.frame(height: 30)
      } else if state.tool == .text {
        TextField(Strings.typeHere, text: $state.text).textFieldStyle(.roundedBorder)
      }
    }.padding(.horizontal, 9).frame(maxWidth: .infinity, maxHeight: .infinity)
      .flitGlass(radius: 19)
      .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
  }

  private var tools: some View {
    HStack(spacing: 3) {
      ForEach(MarkTool.allCases, id: \.self) { tool in
        icon(tool.symbol, Strings.tools[tool.rawValue], selected: state.tool == tool) {
          state.palette = false
          state.tool = tool
          state.view?.positionTools()
        }
      }
      Divider().frame(height: 18)
      Button {
        state.palette.toggle()
        state.view?.positionTools()
      } label: {
        Circle().fill(state.ink).frame(width: 17, height: 17)
          .overlay(Circle().stroke(.secondary)).frame(width: 26, height: 30).contentShape(
            Rectangle())
      }.buttonStyle(.plain).shotHint(Strings.ink)
      Slider(value: $state.width, in: 1...12, step: 1).frame(width: 58).shotHint(Strings.stroke)
      Divider().frame(height: 18)
      icon("arrow.uturn.backward", Strings.undoMark) { state.undo() }.disabled(
        state.history.marks.isEmpty)
      icon("arrow.uturn.forward", Strings.redoMark) { state.redo() }.disabled(
        state.history.undone.isEmpty)
      if state.view?.editing != true {
        icon("viewfinder", Strings.selectAgain) { state.view?.reset() }
      }
      if state.view?.controller?.selectionHost?.preferences.enabled == true {
        icon("text.viewfinder", "识别文字并打开划词工具栏") { state.view?.export(.recognize) }
      }
      icon("pin", Strings.pinShot) { state.view?.export(.pin) }
      icon("square.and.arrow.down", Strings.save) { state.view?.save() }
      icon("xmark", Strings.cancel) { state.view?.controller?.finish() }
      icon("checkmark", Strings.copy, primary: true) { state.view?.export() }
    }
  }

  private func icon(
    _ symbol: String, _ label: String, selected: Bool = false, primary: Bool = false, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 15, weight: .medium))
        .foregroundStyle(primary ? Color.white : Color.primary).frame(width: 29, height: 30)
        .background(primary ? Color.accentColor : .clear, in: Circle())
        .contentShape(Rectangle())
    }.buttonStyle(HoverButton(selected: selected))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .shotHint(label)
  }
}
