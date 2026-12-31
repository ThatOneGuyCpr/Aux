import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AuxWidgetBundle: WidgetBundle {
    var body: some Widget {
        ResumeWidget()
        UpNextWidget()
        NewWidget()
        StatsWidget()
        DownloadsLiveActivity()
        SleepLiveActivity()
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct SnapshotProvider: TimelineProvider {
    /// Draw ahead while something plays, so the bar keeps moving without waking Aux.
    var followsPlayback = false

    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: .sample) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let real = WidgetSnapshot.load()
        let empty = real.current == nil && real.upNext.isEmpty && real.new.isEmpty
        completion(SnapshotEntry(date: .now, snapshot: context.isPreview && empty ? .sample : real))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WidgetSnapshot.load()
        let now = Date()
        let calendar = Calendar.current
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(3600)
        var dates = [now]
        if followsPlayback, snapshot.isPlaying, let current = snapshot.current {
            let left = (current.duration - snapshot.position(at: now)) / max(snapshot.rate, 0.5)
            dates += stride(from: 120, to: min(left, 3 * 3600), by: 120).map { now.addingTimeInterval($0) }
        }
        // At midnight "today" changes.
        completion(Timeline(entries: dates.map { SnapshotEntry(date: $0, snapshot: snapshot) }, policy: .after(midnight)))
    }
}

struct ResumeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "resume", provider: SnapshotProvider(followsPlayback: true)) { entry in
            ResumeEntryView(entry: entry)
        }
        .configurationDisplayName("Resume")
        .description("Pick up where you left off.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

private struct ResumeEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    var body: some View {
        if family == .accessoryCircular {
            ResumeRing(snapshot: entry.snapshot, date: entry.date).containerBackground(.clear, for: .widget)
        } else {
            ResumeWidgetView(snapshot: entry.snapshot, date: entry.date)
                .containerBackground(entry.snapshot.current?.tint.map { Color(rgb: $0) } ?? Color.widgetCard, for: .widget)
        }
    }
}

struct UpNextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "upnext", provider: SnapshotProvider()) { entry in UpNextEntryView(entry: entry) }
            .configurationDisplayName("Up Next")
            .description("What's lined up, and how long it runs.")
            .supportedFamilies([.systemMedium, .systemLarge, .accessoryRectangular])
    }
}

private struct UpNextEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    var body: some View {
        switch family {
        case .accessoryRectangular: UpNextLine(snapshot: entry.snapshot).containerBackground(.clear, for: .widget)
        default: UpNextWidgetView(snapshot: entry.snapshot, rows: family == .systemLarge ? 7 : 3).containerBackground(Color.widgetCard, for: .widget)
        }
    }
}

struct NewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "new", provider: SnapshotProvider()) { entry in NewEntryView(entry: entry) }
            .configurationDisplayName("New Episodes")
            .description("The latest from shows you follow.")
            .supportedFamilies([.systemMedium, .accessoryCircular])
    }
}

private struct NewEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    var body: some View {
        if family == .accessoryCircular {
            NewRing(snapshot: entry.snapshot).containerBackground(.clear, for: .widget)
        } else {
            NewWidgetView(snapshot: entry.snapshot).containerBackground(Color.widgetCard, for: .widget)
        }
    }
}

struct StatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "stats", provider: SnapshotProvider()) { entry in
            StatsWidgetView(snapshot: entry.snapshot).containerBackground(Color.widgetCard, for: .widget)
        }
        .configurationDisplayName("This Week")
        .description("How much you've listened in the last seven days.")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: Live Activities

struct DownloadsLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadsActivity.self) { context in
            DownloadsActivityView(state: context.state)
                .activityBackgroundTint(Color(red: 0.08, green: 0.08, blue: 0.105))
                .widgetURL(AuxShared.downloadsLink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { AuxMark(side: 32) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.headline).font(.headline) }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.done)/\(context.state.total)").font(.headline.monospacedDigit()).foregroundStyle(Color.widgetRed)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(value: context.state.finished ? 1 : context.state.fraction).tint(Color.widgetRed)
                        Text(context.state.sizes).font(.caption.weight(.semibold)).foregroundStyle(Color.widgetSoft)
                    }
                }
            } compactLeading: {
                AuxMark(side: 22)
            } compactTrailing: {
                Text("\(context.state.done)/\(context.state.total)").font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(Color.widgetRed)
            } minimal: {
                ProgressView(value: context.state.finished ? 1 : context.state.fraction).progressViewStyle(.circular).tint(Color.widgetRed)
            }
            .widgetURL(AuxShared.downloadsLink)
        }
        .supplementalActivityFamilies([.small])
    }
}

struct SleepLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SleepActivity.self) { context in
            SleepActivityView(state: context.state)
                .activityBackgroundTint(Color(red: 0.08, green: 0.08, blue: 0.105))
                .widgetURL(AuxShared.playerLink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "moon.zzz.fill").font(.title2).foregroundStyle(Color.widgetRed) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.headline).font(.subheadline.weight(.semibold)).lineLimit(1)
                        countdown(context.state).font(.title2.weight(.bold).monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Button(intent: MoreSleepIntent()) { Text("+5 min").frame(maxWidth: .infinity) }
                        Button(intent: CancelSleepIntent()) { Text("Turn Off").frame(maxWidth: .infinity) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .tint(.white.opacity(0.2))
                }
            } compactLeading: {
                Image(systemName: "moon.zzz.fill").foregroundStyle(Color.widgetRed)
            } compactTrailing: {
                countdown(context.state).font(.system(size: 14, weight: .bold).monospacedDigit()).frame(maxWidth: 46)
            } minimal: {
                Image(systemName: "moon.zzz.fill").foregroundStyle(Color.widgetRed)
            }
            .widgetURL(AuxShared.playerLink)
        }
        .supplementalActivityFamilies([.small])
    }

    @ViewBuilder private func countdown(_ state: SleepActivity.ContentState) -> some View {
        if let ends = state.ends, ends > Date() {
            Text(timerInterval: Date()...ends, countsDown: true).multilineTextAlignment(.center)
        } else {
            Text("Paused")
        }
    }
}
