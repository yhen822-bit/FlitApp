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
  var picking = false
  var locked = false
  var sample: ShotColor?
  var rgb = false { didSet { copied = false } }
  var value: String? { rgb ? sample?.rgb : sample?.hex }
  var copied = false
  var failure: String?
  var flipped = false
  var redact: (@MainActor (SelectionView) -> Void)?
  var palette = false
  var scrollSizeValid = false
  var text = ""
  var canReadShot = false
  var readingShot = false
  var history = MarkHistory() { didSet { view?.cancelOCR() } }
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
  weak var controller: ScreenshotController? { didSet { updateOCRAvailability() } }
  private(set) var selection = CGRect.zero { didSet { cancelOCR() } }
  private var recognition: Task<Void, Never>?
  private var recognitionID: UUID?
  private var start: CGPoint?
  private var resize: SelectionResize?
  private var draft: Mark?
  private var sampleTask: Task<Void, Never>?
  private var target: CGPoint?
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
    state.redact = { $0.beginReview() }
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
    guard !state.picking, !editing, toolbar != nil, controller != nil, exportID == nil else { return nil }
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
    if state.picking { return selection.contains(point) ? .crosshair : .arrow }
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

  func updateOCRAvailability() {
    cancelOCR()
    state.canReadShot = controller?.selectionHost?.preferences.enabled == true
    if toolbar != nil { positionTools() }
  }

  func cancelOCR() {
    guard recognitionID != nil else { return }
    recognitionID = nil
    recognition?.cancel()
    recognition = nil
    state.readingShot = false
  }

  func recognizeShot() {
    if state.readingShot { cancelOCR(); return }
    guard let controller, let host = controller.selectionHost, host.preferences.enabled,
      controller.reviewing == nil,
      !scrolling, !state.picking, exportID == nil, draft == nil, resize == nil,
      toolbar != nil, !crop.isEmpty else { return }
    let region = crop, history = state.history, id = UUID(), reader = controller.readShot
    recognitionID = id
    state.readingShot = true
    hint = nil
    recognition = Task { [weak self, weak controller, weak host, image] in
      do {
        let result = try await ShotOCR.run(image: image, history: history, crop: region, reader: reader)
        guard let self, recognitionID == id else { return }
        cancelOCR()
        guard let controller, self.controller === controller, let window,
          state.history.revision == history.revision, crop == region,
          let host, controller.selectionHost === host, host.preferences.enabled else { return }
        let frame = window.convertToScreen(convert(selection, to: nil))
        controller.completeExport()
        host.ocr(result.text, anchor: frame, fromCapture: true)
      } catch {
        guard let self, recognitionID == id, self.controller != nil else { return }
        cancelOCR()
        hint = ShotHint(SelectionServicesError.ocr.localizedDescription, x: bounds.midX,
          toolbar: toolbar?.frame ?? .zero, bounds: bounds)
      }
    }
  }

  func pick(_ enabled: Bool) {
    cancelOCR()
    guard exportID == nil, controller?.reviewing == nil, !scrolling else { return }
    state.palette = false
    state.picking = enabled
    state.flipped = false
    sample(nil)
    window?.makeFirstResponder(self)
    positionTools()
  }

  private func sample(_ point: CGPoint?, lock: Bool = false) {
    if state.picking, let point, selection.contains(point), toolbar?.frame.contains(point) != true,
      !crop.isEmpty {
      let p = pixels(point)
      let pixel = CGPoint(x: min(crop.maxX - 1, max(crop.minX, floor(p.x))),
        y: min(crop.maxY - 1, max(crop.minY, floor(p.y))))
      if target != pixel || state.locked != lock { readPixel(pixel, lock: lock) }
      return
    }
    sampleTask?.cancel()
    state.locked = false
    state.sample = nil
    state.copied = false
    state.failure = nil
    target = nil
    needsDisplay = true
  }

  private func readPixel(_ pixel: CGPoint, lock: Bool) {
    guard crop.contains(pixel) else { return }
    sampleTask?.cancel()
    target = pixel
    state.locked = lock
    if lock { state.sample = nil }
    state.copied = false
    state.failure = nil
    let masks = state.history.marks.flatMap(\.opaqueRegions)
    sampleTask = Task { [weak self, image] in
      guard !Task.isCancelled else { return }
      let result = await Task.detached(priority: .userInitiated) {
        ShotColor.sample(image.original, at: pixel, masks: masks)
      }.value
      guard !Task.isCancelled, let self else { return }
      state.sample = result
      state.failure = result == nil ? Strings.colorFailure : nil
      needsDisplay = true
    }
  }

  func copyColor() {
    guard state.picking, state.locked, let value = state.value else { return }
    state.copied = Board.write(ClipPayload(items: [], text: value), plain: true) != nil
    state.failure = state.copied ? nil : Strings.copyColorFailure
  }

  private var reviewHost: NSView?
  private var reviewTask: Task<Void, Never>?
  private(set) var reviewID: UUID?

  func beginReview(recognize: Bool = true) {
    guard let controller, controller.reviewing == nil, !state.picking, !scrolling,
      exportID == nil, resize == nil, !crop.isEmpty else { return }
    cancelOCR()
    let id = UUID(), region = crop, history = state.history
    reviewID = id
    controller.reviewing = self
    toolbar?.isHidden = true
    hint = nil
    window?.makeFirstResponder(self)
    let host = NSHostingView(rootView: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.background))
    host.sizingOptions = []
    host.frame = bounds
    addSubview(host)
    reviewHost = host
    reviewTask = Task { [weak self, image] in
      do {
        let source = try await Task.detached(priority: .userInitiated) {
          try image.flattened(history.marks, selection: region)
        }.value
        guard let self, reviewID == id, !Task.isCancelled else { return }
        let content = ShotRedactionReview(ShotRedaction(source: source), recognize: recognize) {
          [weak self] result in
          self?.finishReview(result, id: id, region: region, revision: history.revision)
        }
        let panel = NSHostingView(rootView: GeometryReader { proxy in
          if proxy.size.width < 360 || proxy.size.height < 250 {
            ScrollView([.horizontal, .vertical]) {
              content.frame(width: max(360, proxy.size.width), height: max(250, proxy.size.height))
            }
          } else {
            content
          }
        }.background(.background))
        panel.sizingOptions = []
        panel.frame = bounds
        reviewHost?.removeFromSuperview()
        reviewHost = panel
        addSubview(panel)
      } catch {
        guard let self, reviewID == id else { return }
        dismissReview()
        hint = ShotHint(Strings.shotFailed, x: bounds.midX, toolbar: toolbar?.frame ?? .zero, bounds: bounds)
      }
    }
  }

  func finishReview(_ result: ShotRedaction.Result?, id: UUID, region: CGRect, revision: UUID) {
    guard reviewID == id else { return }
    defer { dismissReview() }
    guard controller?.reviewing === self, let result, state.history.revision == revision,
      crop == region, result.image.width == Int(region.width), result.image.height == Int(region.height)
    else { return }
    applyRedactions(result.masks.map { $0.offsetBy(dx: region.minX, dy: region.minY) }, for: region)
  }

  func dismissReview() {
    guard reviewID != nil else { return }
    reviewID = nil
    reviewTask?.cancel()
    reviewTask = nil
    reviewHost?.removeFromSuperview()
    reviewHost = nil
    toolbar?.isHidden = false
    if controller?.reviewing === self { controller?.reviewing = nil }
    window?.makeFirstResponder(self)
    needsDisplay = true
  }

  func applyRedactions(_ regions: [CGRect], for expectedCrop: CGRect) {
    guard controller != nil, exportID == nil, crop == expectedCrop, !scrolling else { return }
    state.history.redact(regions, within: crop)
    needsDisplay = true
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
    image.annotate(state.history.marks, in: ctx, draft: draft)
    ctx.restoreGState()
    ctx.setStrokeColor(NSColor.systemBlue.cgColor)
    ctx.stroke(selection.insetBy(dx: -0.75, dy: -0.75)
      .intersection(bounds.insetBy(dx: 0.75, dy: 0.75)), width: 1.5)
    if state.picking {
      if let target, let sample = state.sample, let toolbar {
        let p = CGPoint(x: imageFrame.minX + (target.x + 0.5) / scale,
          y: imageFrame.minY + (target.y + 0.5) * imageFrame.height / image.bounds.height)
        if let frame = ShotColor.placement(at: p, bounds: bounds, bar: toolbar.frame) {
          sample.draw(in: ctx, frame: frame)
        }
        let ring = CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        ctx.setLineWidth(3)
        ctx.strokeEllipse(in: ring)
        ctx.setStrokeColor(gray: 1, alpha: 1)
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: ring)
      }
      hint?.draw()
      return
    }
    if !editing, toolbar != nil {
      SelectionHandle.draw(in: ctx, selection: selection, bounds: bounds, active: resize?.handle)
    }
    var label = "\(Int(crop.width)) × \(Int(crop.height))"
    if toolbar != nil {
      if !scrolling && state.tool == .number { label += "  ·  " + Strings.placeNumber }
      else if !scrolling { label += "  ·  " + (review ? Strings.scrollReview : Strings.doubleCopy) }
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
    if state.picking, !state.locked, let location {
      sample(convert(location, from: nil))
    }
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

  override func mouseExited(with event: NSEvent) {
    updateHint(at: nil)
    if state.picking && !state.locked { sample(nil) }
  }

  func reset() {
    dismissReview()
    hint = nil
    exportID = nil
    state.picking = false
    sample(nil)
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
    let width: CGFloat = scrolling ? 288 : state.picking ? 510 : state.canReadShot ? 720 : 684
    let expanded = state.picking ? bounds.width < 526 : state.tool == .text || state.palette
    let size = CGSize(width: min(width, bounds.width - 16), height: expanded ? 84 : 48)
    var frame = ShotLayout.toolbar(size, selection: selection, bounds: bounds)
    if state.picking && state.flipped {
      frame.origin.y = frame.midY < bounds.midY ? bounds.maxY - size.height - 8 : 8
    }
    toolbar?.frame = frame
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
    guard exportID == nil, controller != nil, controller?.reviewing == nil else { return }
    let p = convert(event.locationInWindow, from: nil)
    guard toolbar?.frame.contains(p) != true else { return }
    cancelOCR()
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
    } else if state.picking {
      sample(p, lock: true)
    } else if let handle = handle(at: p) {
      resize = SelectionResize(handle: handle, original: selection, press: p)
      refreshPointer(at: event.locationInWindow)
      needsDisplay = true
    } else if !scrolling && selection.contains(p) {
      if state.tool == .number {
        state.history.add(Mark(tool: .number, points: [pixels(p)], ink: NSColor(state.ink).cgColor,
          width: (2 + state.width / 2) * scale))
        needsDisplay = true
        return
      }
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
    if state.picking {
      switch Int(event.keyCode) {
      case kVK_Escape: pick(false)
      case kVK_ANSI_C where event.modifierFlags.contains(.command): copyColor()
      case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
        if var p = target {
          if event.keyCode == kVK_LeftArrow { p.x -= 1 }
          if event.keyCode == kVK_RightArrow { p.x += 1 }
          if event.keyCode == kVK_UpArrow { p.y += 1 }
          if event.keyCode == kVK_DownArrow { p.y -= 1 }
          readPixel(p, lock: true)
        }
      default: break
      }
      return true
    }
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
    guard controller?.reviewing == nil, !state.picking, !scrolling, exportID == nil, resize == nil, controller != nil else { return }
    cancelOCR()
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
    guard controller?.reviewing == nil, !state.picking, !scrolling, exportID == nil, resize == nil, controller != nil, !selection.isEmpty else { return }
    if case .recognize = destination { recognizeShot(); return }
    cancelOCR()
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
        case .recognize: return  // Handled before starting an image export.
        case .pin:
          let output = try await Task.detached(priority: .userInitiated) { [image] in
            try image.flattened(marks, selection: rect)
          }.value
          guard exportID == id, let controller, let window else { return }
          let frame = window.convertToScreen(convert(selection, to: nil))
          controller.completeExport()
          controller.pins.show(output, at: frame)
        case .copy, .save:
          let data = try await Task.detached(priority: .userInitiated) { [image] in
            let data = try image.png(marks, selection: rect)
            if case .save(let url) = destination { try data.write(to: url, options: .atomic) }
            return data
          }.value
          guard exportID == id, controller != nil else { return }
          if case .copy = destination { try ScreenshotController.copy(data) }
          controller?.completeExport()
        }
      } catch {
        guard exportID == id, controller != nil else { return }
        exportID = nil
        controller?.setHidden(true)
        Dialog.message(Strings.shotFailed)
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
    } else if state.picking {
      ViewThatFits(in: .horizontal) {
        HStack { formats; reading; colorActions }.fixedSize()
        VStack { reading; HStack { formats; colorActions } }
      }.frame(maxWidth: .infinity, maxHeight: .infinity).flitGlass(radius: 19)
    } else {
      markup
    }
  }

  private var formats: some View {
    Picker("sRGB", selection: $state.rgb) {
      Text("HEX").tag(false)
      Text("RGB").tag(true)
    }.labelsHidden().pickerStyle(.segmented).frame(width: 108)
  }

  private var reading: some View {
    Text(state.failure ?? state.value ?? Strings.lockColor)
      .font(.system(size: 12, design: .monospaced)).frame(width: 152)
  }

  private var colorActions: some View {
    HStack(spacing: 4) {
      Button(state.copied ? Strings.copiedColor : Strings.copyColor) { state.view?.copyColor() }
        .buttonStyle(.borderedProminent).disabled(!state.locked || state.value == nil)
      icon("arrow.up.arrow.down", Strings.moveColorBar) {
        state.flipped.toggle()
        state.view?.positionTools()
      }
      icon("xmark", Strings.exitColor) { state.view?.pick(false) }
    }
  }

  private var markup: some View {
    VStack(spacing: 5) {
      HStack(spacing: 3) {
        if state.canReadShot {
          icon(state.readingShot ? "stop.circle" : "text.viewfinder",
            state.readingShot ? Strings.stopReadingShot : Strings.readShot,
            selected: state.readingShot) { state.view?.export(.recognize) }
        }
        if let view = state.view, view.bounds.width < (state.canReadShot ? 736 : 700) {
          ScrollView(.horizontal) { tools }.frame(height: 36)
        } else {
          tools
        }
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
      icon("eyedropper", Strings.sampleColor) { state.view?.pick(true) }
      if let redact = state.redact, let view = state.view {
        icon("shield.lefthalf.filled", Strings.redactShot) { redact(view) }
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
      Slider(value: $state.width, in: 1...12, step: 1).frame(width: 58).shotHint(state.tool == .number ? Strings.numberSize : Strings.stroke)
      Divider().frame(height: 18)
      icon("arrow.uturn.backward", Strings.undoMark) { state.undo() }.disabled(
        state.history.marks.isEmpty)
      icon("arrow.uturn.forward", Strings.redoMark) { state.redo() }.disabled(
        state.history.undone.isEmpty)
      if state.view?.editing != true {
        icon("viewfinder", Strings.selectAgain) { state.view?.reset() }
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
