import AppKit

extension Strings {
  static let pinReset = "恢复原尺寸"
  static let pinOpacity = "不透明度"
  static let pinPass = "鼠标穿透（5 分钟）"
  static let pinRecover = "恢复所有钉图交互"
  static let pinCompare = "与最近的另一张钉图对比"
}

@MainActor
final class PinRecovery {
  private weak var item: NSMenuItem?
  private var reachable: () -> Bool = { false }

  func install(for pins: PinnedShots, in menu: NSMenu, at index: Int,
    reachable: @escaping () -> Bool) {
    pins.restoreAllInteractions()
    if let item { item.menu?.removeItem(item) }
    let entry = menu.insertItem(withTitle: Strings.pinRecover,
      action: #selector(PinnedShots.restoreAllInteractions), keyEquivalent: "", at: index)
    entry.target = pins
    entry.image = NSImage(systemSymbolName: "hand.point.up.left", accessibilityDescription: nil)
    item = entry
    self.reachable = { [weak menu, weak entry, weak pins] in
      guard let menu, let entry, let pins, entry.menu === menu, entry.target === pins,
        entry.action == #selector(PinnedShots.restoreAllInteractions),
        entry.isEnabled, !entry.isHidden, !entry.isAlternate else { return false }
      return reachable()
    }
  }

  var available: Bool { reachable() }
}

extension PinnedShots {
  func installRecovery(in status: NSStatusItem, at index: Int) {
    guard let menu = status.menu else { return }
    recovery.install(for: self, in: menu, at: index) { [weak status, weak menu] in
      guard let status, let button = status.button else { return false }
      return status.menu === menu && status.isVisible && button.isEnabled && !button.isHidden
    }
  }

  @objc func restoreAllInteractions() {
    for panel in panels { panel.restoreInteraction() }
  }

  func comparisonImages(for panel: PinPanel) -> (CGImage, CGImage)? {
    guard panels.contains(panel), let first = panel.contentView as? PinView,
      let other = panels.last(where: { $0 !== panel }),
      let second = other.contentView as? PinView else { return nil }
    return (first.image, second.image)
  }
}

extension PinPanel {
  private var interactive: Bool {
    owner?.capturing == false && !ignoresMouseEvents && contentView is PinView
  }

  func zoom(at point: CGPoint, delta: CGFloat, precise: Bool) {
    guard interactive, delta.isFinite, delta != 0, let owner else { return }
    pendingZoom += precise ? delta / 200 : delta / 10
    let old = frame
    let length = max(old.width, old.height)
    let base = max(originalSize.width, originalSize.height)
    guard base > 0, length > 0 else { return }
    let target = min(base * 8, max(min(48, base), length * exp(min(2, pendingZoom))))
    let size = CGSize(width: originalSize.width * target / base,
      height: originalSize.height * target / base)
    // Fit the size first. Clamping only the final origin preserves the pointer anchor.
    let fitted = owner.place(CGRect(origin: old.origin, size: size), near: point).size
    guard fitted != old.size else {
      if abs(pendingZoom) * length >= 1 { pendingZoom = 0 }
      return
    }
    pendingZoom = 0
    let origin = CGPoint(x: point.x - (point.x - old.minX) * fitted.width / old.width,
      y: point.y - (point.y - old.minY) * fitted.height / old.height)
    setFrame(owner.place(CGRect(origin: origin, size: fitted), near: point), display: true)
  }

  @objc private func resetSize() {
    guard interactive, let owner else { return }
    pendingZoom = 0
    let center = CGPoint(x: frame.midX, y: frame.midY)
    let rect = CGRect(x: center.x - originalSize.width / 2, y: center.y - originalSize.height / 2,
      width: originalSize.width, height: originalSize.height)
    setFrame(owner.place(rect, near: center), display: true)
  }

  @objc private func setOpacity(_ item: NSMenuItem) {
    guard interactive, (20...100).contains(item.tag) else { return }
    alphaValue = CGFloat(item.tag) / 100
  }

  @objc private func comparePins() {
    guard interactive, let owner, let pair = owner.comparisonImages(for: self) else { return }
    owner.onCompare?(pair.0, pair.1)
  }

  @objc private func compareWith(_ sender: NSMenuItem) {
    guard interactive, let owner, owner.panels.contains(self),
      let other = sender.representedObject as? PinPanel, other !== self, owner.panels.contains(other),
      let first = contentView as? PinView, let second = other.contentView as? PinView else { return }
    owner.onCompare?(first.image, second.image)
  }

  @objc private func passThrough() {
    guard interactive, owner?.recovery.available == true else { return }
    ignoresMouseEvents = true
    // A bounded lease also covers a status item obscured by the display notch.
    recoveryTask = Task { [weak self] in
      let deadline = ContinuousClock.now + .seconds(300)
      while ContinuousClock.now < deadline && self?.owner?.recovery.available == true {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
      if !Task.isCancelled { self?.restoreInteraction() }
    }
  }

  func restoreInteraction() {
    recoveryTask?.cancel()
    recoveryTask = nil
    ignoresMouseEvents = false
  }

  func controls() -> NSMenu? {
    guard interactive, let owner else { return nil }
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.addItem(withTitle: Strings.pinReset, action: #selector(resetSize), keyEquivalent: "")
      .target = self
    let opacity = NSMenu()
    for value in [100, 80, 60, 40, 20] {
      let entry = opacity.addItem(withTitle: "\(value)%", action: #selector(setOpacity(_:)),
        keyEquivalent: "")
      entry.target = self
      entry.tag = value
      entry.state = abs(alphaValue * 100 - CGFloat(value)) < 0.5 ? .on : .off
    }
    menu.addItem(withTitle: Strings.pinOpacity, action: nil, keyEquivalent: "").submenu = opacity
    if owner.onCompare != nil, owner.comparisonImages(for: self) != nil {
      menu.addItem(withTitle: Strings.pinCompare, action: #selector(comparePins),
        keyEquivalent: "").target = self
      if owner.panels.count > 2 {
        let choices = NSMenu()
        for (index, panel) in owner.panels.enumerated() where panel !== self {
          guard let image = (panel.contentView as? PinView)?.image else { continue }
          let entry = choices.addItem(withTitle: Strings.compareLabel(image, baseline: false, index: index + 1),
            action: #selector(compareWith(_:)), keyEquivalent: "")
          entry.target = self
          entry.representedObject = panel
          let scale = 48 / CGFloat(max(image.width, image.height))
          entry.image = NSImage(cgImage: image, size: CGSize(width: CGFloat(image.width) * scale,
            height: CGFloat(image.height) * scale))
        }
        menu.addItem(withTitle: Strings.compareShots, action: nil, keyEquivalent: "").submenu = choices
      }
    }
    let pass = menu.addItem(withTitle: Strings.pinPass, action: #selector(passThrough),
      keyEquivalent: "")
    pass.target = self
    pass.isEnabled = owner.recovery.available
    return menu
  }
}
