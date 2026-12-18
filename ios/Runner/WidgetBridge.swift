import ActivityKit
import AppIntents
import Flutter
import UIKit
import WidgetKit

@MainActor
final class WidgetBridge {
  private let channel: FlutterMethodChannel
  private var last: WaloneState?
  private var updates: Task<Void, Never>?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dev.soyjanks.walone/widgets", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "focus", "statistics", "favorites":
        guard let fields = call.arguments as? [String: Any] else {
          return result(FlutterError(code: "widget_data", message: nil, details: nil))
        }
        do {
          switch call.method {
          case "focus":
            try self.save(fields, as: WaloneFocus.self, file: WaloneFocus.file, kind: WaloneFocus.kind)
          case "statistics":
            try self.save(fields, as: WaloneStatistics.self, file: WaloneStatistics.file,
                          kind: WaloneStatistics.kind)
          default:
            try self.save(fields["items"] ?? NSNull(), as: [WaloneFavorite].self,
                          file: WaloneFavorite.file, kind: WaloneFavorite.kind)
          }
          result(nil)
        } catch {
          result(FlutterError(code: "widget_" + call.method, message: nil, details: nil))
        }
      case "catalog":
        guard let catalog = call.arguments as? [String: [[String: String]]] else {
          return result(FlutterError(code: "shortcut_catalog", message: nil, details: nil))
        }
        do {
          try ShortcutBridge.save(catalog)
        } catch {
          return result(FlutterError(code: "shortcut_catalog", message: nil, details: nil))
        }
        ShortcutBridge.send = { [weak self] value in
          guard let self else { return false }
          return await withCheckedContinuation { done in
            self.channel.invokeMethod("command", arguments: value["timer"] ?? value) {
              done.resume(returning: $0 as? Bool == true)
            }
          }
        }
        result(nil)
      case "publish":
        guard let fields = call.arguments as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: fields),
              let state = try? JSONDecoder().decode(WaloneState.self, from: data)
        else { return result(FlutterError(code: "widget_state", message: nil, details: nil)) }
        WaloneCommands.send = { [weak self] value in
          guard let self else { return }
          await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            self.channel.invokeMethod("command", arguments: value) { _ in done.resume() }
          }
        }
        self.publish(state)
        if let command = WaloneCommands.pending {
          WaloneCommands.pending = nil
          Task { await WaloneCommands.run(command) }
        }
        result(nil)
      case "clear":
        if let file = WaloneFocus.file {
          try? FileManager.default.removeItem(at: file)
          WidgetCenter.shared.reloadTimelines(ofKind: WaloneFocus.kind)
        }
        if let file = WaloneStatistics.file {
          try? FileManager.default.removeItem(at: file)
          WidgetCenter.shared.reloadTimelines(ofKind: WaloneStatistics.kind)
        }
        if let file = WaloneFavorite.file {
          try? FileManager.default.removeItem(at: file)
          WidgetCenter.shared.reloadTimelines(ofKind: WaloneFavorite.kind)
        }
        ShortcutBridge.send = nil
        try? ShortcutBridge.save(nil)
        WaloneCommands.send = nil
        WaloneCommands.pending = nil
        self.publish(nil)
        result(nil)
      #if targetEnvironment(simulator)
      case "performShortcut":
        Task {
          do {
            switch call.arguments as? String {
            case "playlist":
              let intent = PlayPlaylist()
              guard let list = try await WalonePlaylist.defaultQuery.entities(matching: "Ocean").first
              else { return result(false) }
              intent.playlist = list
              _ = try await intent.perform()
            case "preset":
              let intent = PlayPreset()
              guard let preset = try await WalonePreset.defaultQuery.suggestedEntities().first
              else { return result(false) }
              intent.preset = preset
              _ = try await intent.perform()
            case "sleep":
              let intent = SetSleepTimer()
              intent.minutes = 15
              _ = try await intent.perform()
            case "cancel":
              let intent = ControlTimer()
              intent.action = .cancelSleep
              _ = try await intent.perform()
            default: return result(false)
            }
            result(true)
          } catch {
            result(false)
          }
        }
      case "performIntent":
        guard let command = call.arguments as? String else { return result(false) }
        Task {
          do {
            if command.hasPrefix("favorite:") || command == "pomodoro.start" {
              _ = try await StartWalone(command).perform()
            } else {
              _ = try await WaloneAction(command).perform()
            }
            result(true)
          } catch {
            result(false)
          }
        }
      #endif
      case "snapshot":
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        var snapshot = ["simulator": simulator,
                "focus": WaloneFocus.read() != nil,
                "focusRunning": WaloneFocus.read()?.deadline != nil,
                "focusBreak": WaloneFocus.read()?.phase.isMultiple(of: 2) == false,
                "statistics": WaloneStatistics.read()?.cells.count == 28,
                "favorites": !WaloneFavorite.read().isEmpty,
                "saved": WaloneState.read() == self.last,
                "enabled": ActivityAuthorizationInfo().areActivitiesEnabled,
                "running": self.last?.running ?? false,
                "live": !Activity<WaloneActivity>.activities.isEmpty]
        #if targetEnvironment(simulator)
        snapshot["privateCatalog"] = ShortcutBridge.hasPrivateCatalog
        #endif
        result(snapshot)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func save<T: Decodable>(_ value: Any, as type: T.Type, file: URL?, kind: String) throws {
    guard var file else { throw CocoaError(.fileNoSuchFile) }
    let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
    _ = try JSONDecoder().decode(type, from: data)
    guard (try? Data(contentsOf: file)) != data else { return }
    try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    var options = URLResourceValues()
    options.isExcludedFromBackup = true
    try file.setResourceValues(options)
    WidgetCenter.shared.reloadTimelines(ofKind: kind)
  }

  private func publish(_ state: WaloneState?) {
    if state == nil || state != last {
      if var file = WaloneState.file {
        if let state {
          try? JSONEncoder().encode(state).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
          var options = URLResourceValues()
          options.isExcludedFromBackup = true
          try? file.setResourceValues(options)
        } else {
          try? FileManager.default.removeItem(at: file)
        }
      }
      WidgetCenter.shared.reloadTimelines(ofKind: WaloneState.kind)
    }
    last = state
    let previous = updates
    updates = Task {
      await previous?.value
      let activities = Activity<WaloneActivity>.activities
      guard let state, state.active else {
        for activity in activities {
          await activity.end(nil, dismissalPolicy: .immediate)
        }
        return
      }
      let content = ActivityContent(state: state, staleDate: state.deadline)
      if let activity = activities.first {
        await activity.update(content)
      } else if state.running && ActivityAuthorizationInfo().areActivitiesEnabled &&
                  UIApplication.shared.applicationState == .active {
        do {
          _ = try Activity<WaloneActivity>.request(attributes: WaloneActivity(), content: content, pushType: nil)
        } catch {
          NSLog("Walone Live Activity unavailable: %@", error.localizedDescription)
        }
      }
    }
  }
}
