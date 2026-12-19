import SwiftUI
import UIKit

/// Build 0.1: a single screen that proves background audio and lock screen
/// controls work inside LiveContainer before the real app gets built.
struct AudioTestView: View {
    @Environment(PlayerEngine.self) private var engine

    @State private var feedURL = "https://feeds.npr.org/510318/podcast.xml"
    @State private var feed: Feed?
    @State private var loading = false
    @State private var loadError: String?
    @State private var checks = LockScreenCheck.all
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section("How to test") {
                    Text("1. Load a feed and tap an episode.\n2. Lock the phone for at least 30 seconds.\n3. On the lock screen, try every control below.\n4. Unlock and come back here for the result.\n5. Repeat by switching to another app instead of locking.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Section("Feed") {
                    TextField("RSS feed URL", text: $feedURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        Task { await loadFeed() }
                    } label: {
                        HStack {
                            Text(feed == nil ? "Load feed" : "Reload feed")
                            if loading { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(loading)
                    if let loadError {
                        Text(loadError).font(.footnote).foregroundStyle(.red)
                    }
                }

                if let feed {
                    Section(feed.title.isEmpty ? "Episodes" : feed.title) {
                        ForEach(feed.episodes.prefix(8)) { episode in
                            Button {
                                engine.play(episode, show: feed.title, showArtwork: feed.artworkURL)
                            } label: {
                                EpisodeRow(episode: episode, isCurrent: engine.episode?.id == episode.id)
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }

                if engine.episode != nil {
                    Section("Now playing") {
                        PlayerControls()
                    }
                }

                if let verdict = engine.verdict {
                    Section("Background result") {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verdict.title).font(.headline)
                                Text(verdict.detail).font(.subheadline).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: verdict.icon).foregroundStyle(verdict.color)
                        }
                    }
                }

                Section {
                    ForEach($checks) { $check in
                        CheckRow(check: $check)
                    }
                } header: {
                    Text("Lock screen checks")
                } footer: {
                    Text("Mark each one after trying it on the lock screen or in Control Center.")
                }

                Section("Diagnostics") {
                    LabeledContent("Background modes", value: backgroundModes)
                    LabeledContent("Process", value: ProcessInfo.processInfo.processName)
                    Text(Bundle.main.bundlePath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                Section("Event log") {
                    if engine.log.isEmpty {
                        Text("Nothing yet").foregroundStyle(.secondary)
                    }
                    ForEach(Array(engine.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced())
                    }
                }

                Section {
                    Button(copied ? "Copied" : "Copy report") {
                        UIPasteboard.general.string = report
                        copied = true
                    }
                } footer: {
                    Text("Paste the report into the chat so Claude can see what happened.")
                }
            }
            .navigationTitle("Aux audio test")
        }
    }

    private var backgroundModes: String {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        return modes.isEmpty ? "none" : modes.joined(separator: ", ")
    }

    private var report: String {
        var lines = ["Aux audio test report",
                     "Version: \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")",
                     "iOS: \(UIDevice.current.systemVersion)",
                     "Process: \(ProcessInfo.processInfo.processName)",
                     "Bundle: \(Bundle.main.bundlePath)",
                     "Background modes: \(backgroundModes)"]
        if let verdict = engine.verdict {
            lines.append("Result: \(verdict.title). \(verdict.detail)")
        } else {
            lines.append("Result: no background trip recorded")
        }
        lines.append("")
        lines += checks.map { "\($0.state.mark) \($0.title)" }
        lines.append("")
        lines.append("Log (newest first):")
        lines += engine.log
        return lines.joined(separator: "\n")
    }

    private func loadFeed() async {
        guard let url = URL(string: feedURL.trimmingCharacters(in: .whitespaces)), url.scheme != nil else {
            loadError = "That doesn't look like a URL."
            return
        }
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            feed = try await FeedParser.fetch(url)
            engine.note("Loaded feed: \(feed?.episodes.count ?? 0) episodes")
        } catch {
            loadError = error.localizedDescription
            engine.note("Feed error: \(error.localizedDescription)")
        }
    }
}

// MARK: Player

private struct PlayerControls: View {
    @Environment(PlayerEngine.self) private var engine
    @State private var scrub: Double?

    var body: some View {
        VStack(spacing: 16) {
            AsyncImage(url: engine.artworkURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.auxRed.opacity(0.3)
            }
            .frame(width: 200, height: 200)
            .clipShape(.rect(cornerRadius: 12))
            .shadow(radius: 16, y: 8)

            VStack(spacing: 2) {
                Text(engine.episode?.title ?? "").font(.headline).multilineTextAlignment(.center).lineLimit(2)
                Text(engine.showTitle).font(.subheadline).foregroundStyle(.secondary)
            }

            VStack(spacing: 4) {
                Slider(value: Binding(get: { scrub ?? engine.currentTime }, set: { scrub = $0 }),
                       in: 0...max(engine.duration, max(engine.currentTime, 1))) { editing in
                    if !editing, let target = scrub {
                        engine.seek(to: target)
                        scrub = nil
                    }
                }
                HStack {
                    Text(formatTime(scrub ?? engine.currentTime))
                    Spacer()
                    Text("-" + formatTime(max(engine.duration - (scrub ?? engine.currentTime), 0)))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 36) {
                Button { engine.skip(by: -15) } label: {
                    Image(systemName: "gobackward.15").font(.title)
                }
                Button { engine.togglePlayPause() } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 44))
                        .contentTransition(.symbolEffect(.replace))
                }
                Button { engine.skip(by: 30) } label: {
                    Image(systemName: "goforward.30").font(.title)
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)

            Button { engine.cycleSpeed() } label: {
                Text(speedLabel(engine.rate))
                    .font(.subheadline.bold())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .overlay(Capsule().stroke(.secondary, lineWidth: 1.5))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

// MARK: Rows

private struct EpisodeRow: View {
    let episode: Episode
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title).font(.body.weight(.semibold)).lineLimit(2)
                HStack(spacing: 6) {
                    if let date = episode.pubDate { Text(date, format: .dateTime.month().day()) }
                    if let duration = episode.duration { Text(formatTime(duration)) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if isCurrent {
                Image(systemName: "waveform").foregroundStyle(Color.auxRed)
            }
        }
    }
}

struct LockScreenCheck: Identifiable {
    enum Status {
        case untested, works, fails
        var mark: String {
            switch self {
            case .untested: "[ ]"
            case .works: "[works]"
            case .fails: "[FAILS]"
            }
        }
    }

    let id: Int
    let title: String
    var state: Status = .untested

    static let all: [LockScreenCheck] = [
        "Lock screen shows the episode, show name and artwork",
        "Play and pause work from the lock screen",
        "Back 15 and forward 30 buttons appear and work",
        "Scrubbing on the lock screen works",
        "Control Center shows the same player",
        "Headphone or AirPods controls work",
        "A phone call or Siri pauses it, then it resumes",
    ].enumerated().map { LockScreenCheck(id: $0.offset, title: $0.element) }
}

private struct CheckRow: View {
    @Binding var check: LockScreenCheck

    var body: some View {
        HStack(spacing: 14) {
            Text(check.title).font(.subheadline)
            Spacer()
            Button { check.state = check.state == .works ? .untested : .works } label: {
                Image(systemName: check.state == .works ? "checkmark.circle.fill" : "checkmark.circle")
                    .font(.title3)
                    .foregroundStyle(check.state == .works ? .green : .secondary)
            }
            Button { check.state = check.state == .fails ? .untested : .fails } label: {
                Image(systemName: check.state == .fails ? "xmark.circle.fill" : "xmark.circle")
                    .font(.title3)
                    .foregroundStyle(check.state == .fails ? .red : .secondary)
            }
        }
        .buttonStyle(.borderless)
    }
}

// MARK: Helpers

extension BackgroundVerdict {
    var icon: String {
        switch outcome {
        case .passed: "checkmark.circle.fill"
        case .stopped: "xmark.octagon.fill"
        case .partial: "exclamationmark.triangle.fill"
        case .tooShort: "clock"
        }
    }

    var color: Color {
        switch outcome {
        case .passed: .green
        case .stopped: .red
        case .partial: .orange
        case .tooShort: .secondary
        }
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func speedLabel(_ rate: Float) -> String {
    rate == rate.rounded() ? String(format: "%.0f×", rate) : String(format: "%.1f×", rate)
}
