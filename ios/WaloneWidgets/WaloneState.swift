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
