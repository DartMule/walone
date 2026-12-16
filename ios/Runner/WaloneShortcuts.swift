import AppIntents
import Foundation

// Only IDs and display names are needed when Shortcuts queries a closed app.
@MainActor
enum ShortcutBridge {
  static var send: (([String: Any]) async -> Bool)?
  private static let key = "WaloneShortcutCatalog"

  static func save(_ catalog: [String: [[String: String]]]?) {
    UserDefaults.standard.set(catalog, forKey: key)
    WaloneShortcuts.updateAppShortcutParameters()
  }

  static func items(_ kind: String) -> [[String: String]] {
    let catalog = UserDefaults.standard.dictionary(forKey: key) as? [String: [[String: String]]]
    return catalog?[kind] ?? []
  }

  static func run(_ command: [String: Any]) async throws {
    // openAppWhenRun may start Runner before Flutter attaches the audio session.
    for _ in 0..<100 {
      try Task.checkCancellation()
      if let send {
        guard await send(command) else { throw ShortcutFailure.unavailable }
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw ShortcutFailure.unavailable
  }
}

private enum ShortcutFailure: Error, CustomLocalizedStringResourceConvertible {
  case unavailable
  var localizedStringResource: LocalizedStringResource {
    "Cannot run this action. Open Walone and check your selection."
  }
}

protocol NamedAudio: AppEntity where ID == String {
  static var kind: String { get }
  var name: String { get }
  init(id: String, name: String)
}

extension NamedAudio {
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PlaylistQuery: EntityStringQuery {
  typealias Entity = WalonePlaylist
}

struct PresetQuery: EntityStringQuery {
  typealias Entity = WalonePreset
}

extension EntityStringQuery where Entity: NamedAudio {
  func suggestedEntities() async throws -> [Entity] {
    await ShortcutBridge.items(Entity.kind).compactMap { row in
      guard let id = row["id"], let name = row["name"] else { return nil }
      return Entity(id: id, name: name)
    }
  }

  func entities(for identifiers: [String]) async throws -> [Entity] {
    let ids = Set(identifiers)
    return try await suggestedEntities().filter { ids.contains($0.id) }
  }

  func entities(matching string: String) async throws -> [Entity] {
    try await suggestedEntities().filter { $0.name.localizedStandardContains(string) }
  }
}

struct WalonePlaylist: NamedAudio {
  static let kind = "playlist"
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
  static var defaultQuery = PlaylistQuery()
  let id: String
  let name: String
}

struct WalonePreset: NamedAudio {
  static let kind = "preset"
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Sound preset"
  static var defaultQuery = PresetQuery()
  let id: String
  let name: String
}

struct PlayPlaylist: AppIntent {
  static var title: LocalizedStringResource = "Play playlist"
  static var openAppWhenRun = true
  @Parameter(title: "Playlist") var playlist: WalonePlaylist
  static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") }

  func perform() async throws -> some IntentResult {
    try await ShortcutBridge.run(["playlist": playlist.id])
    return .result()
  }
}

struct PlayPreset: AppIntent {
  static var title: LocalizedStringResource = "Play sound preset"
  static var openAppWhenRun = true
  @Parameter(title: "Sound preset") var preset: WalonePreset
  static var parameterSummary: some ParameterSummary { Summary("Play sounds \(\.$preset)") }

  func perform() async throws -> some IntentResult {
    try await ShortcutBridge.run(["preset": preset.id])
    return .result()
  }
}

enum TimerAction: String, AppEnum {
  case focus, pauseFocus, resetFocus, stopwatch, pauseWatch, resetWatch, cancelSleep
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Timer action"
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .focus: "Start Pomodoro", .pauseFocus: "Pause Pomodoro", .resetFocus: "Reset Pomodoro",
    .stopwatch: "Start stopwatch", .pauseWatch: "Pause stopwatch", .resetWatch: "Reset stopwatch",
    .cancelSleep: "Cancel sleep timer"
  ]
  var command: String {
    switch self {
    case .focus: "pomodoro.start"
    case .pauseFocus: "pomodoro.pause"
    case .resetFocus: "pomodoro.reset"
    case .stopwatch: "stopwatch.start"
    case .pauseWatch: "stopwatch.pause"
    case .resetWatch: "stopwatch.reset"
    case .cancelSleep: "sleep.cancel"
    }
  }
}

struct ControlTimer: AppIntent {
  static var title: LocalizedStringResource = "Control timer"
  static var openAppWhenRun = true
  @Parameter(title: "Timer action") var action: TimerAction
  static var parameterSummary: some ParameterSummary { Summary("\(\.$action)") }
  func perform() async throws -> some IntentResult {
    try await ShortcutBridge.run(["timer": action.command])
    return .result()
  }
}

struct SetSleepTimer: AppIntent {
  static var title: LocalizedStringResource = "Set sleep timer"
  static var openAppWhenRun = true
  @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 1440)) var minutes: Int
  static var parameterSummary: some ParameterSummary { Summary("Stop audio in \(\.$minutes) minutes") }
  func perform() async throws -> some IntentResult {
    try await ShortcutBridge.run(["sleep": minutes])
    return .result()
  }
}

struct WaloneShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: PlayPlaylist(), phrases: [
      "Play a playlist in \(.applicationName)", "Play \(\.$playlist) in \(.applicationName)"
    ], shortTitle: "Play playlist", systemImageName: "music.note.list")
    AppShortcut(intent: PlayPreset(), phrases: [
      "Play sounds in \(.applicationName)", "Play sounds \(\.$preset) in \(.applicationName)"
    ], shortTitle: "Play sound preset", systemImageName: "waveform")
    AppShortcut(intent: ControlTimer(), phrases: [
      "\(\.$action) in \(.applicationName)"
    ], shortTitle: "Control timer", systemImageName: "timer")
    AppShortcut(intent: SetSleepTimer(), phrases: [
      "Set a sleep timer in \(.applicationName)"
    ], shortTitle: "Set sleep timer", systemImageName: "moon.zzz")
  }
}
