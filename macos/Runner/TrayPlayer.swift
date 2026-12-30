import SwiftUI

enum TrayLayout: String {
  case queue, mixer, compact
}

final class TrayPlayerModel: ObservableObject {
  @Published var layout = TrayLayout.queue
  @Published var accent: Color?
  @Published var title = ""
  @Published var playing = false
  @Published var available = false
  @Published var loading = false
  @Published var timer = ""
  @Published var timerTime = ""
  @Published var timerRunning = false
  @Published var paused = false
  @Published var volumes: [String: Double] = ["master": 0.7, "music": 0.7, "atmosphere": 1, "keyboard": 0.35]
  @Published var keyboardEnabled = false
  @Published var presets: [[String: String]] = []
  @Published var selectedID: String?
  @Published var position = 0.0
  @Published var duration = 0.0
  @Published var trackID: String?
  @Published var artist = ""
  @Published var shuffle = false
  @Published var wave = false
  @Published var repeatMode = "off"
  @Published var queue: [[String: String]] = []
  @Published var cover: NSImage?

  var send: (String, [String: Any]) -> Void = { _, _ in }

  func update(_ data: [String: Any]) {
    position = data["position"] as? Double ?? 0
    guard data["duration"] != nil else { return }
    duration = data["duration"] as? Double ?? 0
    artist = data["artist"] as? String ?? ""
    shuffle = data["shuffle"] as? Bool ?? false
    wave = data["wave"] as? Bool ?? false
    repeatMode = data["repeat"] as? String ?? "off"
    queue = data["queue"] as? [[String: String]] ?? []
    let id = data["id"] as? String
    if trackID != id {
      cover = nil
      trackID = id
    }
  }
}

struct TrayPlayer: View {
  @ObservedObject var model: TrayPlayerModel
  @State private var section: String?
  @State private var seek: Double?
  private let cream = Color(red: 0.92, green: 0.90, blue: 0.85)
  private let ink = Color(red: 0.23, green: 0.20, blue: 0.19)
  @Environment(\.colorScheme) private var colorScheme
  private var accent: Color { model.accent ?? (colorScheme == .dark ? cream : ink) }
  private var large: Bool { model.layout == .queue }

  init(model: TrayPlayerModel) {
    self.model = model
    _section = State(initialValue: model.layout == .compact ? nil :
      model.layout == .queue ? "Очередь" : "Микшер")
  }

  var body: some View {
    VStack(spacing: 12) {
      if large { artwork.frame(height: 140) }
      HStack(spacing: 12) {
        if !large {
          let size: CGFloat = model.layout == .compact ? 44 : 60
          artwork.frame(width: size, height: size)
        }
        Button { model.send("music", [:]) } label: {
          VStack(alignment: .leading, spacing: 3) {
            Text(model.title.isEmpty ? "Моя музыка" : model.title)
              .font(.system(size: large ? 19 : 16, weight: .semibold))
            Text(model.artist.isEmpty ? "Открыть медиатеку" : model.artist)
              .foregroundStyle(.secondary)
          }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        control("gearshape", "Настройки", "settings")
      }
      timeline.id(model.trackID)
      HStack {
        control("shuffle", "Перемешать", "shuffle", active: model.shuffle)
          .disabled(model.wave)
        Spacer()
        control("backward.end.fill", "Предыдущий трек", "previousTrack")
          .disabled(model.trackID == nil || model.loading)
        Spacer()
        Button { model.send("toggleMusic", [:]) } label: {
          Image(systemName: model.playing || model.loading ? "pause.fill" : "play.fill")
            .font(.title2).foregroundStyle(ink)
            .frame(width: 54, height: 40)
            .background {
              RoundedRectangle(cornerRadius: 12).fill(cream)
                .shadow(color: Color(red: 0.74, green: 0.71, blue: 0.65), radius: 0, y: 3)
            }
        }.disabled(!model.available)
          .accessibilityLabel(model.playing || model.loading ? "Пауза" : "Воспроизвести")
        Spacer()
        control("forward.end.fill", "Следующий трек", "nextTrack")
          .disabled(model.trackID == nil || model.loading)
        Spacer()
        control(model.repeatMode == "track" ? "repeat.1" : "repeat",
                "Повтор", "repeat", active: model.repeatMode != "off")
      }
      volume("master", "Общая").padding(.top, 4)
      HStack(spacing: 2) {
        ForEach(["Очередь", "Микшер", "Наборы"], id: \.self) { name in
          Button {
            section = section == name ? nil : name
          } label: {
            Text(name).frame(maxWidth: .infinity, minHeight: 30)
              .background(section == name ? Color(nsColor: .controlBackgroundColor) : .clear,
                          in: RoundedRectangle(cornerRadius: 7))
              .contentShape(Rectangle())
          }.accessibilityAddTraits(section == name ? .isSelected : [])
        }
      }.padding(3).background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
      details
      Divider()
      HStack {
        Button { model.send(model.timer.isEmpty ? "timers" : "toggleTimer", [:]) } label: {
          Label(model.timer.isEmpty ? "Таймеры" : model.timerTime,
                systemImage: model.timerRunning ? "pause.circle" : model.timer.isEmpty ? "timer" : "play.circle")
            .monospacedDigit().lineLimit(1)
        }.help(model.timer.isEmpty ? "Таймеры" : model.timer)
        Spacer()
        Button { model.send("togglePause", [:]) } label: {
          Label(model.paused ? "Продолжить" : "Пауза всех",
                systemImage: model.paused ? "speaker.wave.2" : "speaker.slash")
        }.fixedSize()
      }.frame(minHeight: 26)
    }
    .buttonStyle(.plain)
    .tint(accent)
    .padding(16)
    .frame(width: model.layout == .compact ? 316 : 350)
    .fixedSize(horizontal: false, vertical: true)
    .onChange(of: model.trackID) { seek = nil }
  }

  private var artwork: some View {
    RoundedRectangle(cornerRadius: 10).fill(cream)
      .overlay {
        if let cover = model.cover {
          Image(nsImage: cover).resizable().scaledToFill()
        } else {
          Image(systemName: "waveform").font(large ? .largeTitle : .title2).foregroundStyle(ink)
        }
      }.clipShape(RoundedRectangle(cornerRadius: 10))
  }

  private func time(_ seconds: Double) -> String {
    let value = Int(max(0, seconds))
    return String(format: "%d:%02d", value / 60, value % 60)
  }

  private var timeline: some View {
    VStack(spacing: 2) {
      Slider(value: Binding(get: { seek ?? model.position }, set: { seek = $0 }),
             in: 0...max(1, model.duration)) { editing in
        if !editing, let value = seek, let id = model.trackID {
          seek = nil
          model.position = value
          model.send("seek", ["id": id, "value": value])
        }
      }.disabled(model.duration <= 0 || model.loading)
        .accessibilityLabel("Позиция трека")
      HStack {
        Text(time(seek ?? model.position))
        Spacer()
        if model.loading { Text("Загрузка…") }
        Spacer()
        Text(time(model.duration))
      }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
  }

  private func control(_ icon: String, _ label: String, _ action: String,
                       active: Bool = false) -> some View {
    Button { model.send(action, [:]) } label: {
      Image(systemName: icon).font(.system(size: 16)).frame(width: 32, height: 32)
        .background(active ? accent.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }.help(label).accessibilityLabel(label).accessibilityAddTraits(active ? .isSelected : [])
  }

  private func volume(_ key: String, _ label: String) -> some View {
    HStack {
      Text(label).frame(width: 86, alignment: .leading)
      Slider(value: Binding(get: { model.volumes[key] ?? 0 }, set: { value in
        model.volumes[key] = value
        model.send("volume", ["channel": key, "value": value])
      })).accessibilityLabel(label)
      Text("\(Int(((model.volumes[key] ?? 0) * 100).rounded()))%")
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        .frame(width: 36, alignment: .trailing)
    }.frame(minHeight: 24)
  }

  @ViewBuilder private var details: some View {
    switch section {
    case "Микшер":
      volume("music", "Музыка")
      volume("atmosphere", "Атмосфера")
      volume("keyboard", "Клавиатура").disabled(!model.keyboardEnabled)
    case "Очередь":
      if model.queue.isEmpty {
        Button("Очередь пуста · Открыть медиатеку") { model.send("music", [:]) }
      } else {
        ForEach(model.queue, id: \.self) { track in
          Button { model.send("queueTrack", ["id": track["id"] ?? ""]) } label: {
            HStack {
              Image(systemName: "music.note").frame(width: 28, height: 28)
                .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
              VStack(alignment: .leading) {
                Text(track["name"] ?? "")
                if let artist = track["artist"], !artist.isEmpty {
                  Text(artist).font(.caption).foregroundStyle(.secondary)
                }
              }.lineLimit(1)
              Spacer()
              Image(systemName: "play.fill").font(.caption)
            }.contentShape(Rectangle())
          }
        }
      }
    case "Наборы":
      if model.presets.isEmpty {
        Button("Создать набор в Walone") { model.send("atmosphere", [:]) }
      } else {
        ScrollView {
          VStack(spacing: 0) {
            ForEach(model.presets, id: \.self) { preset in
              Button { model.send("preset", ["id": preset["id"] ?? ""]) } label: {
                HStack {
                  Text(preset["name"] ?? "").lineLimit(1)
                  Spacer()
                  if model.selectedID == preset["id"] { Image(systemName: "checkmark") }
                }.frame(height: 32).contentShape(Rectangle())
              }
            }
          }
        }.frame(height: CGFloat(min(3, model.presets.count) * 32))
      }
    default: EmptyView()
    }
  }
}
