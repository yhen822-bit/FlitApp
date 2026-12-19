import AppKit

@MainActor
final class AwakeMenu: NSObject {
  let root = NSMenuItem(title: AwakeRequest.start, action: nil, keyEquivalent: "")
  private let session: AwakeSession
  private let menu = NSMenu()
  private let warning = NSMenuItem()
  private let stop = NSMenuItem()
  private var modes: [NSMenuItem] = []
  private var timer: Timer?
  private weak var button: NSStatusBarButton?

  init(_ session: AwakeSession, button: NSStatusBarButton? = nil) {
    self.session = session
    self.button = button
    super.init()
    root.submenu = menu
    menu.autoenablesItems = false
    menu.addItem(warning)
    warning.isEnabled = false
    for mode in AwakeMode.allCases {
      let item = menu.addItem(withTitle: mode.title, action: #selector(selectMode), keyEquivalent: "")
      item.target = self
      modes.append(item)
    }
    menu.addItem(.separator())
    for (minutes, title) in [(30, "30 分钟"), (120, "2 小时"), (0, AwakeRequest.manualTitle)] {
      let item = menu.addItem(withTitle: title, action: #selector(start), keyEquivalent: "")
      item.tag = minutes
      item.target = self
    }
    menu.addItem(.separator())
    stop.title = AwakeRequest.end
    stop.action = #selector(end)
    stop.target = self
    menu.addItem(stop)
    session.changed = { [weak self] in self?.render() }
    for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
      NotificationCenter.default.addObserver(self, selector: #selector(tick), name: name, object: nil)
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(tick), name: NSWorkspace.didWakeNotification, object: nil)
    render()
  }

  @objc private func tick(_ sender: Any) { session.refresh() }
  @objc private func selectMode(_ sender: NSMenuItem) {
    if let i = modes.firstIndex(of: sender) { session.select(AwakeMode.allCases[i]) }
  }
  @objc private func start(_ sender: NSMenuItem) {
    session.run(sender.tag == 0 ? .manual : .minutes(sender.tag))
  }
  @objc private func end(_ sender: NSMenuItem) { session.run(.stop) }

  private func render() {
    let status = session.status
    root.title = session.error == nil ? status : "⚠ " + status
    let icon = session.active ? "cup.and.saucer.fill" : "cup.and.saucer"
    root.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
    button?.image = NSImage(systemSymbolName: session.active ? icon : "bolt.fill", accessibilityDescription: "Flit")
    button?.toolTip = session.active ? status + " · " + session.mode.title : "Flit"
    warning.title = session.error ?? ""
    warning.isHidden = session.error == nil
    stop.isEnabled = session.active
    for (item, mode) in zip(modes, AwakeMode.allCases) {
      item.state = session.mode == mode ? .on : .off
    }
    if session.timed && timer == nil {
      let timer = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    } else if !session.timed {
      timer?.invalidate()
      timer = nil
    }
  }
}
