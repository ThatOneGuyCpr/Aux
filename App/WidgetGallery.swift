#if DEBUG
import SwiftUI

/// Every widget at its real size, for checking how they look.
struct WidgetGallery: View {
    var live = false
    private let sample = WidgetSnapshot.sample

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if live { activities } else { widgets }
            }
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .background(LinearGradient(colors: [Color(rgb: 0x16324A), Color(rgb: 0x1C2140), Color(rgb: 0x3A1B46)], startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private var widgets: some View {
        HStack(spacing: 22) {
            card(ResumeWidgetView(snapshot: sample), 158, 158, Color(rgb: sample.current?.tint ?? 0))
            card(StatsWidgetView(snapshot: sample), 158, 158, .widgetCard)
        }
        card(UpNextWidgetView(snapshot: sample), 338, 158, .widgetCard)
        card(NewWidgetView(snapshot: sample), 338, 158, .widgetCard)
        HStack(spacing: 20) {
            UpNextLine(snapshot: sample).font(.system(size: 14, weight: .medium)).frame(width: 160, height: 72)
            ResumeRing(snapshot: sample).frame(width: 72, height: 72)
            NewRing(snapshot: sample).frame(width: 72, height: 72)
        }
        .foregroundStyle(.white)
        HStack(spacing: 22) {
            card(ResumeWidgetView(snapshot: WidgetSnapshot()), 158, 158, .widgetCard)
            card(UpNextWidgetView(snapshot: WidgetSnapshot()), 158, 158, .widgetCard)
        }
    }

    @ViewBuilder private var activities: some View {
        let half = DownloadsActivity.ContentState(done: 5, total: 8, bytesDone: 412_000_000, bytesTotal: 620_000_000, ends: .now.addingTimeInterval(130),
                                                  saved: ["a", "b", "c", "d", "e"])
        let done = DownloadsActivity.ContentState(done: 8, total: 8, bytesDone: 620_000_000, bytesTotal: 620_000_000, saved: Array(repeating: "a", count: 8))
        banner(DownloadsActivityView(state: half))
        banner(DownloadsActivityView(state: done))
        banner(SleepActivityView(state: .init(ends: .now.addingTimeInterval(1122), headline: "Stops after Chapter 7")))
        banner(SleepActivityView(state: .init(ends: nil, headline: "Stops after this episode")))
        card(UpNextWidgetView(snapshot: sample, rows: 7), 338, 354, .widgetCard)
    }

    private func card(_ view: some View, _ width: CGFloat, _ height: CGFloat, _ color: Color) -> some View {
        view.padding(16).frame(width: width, height: height).background(color.gradient, in: .rect(cornerRadius: 24))
    }

    private func banner(_ view: some View) -> some View {
        view.background(Color(red: 0.08, green: 0.08, blue: 0.105), in: .rect(cornerRadius: 26)).padding(.horizontal, 14)
    }
}
#endif
