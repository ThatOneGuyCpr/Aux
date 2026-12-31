import SwiftUI
import WatchKit

extension Color {
    static let auxWatchRed = Color(red: 1, green: 0.275, blue: 0.376)
    init(rgb: Int) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

struct WatchArt: View {
    let item: WidgetSnapshot.Item?
    var side: CGFloat

    var body: some View {
        Group {
            if let name = item?.art, let image = UIImage(contentsOfFile: AuxShared.artworkFolder.appendingPathComponent(name).path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill((item?.tint.map { Color(rgb: $0) } ?? Color.gray).gradient)
                    Image(systemName: "waveform").font(.system(size: side * 0.4, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: side * 0.2))
        .accessibilityHidden(true)
    }
}

/// Turns the crown into volume, for the phone or for headphones on the watch.
private struct CrownVolume: WKInterfaceObjectRepresentable {
    let local: Bool
    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        let control = WKInterfaceVolumeControl(origin: local ? .local : .companion)
        control.setTintColor(UIColor(Color.auxWatchRed))
        return control
    }
    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {}
}

struct NowPlayingPage: View {
    @Environment(WatchModel.self) private var model
    @State private var choosingSpeed = false
    @State private var choosingSleep = false
    @State private var bookmarked = false

    var body: some View {
        if let item = model.item {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                content(item, position: model.position(at: timeline.date))
            }
            .containerBackground((item.tint.map { Color(rgb: $0) } ?? .gray).gradient.opacity(0.7), for: .tabView)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if model.local {
                        Button("Phone", systemImage: "iphone") { model.backToPhone() }.accessibilityLabel("Go back to controlling the phone")
                    }
                }
            }
            .confirmationDialog("Speed", isPresented: $choosingSpeed) {
                ForEach([0.8, 1, 1.2, 1.5, 1.8, 2, 2.5], id: \.self) { speed in Button(name(speed)) { model.setSpeed(speed) } }
            }
            .confirmationDialog("Sleep Timer", isPresented: $choosingSleep) {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in Button("\(minutes) Minutes") { model.send(.sleep(minutes: minutes)) } }
                Button("End of Chapter") { model.send(.sleepEndOfChapter) }
                if model.state.sleepOn { Button("Turn Off", role: .destructive) { model.send(.sleepOff) } }
            }
        } else {
            ContentUnavailableView("Nothing Playing", systemImage: "play.circle", description: Text("Start something in Aux on your iPhone."))
        }
    }

    private func name(_ speed: Double) -> String { speed == speed.rounded() ? "\(Int(speed))×" : String(format: "%.1f×", speed) }

    private func content(_ item: WidgetSnapshot.Item, position: Double) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                WatchArt(item: item, side: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    Button { choosingSpeed = true } label: {
                        Text("-\(clock(max(item.duration - position, 0))) · \(name(model.rate))")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            ProgressView(value: item.duration > 0 ? min(position / item.duration, 1) : 0).tint(.white)
            Spacer(minLength: 0)
            HStack {
                control("gobackward.\(model.state.skipBack)", 26, "Back \(model.state.skipBack) seconds") { model.skip(forward: false) }
                Spacer()
                control(model.playing ? "pause.fill" : "play.fill", 34, model.playing ? "Pause" : "Play") { model.playPause() }
                Spacer()
                control("goforward.\(model.state.skipForward)", 26, "Forward \(model.state.skipForward) seconds") { model.skip(forward: true) }
            }
            .padding(.horizontal, 6)
            Spacer(minLength: 0)
            if let problem = model.player.problem, model.local {
                Text(problem).font(.caption2).foregroundStyle(.yellow).multilineTextAlignment(.center)
            } else {
                HStack {
                    if model.state.adPlaying, !model.local {
                        Button("Skip Ad") { model.send(.skipAd) }.font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                            .padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(.yellow)).buttonStyle(.plain)
                    } else {
                        control(bookmarked ? "bookmark.fill" : "bookmark", 17, "Bookmark") {
                            model.bookmark()
                            bookmarked = true
                            Task { try? await Task.sleep(for: .seconds(2)); bookmarked = false }
                        }
                    }
                    Spacer()
                    CrownVolume(local: model.local).frame(width: 24, height: 24)
                    Spacer()
                    control(model.state.sleepOn ? "moon.zzz.fill" : "moon.zzz", 17, "Sleep timer") { choosingSleep = true }
                        .foregroundStyle(model.state.sleepOn ? Color.auxWatchRed : .white)
                }
                .padding(.horizontal, 8)
            }
        }
        .padding(.horizontal, 6)
    }

    private func control(_ icon: String, _ size: CGFloat, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: icon).font(.system(size: size, weight: .semibold)).frame(minWidth: 40, minHeight: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func clock(_ seconds: Double) -> String {
        let total = Int(seconds), h = total / 3600, m = total % 3600 / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

private struct EpisodeLine: View {
    let item: WidgetSnapshot.Item
    var detail: String
    var here = false

    var body: some View {
        HStack(spacing: 8) {
            WatchArt(item: item, side: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if here { Image(systemName: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green).accessibilityLabel("On this watch") }
        }
    }
}

struct UpNextPage: View {
    @Environment(WatchModel.self) private var model
    @Binding var page: Int

    var body: some View {
        List {
            ForEach(model.state.snapshot.upNext) { item in
                Button {
                    model.play(item)
                    page = 0
                } label: {
                    EpisodeLine(item: item, detail: shortLength(item.left), here: model.stored.contains { $0.item.key == item.key })
                }
            }
        }
        .overlay { if model.state.snapshot.upNext.isEmpty { ContentUnavailableView("Up Next Is Empty", systemImage: "list.bullet") } }
        .navigationTitle("Up Next")
        .containerBackground(Color.auxWatchRed.gradient.opacity(0.35), for: .tabView)
    }
}

struct OnWatchPage: View {
    @Environment(WatchModel.self) private var model
    @Binding var page: Int

    var body: some View {
        List {
            ForEach(model.stored) { episode in
                Button {
                    model.play(episode.item)
                    page = 0
                } label: {
                    EpisodeLine(item: episode.item, detail: shortLength(episode.item.left), here: true)
                }
            }
            ForEach(model.state.onWatch.filter { entry in !model.stored.contains { $0.item.key == entry.item.key } }) { entry in
                EpisodeLine(item: entry.item, detail: entry.fraction > 0 ? "\(Int(entry.fraction * 100))% copied" : "Waiting to copy").opacity(0.6)
            }
            if !model.stored.isEmpty {
                Text("Plays without your phone.").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
        }
        .overlay {
            if model.stored.isEmpty, model.state.onWatch.isEmpty {
                ContentUnavailableView("Nothing Here Yet", systemImage: "applewatch.and.arrow.forward",
                                       description: Text("On your iPhone, open an episode's menu and choose Send to Watch."))
            }
        }
        .navigationTitle("On Watch")
        .containerBackground(Color.green.gradient.opacity(0.25), for: .tabView)
    }
}
