import SwiftUI
import WidgetKit

@main
struct AuxWatchWidgets: WidgetBundle {
    var body: some Widget {
        ResumeFace()
        NewFace()
        UpNextFace()
    }
}

struct FaceEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct FaceProvider: TimelineProvider {
    func placeholder(in context: Context) -> FaceEntry { FaceEntry(date: .now, snapshot: .sample) }
    func getSnapshot(in context: Context, completion: @escaping (FaceEntry) -> Void) {
        completion(FaceEntry(date: .now, snapshot: context.isPreview ? .sample : .load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FaceEntry>) -> Void) {
        let snapshot = WidgetSnapshot.load(), now = Date()
        // Keeps the ring moving while something plays.
        let dates = snapshot.isPlaying ? (0..<12).map { now.addingTimeInterval(Double($0) * 300) } : [now]
        completion(Timeline(entries: dates.map { FaceEntry(date: $0, snapshot: snapshot) }, policy: .after(now.addingTimeInterval(3600))))
    }
}

private let red = Color(red: 1, green: 0.275, blue: 0.376)

struct ResumeFace: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "face-resume", provider: FaceProvider()) { ResumeFaceView(entry: $0).containerBackground(.clear, for: .widget) }
            .configurationDisplayName("Resume")
            .description("How far along you are.")
            .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

private struct ResumeFaceView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FaceEntry

    var body: some View {
        let length = entry.snapshot.current?.duration ?? 0
        let fraction = length > 0 ? entry.snapshot.position(at: entry.date) / length : 0
        Group {
            if family == .accessoryCorner {
                Image(systemName: "play.fill").font(.title3).widgetLabel { ProgressView(value: fraction).tint(red) }
            } else {
                Gauge(value: fraction) { Image(systemName: "play.fill") } currentValueLabel: {
                    Image(systemName: entry.snapshot.isPlaying ? "pause.fill" : "play.fill")
                }
                .gaugeStyle(.accessoryCircularCapacity).tint(red)
            }
        }
        .widgetAccentable()
        .widgetURL(AuxShared.playerLink)
        .accessibilityLabel(entry.snapshot.current.map { "Resume \($0.title)" } ?? "Nothing playing")
    }
}

struct NewFace: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "face-new", provider: FaceProvider()) { entry in
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: -2) {
                    Text("\(entry.snapshot.newCount)").font(.system(.title2, design: .rounded).weight(.bold)).widgetAccentable()
                    Text("new").font(.system(size: 11, weight: .semibold))
                }
            }
            .containerBackground(.clear, for: .widget)
            .widgetURL(AuxShared.newLink)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(entry.snapshot.newCount) new episodes")
        }
        .configurationDisplayName("New Episodes")
        .description("How many are waiting.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct UpNextFace: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "face-upnext", provider: FaceProvider()) { UpNextFaceView(entry: $0).containerBackground(.clear, for: .widget) }
            .configurationDisplayName("Up Next")
            .description("What's next, and how long it all runs.")
            .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

private struct UpNextFaceView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FaceEntry

    private var clock: String {
        let minutes = Int(entry.snapshot.upNextSeconds / 60)
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Text(entry.snapshot.upNext.first.map { "Next: \($0.title)" } ?? "Up Next is empty")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: -1) {
                        Text(clock).font(.system(size: 17, weight: .bold, design: .rounded)).widgetAccentable()
                        Text("next up").font(.system(size: 9, weight: .semibold))
                    }
                }
            default:
                VStack(alignment: .leading, spacing: 0) {
                    if let next = entry.snapshot.upNext.first {
                        Text("Up Next · \(shortLength(entry.snapshot.upNextSeconds))").font(.headline).foregroundStyle(red).widgetAccentable()
                        Text(next.title).lineLimit(1)
                        Text(next.show).lineLimit(1).foregroundStyle(.secondary)
                    } else {
                        Text("Up Next").font(.headline).widgetAccentable()
                        Text("Nothing lined up").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .widgetURL(AuxShared.upNextLink)
    }
}
