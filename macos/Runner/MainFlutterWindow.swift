import CoreLocation
import CoreWLAN
import Cocoa
import FlutterMacOS
import Network
import ServiceManagement
import SystemConfiguration
import WebKit
import SwiftUI

// Flutter 3.47.4 включает BGRA10_XR (8 байт/пиксель) на macOS автоматически.
// Walone рисует sRGB; используем BGRA8, сохраняя Impeller и нативное разрешение.
// Это внутренний selector FlutterDartProject: проверять при обновлении Flutter.
class WaloneDartProject: FlutterDartProject {
  // Flutter ищет ICU в bundle динамического класса; наш подкласс живёт в Runner.
  // Данные Unicode остаются ресурсом FlutterMacOS.framework.
  @objc var ICUDataPath: String? {
    Bundle(for: FlutterDartProject.self).path(forResource: "icudtl", ofType: "dat")
  }

  @objc var enableWideGamut: Bool {
    Bundle.main.object(forInfoDictionaryKey: "WaloneEnableWideGamut") as? Bool ?? false
  }
}

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    desktopBridge?.hide()
    return false
  }

  deinit {
    if let observer = appearanceObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
  }

  private var appearanceObserver: NSObjectProtocol?
  private var keyboardBridge: KeyboardBridge?
  private(set) var desktopBridge: DesktopBridge?
  private let wifi = WifiReader()
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController(project: WaloneDartProject())
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    styleMask.insert(.fullSizeContentView)
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    titlebarSeparatorStyle = .none

    minSize = NSSize(width: 560, height: 680)
    setContentSize(NSSize(width: 920, height: 820))
    setFrameAutosaveName("WaloneMain")
    keyboardBridge = KeyboardBridge(controller: flutterViewController)
    desktopBridge = DesktopBridge(window: self, controller: flutterViewController)

    let wifiChannel = FlutterMethodChannel(
      name: "dev.soyjanks.walone/wifi",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    wifiChannel.setMethodCallHandler { [wifi] call, result in
      guard call.method == "ssid" else {
        result(FlutterMethodNotImplemented)
        return
      }
      wifi.read(request: call.arguments as? Bool == true, result: result)
    }

    let storage = FlutterMethodChannel(
      name: "dev.soyjanks.walone/storage",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    storage.setMethodCallHandler { call, result in
      guard call.method == "availableBytes", let path = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      let attributes = try? FileManager.default.attributesOfFileSystem(forPath: path)
      result(attributes?[.systemFreeSize] as? NSNumber)
    }

    let appearance = FlutterMethodChannel(
      name: "dev.soyjanks.walone/appearance",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    appearance.setMethodCallHandler { [weak self] call, result in
      if call.method == "trayAppearance", let data = call.arguments as? [String: Any] {
        self?.desktopBridge?.configurePlayer(data)
        result(nil)
        return
      }
      guard call.method == "accessibility" else {
        result(FlutterMethodNotImplemented)
        return
      }
      var settings: [String: Any] = [
        "reduceTransparency": NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
        "increaseContrast": NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
        "windowVisible": self?.isVisible == true
      ]
      if let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
        settings["accentColor"] = Int64(0xFF000000)
          | (Int64((accent.redComponent * 255).rounded()) << 16)
          | (Int64((accent.greenComponent * 255).rounded()) << 8)
          | Int64((accent.blueComponent * 255).rounded())
      }
      // Недокументированный ключ: отсутствие и незнакомые значения означают
      // недоступность синхронизации, а не нулевую степень тонирования.
      CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
      if let raw = CFPreferencesCopyValue(
        "NSGlassTintAmount" as CFString, kCFPreferencesAnyApplication,
        kCFPreferencesCurrentUser, kCFPreferencesAnyHost
      ), CFGetTypeID(raw) == CFNumberGetTypeID(),
         let number = raw as? NSNumber {
        let tint = number.doubleValue
        if tint.isFinite && (0...1).contains(tint) {
          settings["glassTint"] = tint
        }
      }
      result(settings)
    }
    appearanceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil, queue: .main
    ) { _ in
      appearance.invokeMethod("changed", arguments: nil)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
    delegate = self
  }
}

// Системное меню и автозапуск используют то же состояние, что и Flutter-интерфейс.
class DesktopBridge: NSObject, NSMenuDelegate, NSPopoverDelegate {
  private var vkPort: UInt16?

  private static func vkInterfaces() -> [Int32] {
    let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
    let hardware = Set(interfaces.compactMap { item -> String? in
      let kind = SCNetworkInterfaceGetInterfaceType(item)
      guard kind == kSCNetworkInterfaceTypeEthernet || kind == kSCNetworkInterfaceTypeIEEE80211
      else { return nil }
      return SCNetworkInterfaceGetBSDName(item) as String?
    })
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0, let first else { return [] }
    defer { freeifaddrs(first) }
    var result = [Int32]()
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let item = entry.pointee
      guard item.ifa_addr?.pointee.sa_family == UInt8(AF_INET),
            item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
            hardware.contains(String(cString: item.ifa_name)) else { continue }
      let index = Int32(if_nametoindex(item.ifa_name))
      if index > 0 && !result.contains(index) { result.append(index) }
    }
    return result
  }

  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private let appearanceChannel: FlutterMethodChannel
  private var item: NSStatusItem?
  private(set) var trayMenu: NSMenu?
  private let player = TrayPlayerModel()
  private let panel = NSPopover()
  private var timerEntry: NSMenuItem?
  private var menuTracking = false
  private var volumeSliders: [String: NSSlider] = [:]
  private var volumeLabels: [String: NSTextField] = [:]
  private var running = false
  private var updateVersion: String?
  private var updateReady = false

  func setUpdateAvailable(_ version: String?, ready: Bool = false) {
    updateVersion = version
    updateReady = ready
    rebuildMenu()
    channel.invokeMethod("action", arguments: [
      "action": "updateStatus", "version": version as Any? ?? NSNull(), "ready": ready,
    ])
  }

  init(window: NSWindow, controller: FlutterViewController) {
    self.window = window
    channel = FlutterMethodChannel(name: "dev.soyjanks.walone/desktop", binaryMessenger: controller.engine.binaryMessenger)
    appearanceChannel = FlutterMethodChannel(name: "dev.soyjanks.walone/appearance", binaryMessenger: controller.engine.binaryMessenger)
    super.init()
    panel.behavior = .transient
    panel.delegate = self
    player.send = { [weak self] action, fields in
      guard let self else { return }
      if ["settings", "atmosphere", "timers", "music"].contains(action) {
        self.panel.performClose(nil)
        self.show()
      }
      var arguments = fields
      arguments["action"] = action
      self.channel.invokeMethod("action", arguments: arguments)
    }
    restoreTray()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "initialize":
        self.restoreTray()
        result(self.status())
      case "status": result(self.status())
      case "checkForUpdates":
        (NSApp.delegate as? AppDelegate)?.checkForUpdates(nil)
        result(nil)
      case "setLaunchAtLogin":
        guard let enabled = call.arguments as? Bool else {
          result(FlutterError(code: "arguments", message: "Ожидается переключатель автозапуска", details: nil)); return
        }
        if enabled {
          let status = SMAppService.mainApp.status
          if status != .enabled && status != .requiresApproval { try SMAppService.mainApp.register() }
        } else if SMAppService.mainApp.status != .notRegistered {
          try SMAppService.mainApp.unregister()
        }
        result(nil)
      case "openLoginSettings": SMAppService.openSystemSettingsLoginItems(); result(nil)
      case "restoreTray": self.restoreTray(); result(nil)
      case "hide": self.hide(); result(nil)
      case "show": self.show(); result(nil)
      case "vkInterfaces":
        result(Self.vkInterfaces())
      case "vkRelay":
        guard let args = call.arguments as? [String: Any],
              let port = args["port"] as? Int32, let index = args["index"] as? Int32,
              let confirm = args["confirm"] as? Bool,
              let address = args["address"] as? String else { result(0); return }
        result(walone_vk_relay(port, index, address, confirm ? 1 : 0))
      case "vkProxy":
        guard let port = call.arguments as? UInt16, port > 0,
              let endpoint = NWEndpoint.Port(rawValue: port) else { result(false); return }
        // desktop_webview_window создаёт WKWebView с хранилищем по умолчанию.
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: endpoint))
        proxy.allowFailover = false
        WKWebsiteDataStore.default().proxyConfigurations = [proxy]
        vkPort = port
        result(true)
      case "vkClose":
        if let port = call.arguments as? UInt16, vkPort == port {
          WKWebsiteDataStore.default().proxyConfigurations = []
          vkPort = nil
        }
        result(nil)
      case "setVkLoginVisible":
        guard let visible = call.arguments as? Bool,
              let login = NSApp.windows.first(where: { $0.title == "Вход VK — Walone" }) else {
          result(FlutterError(code: "vkWindow", message: "Окно входа VK недоступно", details: nil)); return
        }
        if visible { login.makeKeyAndOrderFront(nil) }
        else { login.orderOut(nil) }
        result(nil)
      case "setLoginWindow":
        guard let arguments = call.arguments as? [String: Any],
              let title = arguments["title"] as? String, let visible = arguments["visible"] as? Bool,
              let login = NSApp.windows.first(where: { $0.title == title }) else {
          result(FlutterError(code: "loginWindow", message: "Окно входа недоступно", details: nil)); return
        }
        if visible { login.makeKeyAndOrderFront(nil) }
        else {
          login.orderOut(nil)
          // Фоновое окно создаётся крошечным, чтобы не мелькать на экране.
          login.setContentSize(NSSize(width: 1000, height: 760))
          login.center()
        }
        result(nil)
      case "clearLogins":
        guard let arguments = call.arguments as? [String: Any], let spotify = arguments["spotify"] as? Bool else {
          result(FlutterError(code: "arguments", message: "Ожидается сервис", details: nil)); return
        }
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
          let selected = records.filter { $0.displayName.contains("spotify") == spotify }
          store.removeData(ofTypes: types, for: selected) { result(nil) }
        }
      case "quit":
        result(nil)
        // terminateLater запускает вложенный цикл AppKit; dispatch-очередь
        // не должна удерживаться во время ожидания ответа Flutter.
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
      case "updateTimerTray":
        guard let data = call.arguments as? [String: Any] else {
          result(FlutterError(code: "arguments", message: "Ожидается состояние таймера", details: nil)); return
        }
        let title = data["title"] as? String ?? ""
        let running = data["running"] as? Bool ?? false
        let rebuild = self.player.timer.isEmpty != title.isEmpty || self.player.timerRunning != running
        self.player.timer = title
        self.player.timerTime = data["panelTime"] as? String ?? title
        self.player.timerRunning = running
        let time = data["time"] as? String ?? ""
        self.item?.length = time.isEmpty ? NSStatusItem.squareLength : NSStatusItem.variableLength
        self.item?.button?.title = time.isEmpty ? "" : " " + time
        self.item?.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        self.item?.button?.toolTip = title.isEmpty ? "Walone — атмосфера работы" : title
        self.item?.button?.setAccessibilityLabel(title.isEmpty ? "Walone" : "Walone: " + title)
        if rebuild { self.rebuildMenu() }
        else { self.timerEntry?.title = title }
        result(nil)
      case "updateVolumes":
        guard let data = call.arguments as? [String: Any],
              ["master", "music", "atmosphere", "keyboard"].allSatisfy({ key in
                guard let value = data[key] as? Double else { return false }
                return value.isFinite && (0...1).contains(value)
              }) else {
          result(FlutterError(code: "arguments", message: "Ожидаются уровни громкости от 0 до 1", details: nil)); return
        }
        for key in player.volumes.keys { player.volumes[key] = data[key] as? Double }
        player.keyboardEnabled = data["keyboardEnabled"] as? Bool ?? false
        updateVolumeSliders()
        result(nil)
      case "updateTrayPanel":
        if let data = call.arguments as? [String: Any] {
          player.update(data)
          if let id = player.trackID, player.cover == nil, data["duration"] != nil {
            channel.invokeMethod("action", arguments: ["action": "trayCover", "id": id]) { [weak self] result in
              guard let self, self.player.trackID == id, let path = result as? String else { return }
              self.player.cover = NSImage(contentsOfFile: path)
            }
          }
        }
        result(nil)
      case "updatePlayerTray":
        guard let data = call.arguments as? [String: Any] else {
          result(FlutterError(code: "arguments", message: "Ожидается состояние плеера", details: nil)); return
        }
        self.player.title = data["title"] as? String ?? ""
        self.player.playing = data["playing"] as? Bool ?? false
        self.player.available = data["available"] as? Bool ?? false
        self.player.loading = data["loading"] as? Bool ?? false
        self.rebuildMenu()
        result(nil)
      case "updateMusicTray":
        let bars = call.arguments as? [Double]
        guard call.arguments == nil || call.arguments is NSNull ||
                (bars?.count == 5 && bars!.allSatisfy({ $0.isFinite && (0...1).contains($0) })) else {
          result(FlutterError(code: "arguments", message: "Ожидаются пять уровней звука", details: nil)); return
        }
        self.item?.button?.image = Self.musicTrayImage(
          NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : bars)
        result(nil)
      case "updateTray":
        guard let data = call.arguments as? [String: Any] else {
          result(FlutterError(code: "arguments", message: "Ожидается состояние трея", details: nil)); return
        }
        self.player.paused = data["paused"] as? Bool ?? false
        self.running = data["running"] as? Bool ?? false
        self.player.presets = data["presets"] as? [[String: String]] ?? []
        self.player.selectedID = data["selectedID"] as? String
        self.rebuildMenu()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    } catch {
      result(FlutterError(code: "desktop", message: error.localizedDescription, details: nil))
    }
  }

  private func status() -> [String: Any] {
    let login: String
    switch SMAppService.mainApp.status {
    case .enabled: login = "enabled"
    case .requiresApproval: login = "requiresApproval"
    case .notFound: login = "notFound"
    default: login = "disabled"
    }
    return ["login": login, "trayAvailable": item?.isVisible == true, "windowVisible": window?.isVisible == true, "timerTitle": player.timer, "trayTimer": item?.button?.title ?? "", "updateVersion": updateVersion as Any? ?? NSNull(), "updateReady": updateReady]
  }

  func restoreTray() {
    if item == nil {
      item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      item?.autosaveName = "WaloneFlutterStatusItem"
      item?.button?.image = Self.musicTrayImage(nil)
      item?.button?.imagePosition = .imageLeading
      item?.button?.target = self
      item?.button?.action = #selector(trayClicked(_:))
      item?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
      item?.button?.toolTip = "Walone — атмосфера работы"
      item?.button?.setAccessibilityLabel("Walone")
    }
    item?.isVisible = true
    rebuildMenu()
  }

  func configurePlayer(_ data: [String: Any]) {
    player.layout = TrayLayout(rawValue: data["layout"] as? String ?? "") ?? .queue
    switch data["theme"] as? String {
    case "dark": panel.appearance = NSAppearance(named: .darkAqua)
    case "light": panel.appearance = NSAppearance(named: .aqua)
    default: panel.appearance = nil
    }
    if let rgb = data["accent"] as? Int, rgb != 0xFFEBE6DA {
      player.accent = Color(red: Double(rgb >> 16 & 255) / 255,
                            green: Double(rgb >> 8 & 255) / 255,
                            blue: Double(rgb & 255) / 255)
    } else {
      player.accent = nil
    }
  }

  @objc private func trayClicked(_ button: NSStatusBarButton) {
    if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
      panel.performClose(nil)
      trayMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    } else if panel.isShown {
      panel.performClose(nil)
    } else {
      let controller = NSHostingController(rootView: TrayPlayer(model: player))
      panel.contentViewController = controller
      panel.contentSize = controller.view.fittingSize
      panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
      player.send("trayPanel", ["visible": true])
    }
  }

  func popoverDidClose(_ notification: Notification) {
    player.send("trayPanel", ["visible": false])
  }

  static func musicTrayImage(_ bars: [Double]?) -> NSImage {
    // В покое — тот же знак из пяти полос, что и на светлой клавише приложения.
    let levels: [Double] = bars ?? [2.0/12, 7.0/12, 1, 7.0/12, 2.0/12]
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ -> Bool in
      NSColor.black.set()
      for (index, level) in levels.enumerated() {
        let height: CGFloat = 3 + 12 * CGFloat(level)
        let x: CGFloat = 0.8 + CGFloat(index) * 3.5
        let rect = NSRect(x: x, y: (18 - height) / 2, width: 2.4, height: height)
        NSBezierPath(roundedRect: rect, xRadius: 1.2, yRadius: 1.2).fill()
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  func menuWillOpen(_ menu: NSMenu) { menuTracking = true }

  func menuDidClose(_ menu: NSMenu) {
    menuTracking = false
    rebuildMenu()
  }

  private func updateVolumeSliders() {
    for (key, slider) in volumeSliders {
      slider.doubleValue = player.volumes[key] ?? 0
      slider.isEnabled = key != "keyboard" || player.keyboardEnabled
      volumeLabels[key]?.stringValue = "\(Int((slider.doubleValue * 100).rounded())) %"
    }
  }

  @objc private func changeVolume(_ sender: NSSlider) {
    guard let key = sender.identifier?.rawValue else { return }
    player.volumes[key] = sender.doubleValue
    updateVolumeSliders()
    channel.invokeMethod("action", arguments: [
      "action": "volume", "channel": key, "value": sender.doubleValue,
    ])
  }

  private func rebuildMenu() {
    // Не заменяем меню под курсором во время перетаскивания ползунка.
    if menuTracking { return }
    let menu = NSMenu()
    menu.delegate = self
    volumeSliders.removeAll()
    volumeLabels.removeAll()
    timerEntry = nil
    let open = NSMenuItem(title: "Открыть", action: #selector(performAction(_:)), keyEquivalent: "")
    open.target = self
    open.representedObject = "open"
    menu.addItem(open)
    menu.addItem(.separator())
    for (key, title) in [("master", "Общая громкость"), ("music", "Музыка"),
                         ("atmosphere", "Атмосфера"), ("keyboard", "Клавиатура")] {
      let view = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 54))
      let label = NSTextField(labelWithString: title)
      label.frame = NSRect(x: 16, y: 30, width: 194, height: 18)
      let value = NSTextField(labelWithString: "")
      value.frame = NSRect(x: 210, y: 30, width: 54, height: 18)
      value.alignment = .right
      value.textColor = .secondaryLabelColor
      let slider = NSSlider(value: player.volumes[key] ?? 0, minValue: 0, maxValue: 1,
                            target: self, action: #selector(changeVolume(_:)))
      slider.frame = NSRect(x: 16, y: 6, width: 248, height: 24)
      slider.identifier = NSUserInterfaceItemIdentifier(key)
      slider.isContinuous = true
      slider.setAccessibilityLabel(title == "Общая громкость" ? title : "Громкость: " + title)
      view.addSubview(label)
      view.addSubview(value)
      view.addSubview(slider)
      let entry = NSMenuItem()
      entry.view = view
      menu.addItem(entry)
      volumeSliders[key] = slider
      volumeLabels[key] = value
    }
    updateVolumeSliders()
    menu.addItem(.separator())
    let music = NSMenuItem(title: player.title.isEmpty ? "Моя музыка…" : player.title,
                           action: #selector(performAction(_:)), keyEquivalent: "")
    music.target = self
    music.representedObject = "music"
    menu.addItem(music)
    for (title, action, enabled) in [
      (player.playing ? "Приостановить музыку" : "Воспроизвести музыку", "toggleMusic", player.available && !player.loading),
      ("Предыдущий трек", "previousTrack", !player.title.isEmpty && !player.loading),
      ("Следующий трек", "nextTrack", !player.title.isEmpty && !player.loading),
    ] {
      let entry = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
      entry.target = self
      entry.representedObject = action
      entry.isEnabled = enabled
      menu.addItem(entry)
    }
    menu.addItem(.separator())
    let timers = NSMenuItem(title: player.timer.isEmpty ? "Таймеры…" : player.timer,
                           action: #selector(performAction(_:)), keyEquivalent: "")
    timers.target = self
    timers.representedObject = "timers"
    menu.addItem(timers)
    timerEntry = timers
    if !player.timer.isEmpty {
      for (title, action) in [(player.timerRunning ? "Приостановить таймер" : "Запустить таймер", "toggleTimer"),
                               ("Сбросить таймер", "resetTimer")] {
        let entry = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = action
        menu.addItem(entry)
      }
    }
    menu.addItem(.separator())
    for (title, action, enabled) in [
      (player.paused ? "Продолжить все звуки" : "Пауза всех звуков", "togglePause", true),
      ("Пауза на 15 минут", "pause15", true),
      ("Выключить фон", "stopBackground", running),
      ("Атмосфера…", "atmosphere", true),
      ("Настройки…", "settings", true),
    ] {
      let entry = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
      entry.target = self
      entry.representedObject = action
      entry.isEnabled = enabled
      menu.addItem(entry)
    }
    if !player.presets.isEmpty {
      let entry = NSMenuItem(title: "Мои наборы", action: nil, keyEquivalent: "")
      let submenu = NSMenu()
      for preset in player.presets {
        guard let id = preset["id"], let name = preset["name"] else { continue }
        let child = NSMenuItem(title: name, action: #selector(selectPreset(_:)), keyEquivalent: "")
        child.target = self
        child.representedObject = id
        child.state = id == player.selectedID ? .on : .off
        submenu.addItem(child)
      }
      entry.submenu = submenu
      menu.addItem(entry)
    }
    menu.autoenablesItems = false
    menu.addItem(.separator())
    let updateTitle = updateReady ? "Обновить и перезапустить" :
      (updateVersion.map { "Доступна версия \($0)…" } ?? "Проверить обновления…")
    let update = NSMenuItem(title: updateTitle, action: #selector(AppDelegate.checkForUpdates(_:)), keyEquivalent: "")
    update.target = NSApp.delegate
    menu.addItem(update)
    let quit = NSMenuItem(title: "Завершить Walone", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    quit.target = NSApp
    menu.addItem(quit)
    trayMenu = menu
  }

  @objc private func performAction(_ sender: NSMenuItem) {
    guard let action = sender.representedObject as? String else { return }
    if action == "open" {
      show()
      return
    }
    if ["settings", "atmosphere", "timers", "music"].contains(action) { show() }
    channel.invokeMethod("action", arguments: ["action": action])
  }

  @objc private func selectPreset(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    channel.invokeMethod("action", arguments: ["action": "preset", "id": id])
  }

  @objc func showSettings() {
    show()
    channel.invokeMethod("action", arguments: ["action": "settings"])
  }

  func show() {
    appearanceChannel.invokeMethod("visibility", arguments: true)
    restoreTray()
    NSApp.setActivationPolicy(.regular)
    NSApp.unhide(nil)
    if window?.isMiniaturized == true { window?.deminiaturize(nil) }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func hide() {
    restoreTray()
    window?.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    appearanceChannel.invokeMethod("visibility", arguments: false)
  }
}

private final class WifiReader: NSObject, CLLocationManagerDelegate {
  private lazy var location = CLLocationManager()
  private var pending: FlutterResult?

  func read(request: Bool, result: @escaping FlutterResult) {
    if request && location.authorizationStatus == .notDetermined && pending == nil {
      pending = result
      location.delegate = self
      location.requestWhenInUseAuthorization()
      return
    }
    guard location.authorizationStatus == .authorizedAlways else {
      result(nil)
      return
    }
    result(CWWiFiClient.shared().interface()?.ssid())
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard manager.authorizationStatus != .notDetermined, let result = pending else { return }
    pending = nil
    read(request: false, result: result)
  }
}
