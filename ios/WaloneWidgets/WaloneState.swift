import ActivityKit
import AppIntents
import Foundation

struct WaloneState: Codable, Hashable {
  var title = "Walone"
  var artist = ""
  var playing = false
  var skip = false
  var mode = "pomodoro"
  var rest = false
  var active = false
  var running = false
  var anchor: Int64 = 0
  var seconds = 1500

  var date: Date { Date(timeIntervalSince1970: Double(anchor) / 1000) }
  var countsUp: Bool { mode == "stopwatch" }
  var deadline: Date? { running && !countsUp ? date : nil }
  var label: String {
    let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
    if mode == "sleep" { return ru ? "Сон" : "Sleep" }
    if countsUp { return ru ? "Секундомер" : "Stopwatch" }
    return rest ? (ru ? "Отдых" : "Break") : (ru ? "Фокус" : "Focus")
  }
  var symbol: String {
    if mode == "sleep" { return "moon.fill" }
    if countsUp { return "stopwatch" }
    return rest ? "cup.and.saucer.fill" : "timer"
  }
  var timerAction: String { mode + (mode == "sleep" ? ".cancel" : running ? ".pause" : ".start") }
  var mediaAction: String { playing ? "pause" : "play" }

  static let kind = "WaloneControls"
  static var file: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.dev.soyjanks.walone")?
      .appendingPathComponent("controls.json")
  }
  static func read() -> WaloneState {
    guard let file, let data = try? Data(contentsOf: file),
          let state = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    return state
  }
}

struct WaloneActivity: ActivityAttributes {
  typealias ContentState = WaloneState
}

// LiveActivityIntent выполняется в процессе приложения. При запуске ждём подключения Flutter.
@MainActor
enum WaloneCommands {
  static var send: ((String) async -> Void)?
  static var pending: String?

  static func run(_ value: String) async {
    if let send { await send(value) } else { pending = value }
  }
}

struct WaloneAction: LiveActivityIntent {
  static var title: LocalizedStringResource = "Walone"
  static var isDiscoverable: Bool = false
  @Parameter(title: "Control") var command: String
  init() {}
  init(_ value: String) { command = value }
  func perform() async throws -> some IntentResult {
    await WaloneCommands.run(command)
    return .result()
  }
}

struct StartWalone: LiveActivityIntent {
  static var title: LocalizedStringResource = "Start Walone"
  static var openAppWhenRun: Bool = true
  static var isDiscoverable: Bool = false
  @Parameter(title: "Control") var command: String
  init() {}
  init(_ value: String) { command = value }
  func perform() async throws -> some IntentResult {
    await WaloneCommands.run(command)
    return .result()
  }
}

struct WaloneFavorite: Codable, Hashable {
  let key: String
  let name: String
  static let kind = "WaloneFavorites"
  static var file: URL? {
    WaloneState.file?.deletingLastPathComponent().appendingPathComponent("favorites.json")
  }
  static func read() -> [Self] {
    guard let file, let data = try? Data(contentsOf: file) else { return [] }
    return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
  }
}

struct WaloneStatistics: Codable, Equatable {
  let day: String
  let focus: Bool
  let minutes: Int
  let goal: Int
  let cells: String
  let streak: Int

  static let kind = "WaloneStatistics"
  static var file: URL? {
    WaloneState.file?.deletingLastPathComponent().appendingPathComponent("statistics.json")
  }
  static func read() -> Self? {
    guard let file, let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}

struct WaloneFocus: Codable {
  var day = ""
  var minutes = 0
  var goal = 60
  var phase = 0
  var repeats = 2
  var work = 25
  var rest = 5
  var anchor: Int64 = 0
  var seconds = 1500

  static let kind = "WaloneFocusGoal"
  static var file: URL? {
    WaloneState.file?.deletingLastPathComponent().appendingPathComponent("focus.json")
  }
  static func read() -> Self? {
    guard let file, let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }

  var finished: Bool { phase >= repeats * 2 }
  var deadline: Date? { anchor > 0 ? Date(timeIntervalSince1970: Double(anchor) / 1000) : nil }

  // WidgetKit can advance the display while the app is suspended.
  mutating func advance(to now: Date) {
    while let end = deadline, end <= now {
      phase += 1
      anchor = finished ? 0 : anchor + Int64(phase.isMultiple(of: 2) ? work : rest) * 60000
      seconds = 0
    }
    let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
    if day != String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!) {
      minutes = 0
    }
  }
}
