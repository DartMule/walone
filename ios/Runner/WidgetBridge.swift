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
        WaloneCommands.send = nil
        WaloneCommands.pending = nil
        self.publish(nil)
        result(nil)
      #if targetEnvironment(simulator)
      case "performIntent":
        guard let command = call.arguments as? String else { return result(false) }
        Task {
          do {
            _ = try await WaloneAction(command).perform()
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
        result(["simulator": simulator,
                "saved": WaloneState.read() == self.last,
                "enabled": ActivityAuthorizationInfo().areActivitiesEnabled,
                "running": self.last?.running ?? false,
                "live": !Activity<WaloneActivity>.activities.isEmpty])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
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
