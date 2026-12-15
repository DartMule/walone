import ActivityKit
import SwiftUI
import WidgetKit

private let mint = Color(red: 0.53, green: 0.94, blue: 0.80)
private let ink = Color(red: 0.06, green: 0.10, blue: 0.15)

@main
struct WaloneWidgets: WidgetBundle {
  var body: some Widget {
    PlayerWidget()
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
      .background(primary ? mint : .white.opacity(0.13), in: Circle())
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
      }.foregroundStyle(mint)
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
        LinearGradient(colors: [Color(red: 0.09, green: 0.23, blue: 0.25), ink],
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
        .activityBackgroundTint(ink).activitySystemActionForegroundColor(mint)
    } dynamicIsland: { context in
      let state = context.state
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Label(state.label, systemImage: state.symbol).foregroundStyle(mint)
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
        Image(systemName: state.symbol).foregroundStyle(mint)
      } compactTrailing: {
        Clock(state: state).font(.caption.bold()).frame(width: 55)
      } minimal: {
        Image(systemName: state.running ? state.symbol : "pause.fill").foregroundStyle(mint)
      }.keylineTint(mint)
    }
  }
}
