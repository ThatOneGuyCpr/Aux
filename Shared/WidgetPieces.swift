import AppIntents
import SwiftUI
import WidgetKit

extension Color {
    static let widgetRed = Color(red: 1, green: 0.275, blue: 0.376)
    static let widgetCard = Color(red: 0.11, green: 0.11, blue: 0.133)
    static let widgetSoft = Color(red: 0.725, green: 0.725, blue: 0.769)

    init(rgb: Int) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// The five bars from the icon.
struct AuxMark: View {
    var side: CGFloat = 28

    var body: some View {
        HStack(spacing: side * 0.065) {
            ForEach([0.24, 0.4, 0.56, 0.4, 0.24], id: \.self) { height in
                Capsule().fill(.white).frame(width: side * 0.08, height: side * height)
            }
        }
        .frame(width: side, height: side)
        .background(Color(red: 0.98, green: 0.176, blue: 0.282), in: .rect(cornerRadius: side * 0.24))
        .accessibilityHidden(true)
    }
}

struct WidgetArt: View {
    let name: String?
    var tint: Int?
    var side: CGFloat

    var body: some View {
        Group {
            if let name, let image = UIImage(contentsOfFile: AuxShared.artworkFolder.appendingPathComponent(name).path) {
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.desaturated).scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill((tint.map { Color(rgb: $0) } ?? Color.gray).gradient)
                    Image(systemName: "waveform").font(.system(size: side * 0.4, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 0.19))
        .accessibilityHidden(true)
    }
}

private struct Bar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.24))
                Capsule().fill(.white).frame(width: max(geo.size.width * fraction, 4))
            }
        }
        .frame(height: 4)
    }
}

/// Nothing here yet.
private struct EmptyNote: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title2.weight(.semibold)).foregroundStyle(Color.widgetRed)
            Text(text).font(.footnote.weight(.medium)).foregroundStyle(Color.widgetSoft).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Home Screen

/// Pick up where you left off.
struct ResumeWidgetView: View {
    let snapshot: WidgetSnapshot
    var date = Date()

    var body: some View {
        if let item = snapshot.current {
            let position = snapshot.position(at: date)
            let left = max(item.duration - position, 0)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top) {
                    WidgetArt(name: item.art, tint: item.tint, side: 52)
                    Spacer()
                    Button(intent: PlayPauseIntent()) {
                        Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(item.tint.map { Color(rgb: $0) } ?? .black)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(.white))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(snapshot.isPlaying ? "Pause" : "Resume")
                }
                Spacer(minLength: 0)
                Text(item.title).font(.system(size: 14, weight: .bold)).lineLimit(2).minimumScaleFactor(0.9)
                Bar(fraction: item.duration > 0 ? position / item.duration : 0)
                Text("\(shortLength(left)) left").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.78))
            }
            .foregroundStyle(.white)
            .widgetURL(AuxShared.playerLink)
        } else {
            EmptyNote(icon: "play.circle", text: "What you play shows up here")
        }
    }
}

struct StatsWidgetView: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        let most = max(snapshot.week.map(\.seconds).max() ?? 0, 60)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                AuxMark()
                Spacer()
                Text("This week").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.widgetSoft)
            }
            Spacer(minLength: 4)
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(snapshot.week.enumerated()), id: \.offset) { index, day in
                    let today = index == snapshot.week.count - 1
                    RoundedRectangle(cornerRadius: 4)
                        .fill(today ? Color.widgetRed : Color.widgetRed.opacity(0.38))
                        .frame(width: 13, height: max(48 * day.seconds / most, 5))
                        .widgetAccentable(today)
                    if !today { Spacer(minLength: 2) }
                }
            }
            .frame(height: 48, alignment: .bottom)
            .accessibilityHidden(true)
            Spacer(minLength: 4)
            Text(shortLength(snapshot.weekSeconds)).font(.system(size: 21, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
            Text("\(snapshot.weekFinished) episode\(snapshot.weekFinished == 1 ? "" : "s") finished")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.widgetSoft)
        }
        .foregroundStyle(.white)
        .widgetURL(AuxShared.statsLink)
    }
}

struct UpNextWidgetView: View {
    let snapshot: WidgetSnapshot
    /// Three rows in the medium size, seven in the large.
    var rows = 3

    var body: some View {
        if snapshot.upNext.isEmpty {
            EmptyNote(icon: "text.badge.plus", text: "Up Next is empty")
                .widgetURL(AuxShared.upNextLink)
        } else {
            VStack(alignment: .leading, spacing: rows > 3 ? 9 : 6) {
                HStack {
                    Text("Up Next").font(.system(size: 15, weight: .bold))
                    Spacer()
                    Text("\(snapshot.upNextCount) episode\(snapshot.upNextCount == 1 ? "" : "s") · \(shortLength(snapshot.upNextSeconds))")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.widgetSoft)
                }
                ForEach(snapshot.upNext.prefix(rows)) { item in
                    HStack(spacing: 10) {
                        Link(destination: AuxShared.episodeLink(item.key)) {
                            HStack(spacing: 10) {
                                WidgetArt(name: item.art, tint: item.tint, side: 32)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    Text("\(item.show) · \(shortLength(item.left))")
                                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.widgetSoft).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        Button(intent: PlayItemIntent(key: item.key)) {
                            Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                                .frame(width: 30, height: 30).background(Circle().fill(.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play \(item.title)")
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
        }
    }
}

struct NewWidgetView: View {
    let snapshot: WidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(snapshot.newToday > 0 ? "New today" : "New").font(.system(size: 15, weight: .bold))
                Spacer()
                if snapshot.newCount > 4 {
                    Text("\(snapshot.newCount) new").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.widgetSoft)
                }
            }
            if snapshot.new.isEmpty {
                EmptyNote(icon: "checkmark.circle", text: "You're caught up")
            } else {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(snapshot.new.prefix(4)) { item in
                        Link(destination: AuxShared.episodeLink(item.key)) {
                            VStack(alignment: .leading, spacing: 5) {
                                WidgetArt(name: item.art, tint: item.tint, side: 66)
                                Text(item.show).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                Text(shortLength(item.duration)).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.widgetSoft)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(item.show): \(item.title)")
                        }
                    }
                    ForEach(0..<max(4 - snapshot.new.count, 0), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(.white)
        .widgetURL(AuxShared.newLink)
    }
}

// MARK: Lock Screen

struct UpNextLine: View {
    let snapshot: WidgetSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let next = snapshot.upNext.first {
                Text("Up Next · \(shortLength(snapshot.upNextSeconds))").font(.headline).lineLimit(1).minimumScaleFactor(0.75).widgetAccentable()
                Text(next.title).lineLimit(1)
                Text(next.show).lineLimit(1).foregroundStyle(.secondary)
            } else {
                Text("Up Next").font(.headline).widgetAccentable()
                Text("Nothing lined up").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(AuxShared.upNextLink)
    }
}

struct ResumeRing: View {
    let snapshot: WidgetSnapshot
    var date = Date()
    var body: some View {
        let length = snapshot.current?.duration ?? 0
        Gauge(value: length > 0 ? snapshot.position(at: date) / length : 0) {
            Image(systemName: "play.fill")
        } currentValueLabel: {
            Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .accessibilityLabel(snapshot.current.map { "Resume \($0.title)" } ?? "Nothing playing")
        .widgetURL(AuxShared.playerLink)
    }
}

struct NewRing: View {
    let snapshot: WidgetSnapshot
    var body: some View {
        // How much of what's new came out today.
        Gauge(value: snapshot.newCount > 0 ? Double(snapshot.newToday) / Double(snapshot.newCount) : 0) {
            Text("New")
        } currentValueLabel: {
            Text("\(snapshot.newCount)").font(.system(.title2, design: .rounded).weight(.bold))
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .accessibilityLabel("\(snapshot.newCount) new episodes")
        .widgetURL(AuxShared.newLink)
    }
}

// MARK: Live Activities

struct DownloadsActivityView: View {
    let state: DownloadsActivity.ContentState

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                AuxMark(side: 30)
                Text(state.headline).font(.system(size: 15, weight: .semibold))
                Spacer()
                if state.finished {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.widgetRed)
                } else if let ends = state.ends {
                    Text("\(shortLength(max(ends.timeIntervalSinceNow, 60))) left").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.widgetSoft)
                }
            }
            HStack(spacing: 8) {
                ForEach(Array(state.saved.suffix(8).enumerated()), id: \.offset) { _, art in WidgetArt(name: art, side: 34) }
                ForEach(0..<max(min(state.total, 8) - min(state.saved.count, 8), 0), id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .frame(width: 34, height: 34)
                }
                Spacer(minLength: 0)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.24))
                    Capsule().fill(Color.widgetRed).frame(width: max(geo.size.width * (state.finished ? 1 : state.fraction), 7))
                }
            }
            .frame(height: 7)
            HStack {
                Text("\(state.done) of \(state.total) episode\(state.total == 1 ? "" : "s")")
                Spacer()
                Text(state.sizes).foregroundStyle(Color.widgetSoft)
            }
            .font(.system(size: 14, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(18)
    }
}

struct SleepActivityView: View {
    let state: SleepActivity.ContentState

    var body: some View {
        HStack(spacing: 14) {
            WidgetArt(name: state.art, side: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.headline).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Group {
                    if let ends = state.ends, ends > Date() {
                        Text(timerInterval: Date()...ends, countsDown: true)
                    } else {
                        Text("Paused").foregroundStyle(Color.widgetSoft)
                    }
                }
                .font(.system(size: 26, weight: .bold).monospacedDigit())
            }
            Spacer(minLength: 0)
            Button(intent: MoreSleepIntent()) {
                Text("+5 min").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 16).frame(height: 44)
                    .background(Capsule().fill(.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add 5 minutes")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
    }
}
