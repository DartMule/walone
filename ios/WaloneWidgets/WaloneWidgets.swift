import ActivityKit
import SwiftUI
import WidgetKit

private let cream = Color(red: 0.92, green: 0.90, blue: 0.85)
private let ink = Color(red: 0.11, green: 0.09, blue: 0.09)

@main
struct WaloneWidgets: WidgetBundle {
  var body: some Widget {
    PlayerWidget()
    FavoritesWidget()
    StatisticsWidget()
    FocusGoalWidget()
    FocusActivity()
  }
}

private struct Entry: TimelineEntry {
  let date: Date
  let state: WaloneState
}

private struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now, state: WaloneState()) }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(Entry(date: .now, state: .read()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [Entry(date: .now, state: .read())], policy: .never))
  }
}

private struct Clock: View {
  let state: WaloneState
  var body: some View {
    Group {
      if state.running && state.countsUp {
        Text(state.date, style: .timer)
      } else if let end = state.deadline {
        Text(timerInterval: min(Date.now, end)...end, countsDown: true)
      } else {
        let s = max(0, state.seconds)
        Text(verbatim: String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))
      }
    }
    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.52)
  }
}

private struct Control: View {
  let command: String
  let icon: String
  var launch = false
  var primary = false
  var body: some View {
    Group {
      if launch {
        Button(intent: StartWalone(command)) { symbol }
      } else {
        Button(intent: WaloneAction(command)) { symbol }
      }
    }
    .buttonStyle(.plain)
  }
  private var symbol: some View {
    Image(systemName: icon).font(.system(size: 14, weight: .semibold))
      .frame(width: 34, height: 34)
      .foregroundStyle(primary ? ink : .white)
      .background(primary ? cream : .white.opacity(0.13), in: Circle())
  }
}

private struct Controls: View {
  let state: WaloneState
  var compact = false
  var body: some View {
    HStack(spacing: compact ? 4 : 9) {
      if state.skip && !compact { Control(command: "previous", icon: "backward.end.fill") }
      Control(command: state.mediaAction, icon: state.playing ? "pause.fill" : "play.fill",
              launch: !state.playing && !state.active, primary: true)
      if state.skip { Control(command: "next", icon: "forward.end.fill") }
      Spacer(minLength: 0)
      Control(command: state.timerAction,
              icon: state.mode == "sleep" ? "xmark" : state.running ? "pause.circle" : "timer",
              launch: !state.active)
      if !compact && state.active && state.mode != "sleep" {
        Control(command: state.mode + ".reset", icon: "stop.fill")
      }
    }
  }
}

private struct Panel: View {
  let state: WaloneState
  var compact = false
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 5) {
        Image(systemName: state.symbol)
        if !compact { Text(state.label).font(.caption.bold()).lineLimit(1) }
        Clock(state: state).font(.headline).multilineTextAlignment(compact ? .leading : .trailing)
      }.foregroundStyle(cream)
      Spacer(minLength: 0)
      Text(state.title).lineLimit(1).font(.headline).privacySensitive()
      if !state.artist.isEmpty && !compact {
        Text(state.artist).lineLimit(1).font(.caption).foregroundStyle(.secondary).privacySensitive()
      }
      Spacer(minLength: 0)
      Controls(state: state, compact: compact)
    }.foregroundStyle(.white)
  }
}

private struct HomeView: View {
  @Environment(\.widgetFamily) var family
  let entry: Entry
  var body: some View {
    Panel(state: entry.state, compact: family == .systemSmall)
      .containerBackground(for: .widget) {
        LinearGradient(colors: [Color(red: 0.22, green: 0.20, blue: 0.18), ink],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
      }
  }
}

private struct PlayerWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WaloneState.kind, provider: Provider()) { HomeView(entry: $0) }
      .configurationDisplayName("Walone")
      .description("Music & Timer")
      .supportedFamilies([.systemSmall, .systemMedium])
  }
}

private struct FocusActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: WaloneActivity.self) { context in
      Panel(state: context.state).padding(16).frame(height: 154)
        .activityBackgroundTint(ink).activitySystemActionForegroundColor(cream)
    } dynamicIsland: { context in
      let state = context.state
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label(state.label, systemImage: state.symbol).foregroundStyle(cream)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Clock(state: state).font(.headline).frame(width: 98)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(alignment: .leading) {
            Text(state.title).font(.headline).lineLimit(1).privacySensitive()
            Controls(state: state)
          }
        }
      } compactLeading: {
        Image(systemName: state.symbol).foregroundStyle(cream)
      } compactTrailing: {
        Clock(state: state).font(.caption.bold()).frame(width: 55)
      } minimal: {
        Image(systemName: state.running ? state.symbol : "pause.fill").foregroundStyle(cream)
      }.keylineTint(cream)
    }
  }
}

private struct FavoritesEntry: TimelineEntry {
  let date = Date()
  let items: [WaloneFavorite]
}

private struct FavoritesProvider: TimelineProvider {
  func placeholder(in context: Context) -> FavoritesEntry {
    FavoritesEntry(items: [
      WaloneFavorite(key: "playlist:sample", name: "Focus"),
      WaloneFavorite(key: "preset:sample", name: "Rain")
    ])
  }
  func getSnapshot(in context: Context, completion: @escaping (FavoritesEntry) -> Void) {
    completion(FavoritesEntry(items: WaloneFavorite.read()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<FavoritesEntry>) -> Void) {
    completion(Timeline(entries: [FavoritesEntry(items: WaloneFavorite.read())], policy: .never))
  }
}

private struct FavoritesWidget: Widget {
  private let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WaloneFavorite.kind, provider: FavoritesProvider()) { entry in
      VStack(alignment: .leading, spacing: 8) {
        Label(ru ? "Избранное" : "Favorites", systemImage: "star.fill")
          .font(.caption.bold()).foregroundStyle(cream)
        if entry.items.isEmpty {
          Text(ru ? "Откройте Walone → профиль → Избранное для виджета" :
            "Open Walone → Profile → Widget favorites").font(.subheadline)
        } else {
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(entry.items.prefix(4), id: \.key) { item in
              Button(intent: StartWalone("favorite:" + item.key)) {
                HStack(spacing: 6) {
                  Image(systemName: item.key.hasPrefix("playlist:") ? "music.note.list" : "waveform")
                    .foregroundStyle(cream)
                  Text(verbatim: item.name).lineLimit(1)
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
              }.buttonStyle(.plain)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.white)
      .containerBackground(for: .widget) {
        LinearGradient(colors: [Color(red: 0.22, green: 0.20, blue: 0.18), ink],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
      }
    }
    .configurationDisplayName(ru ? "Walone · Избранное" : "Walone · Favorites")
    .description(ru ? "Плейлисты и наборы звуков" : "Playlists and sound presets")
    .supportedFamilies([.systemMedium])
  }
}

private struct StatisticsEntry: TimelineEntry {
  let date: Date
  let state: WaloneStatistics?
}

private struct StatisticsProvider: TimelineProvider {
  func placeholder(in context: Context) -> StatisticsEntry {
    StatisticsEntry(date: .now, state: nil)
  }
  func getSnapshot(in context: Context, completion: @escaping (StatisticsEntry) -> Void) {
    completion(StatisticsEntry(date: .now, state: .read()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<StatisticsEntry>) -> Void) {
    let now = Date()
    let calendar = Calendar.current
    let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
    let state = WaloneStatistics.read()
    completion(Timeline(entries: [StatisticsEntry(date: now, state: state),
                                  StatisticsEntry(date: midnight, state: state)], policy: .atEnd))
  }
}

private struct StatisticsPanel: View {
  let entry: StatisticsEntry
  let ru: Bool

  var body: some View {
    if let stats = entry.state {
      let calendar = Calendar(identifier: .gregorian)
      let today = calendar.startOfDay(for: entry.date)
      let parts = stats.day.split(separator: "-").compactMap { Int($0) }
      let start = parts.count == 3 ? calendar.date(from: DateComponents(
        year: parts[0], month: parts[1], day: parts[2])) : nil
      let shift = calendar.dateComponents([.day], from: start ?? today, to: today).day ?? 0
      let minutes = shift == 0 ? stats.minutes : 0
      let streak = shift == 0 || (shift == 1 && stats.cells.last == "2") ? stats.streak : 0
      let cells = Array(stats.cells)
      HStack(spacing: 14) {
        VStack(alignment: .leading, spacing: 7) {
          Text(stats.focus ? (ru ? "Фокус" : "Focus") : (ru ? "Музыка и фон" : "Listening"))
            .font(.caption.bold()).foregroundStyle(cream)
          Text("\(minutes) / \(stats.goal) " + (ru ? "мин" : "min"))
            .font(.headline.monospacedDigit())
          ProgressView(value: Double(min(minutes, stats.goal)), total: Double(max(1, stats.goal)))
            .tint(cream)
          Label((ru ? "Серия · " : "Streak · ") + String(streak), systemImage: "flame.fill")
            .font(.subheadline.bold()).padding(.top, 5)
        }.lineLimit(1).minimumScaleFactor(0.65)
        Grid(horizontalSpacing: 3, verticalSpacing: 4) {
          ForEach(0..<4) { row in
            GridRow {
              ForEach(0..<7) { col in
                let index = row * 7 + col
                let position = index + shift
                let level: Character = cells.indices.contains(position) ? cells[position] : "0"
                let day = calendar.date(byAdding: .day, value: index - 27, to: today)!
                Text(verbatim: String(calendar.component(.day, from: day)))
                  .font(.system(size: 11, weight: .semibold, design: .rounded))
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
                  .foregroundStyle(level == "2" ? ink : .white)
                  .background(level == "2" ? cream : level == "1" ? cream.opacity(0.33) : .white.opacity(0.09),
                              in: RoundedRectangle(cornerRadius: 5))
                  .overlay(RoundedRectangle(cornerRadius: 5).stroke(index == 27 ? .white : .clear))
              }
            }
          }
        }.frame(width: 158)
      }.foregroundStyle(.white)
    } else {
      Text(ru ? "Откройте Walone для обновления статистики" : "Open Walone to update statistics")
        .foregroundStyle(.white)
    }
  }
}

private struct StatisticsWidget: Widget {
  private let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WaloneStatistics.kind, provider: StatisticsProvider()) { entry in
      StatisticsPanel(entry: entry, ru: ru)
        .containerBackground(for: .widget) {
          LinearGradient(colors: [Color(red: 0.22, green: 0.20, blue: 0.18), ink],
                         startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
    .configurationDisplayName(ru ? "Walone · Статистика" : "Walone · Statistics")
    .description(ru ? "Дневная цель, серия и календарь за 28 дней" : "Daily goal, streak and 28-day calendar")
    .supportedFamilies([.systemMedium])
  }
}

private struct FocusEntry: TimelineEntry {
  let date: Date
  let state: WaloneFocus
}

private struct FocusProvider: TimelineProvider {
  func placeholder(in context: Context) -> FocusEntry {
    FocusEntry(date: .now, state: WaloneFocus())
  }

  func getSnapshot(in context: Context, completion: @escaping (FocusEntry) -> Void) {
    var state = WaloneFocus.read() ?? WaloneFocus()
    let now = Date()
    state.advance(to: now)
    completion(FocusEntry(date: now, state: state))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<FocusEntry>) -> Void) {
    var state = WaloneFocus.read() ?? WaloneFocus()
    let now = Date()
    let midnight = Calendar.current.dateInterval(of: .day, for: now)!.end
    state.advance(to: now)
    var entries = [FocusEntry(date: now, state: state)]
    while let end = state.deadline, end < midnight {
      state.advance(to: end)
      entries.append(FocusEntry(date: end, state: state))
    }
    state.advance(to: midnight)
    entries.append(FocusEntry(date: midnight, state: state))
    completion(Timeline(entries: entries, policy: .atEnd))
  }
}

private struct FocusGoalWidget: Widget {
  private let ru = Locale.preferredLanguages.first?.hasPrefix("ru") == true
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WaloneFocus.kind, provider: FocusProvider()) { entry in
      let state = entry.state
      let running = state.deadline != nil
      let fresh = state.finished || (state.phase == 0 && state.seconds == state.work * 60)
      let left = max(0, state.goal - state.minutes)
      let rest = !state.phase.isMultiple(of: 2)
      HStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 8) {
          Label(ru ? "Цель дня" : "Daily focus", systemImage: "target")
            .font(.caption.bold()).foregroundStyle(cream)
          Text("\(state.minutes) / \(state.goal) " + (ru ? "мин" : "min"))
            .font(.headline.monospacedDigit())
          ProgressView(value: Double(min(state.goal, state.minutes)), total: Double(state.goal))
            .tint(cream)
          Text(left == 0 ? (ru ? "Цель достигнута" : "Goal reached") :
               (ru ? "Осталось \(left) мин" : "\(left) min left")).font(.caption)
        }
        VStack(spacing: 6) {
          Text(state.finished ? (ru ? "Готово" : "Finished") :
               rest ? (ru ? "Отдых" : "Break") : (ru ? "Работа" : "Focus"))
            .font(.caption.bold()).foregroundStyle(cream)
          Group {
            if let end = state.deadline {
              Text(timerInterval: entry.date...end, countsDown: true)
            } else {
              Text(verbatim: String(format: "%02d:%02d", state.seconds / 60, state.seconds % 60))
            }
          }.font(.title2.bold().monospacedDigit()).multilineTextAlignment(.center)
          HStack(spacing: 8) {
            Control(command: "pomodoro.reset", icon: "arrow.counterclockwise")
              .accessibilityLabel(ru ? "Сбросить" : "Reset")
            Control(command: running ? "pomodoro.pause" : "pomodoro.start",
                    icon: running ? "pause.fill" : "play.fill", launch: fresh, primary: true)
              .accessibilityLabel(running ? (ru ? "Пауза" : "Pause") : (ru ? "Старт" : "Start"))
            Control(command: "pomodoro.skip", icon: "forward.end.fill")
              .disabled(state.finished).accessibilityLabel(ru ? "Пропустить интервал" : "Skip interval")
          }
        }.frame(width: 124)
      }
      .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
      .containerBackground(for: .widget) {
        LinearGradient(colors: [Color(red: 0.22, green: 0.20, blue: 0.18), ink],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
      }
    }
    .configurationDisplayName(ru ? "Walone · Помодоро" : "Walone · Pomodoro")
    .description(ru ? "Таймер и дневная цель концентрации" : "Timer and daily focus goal")
    .supportedFamilies([.systemMedium])
  }
}
