import SwiftUI
import UIKit

/// Follow along, search what's said, and pull out quotes.
struct TranscriptView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    let episode: Episode

    @State private var lines: [SpokenLine] = []
    @State private var follow = true
    @State private var missing = false
    @State private var fromDevice = false
    /// False when ads were added after the transcript was made, so its times are off.
    @State private var aligned = true

    @State private var query = ""
    @State private var matches: [Int] = []
    @State private var match = 0

    @State private var quoting = false
    @State private var picked: ClosedRange<Int>?
    @State private var copied = false
    private var transcriber: Transcriber { .shared }

    private var activeID: Int? {
        guard engine.isCurrent(episode), aligned else { return nil }
        return SpokenLines.index(at: engine.currentTime, in: lines)
    }

    var body: some View {
        let active = activeID
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if missing {
                            TranscribePrompt(episode: episode)
                        } else if lines.isEmpty {
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                        }
                        if !lines.isEmpty { notice }
                        ForEach(lines) { line in
                            row(line, active: active)
                                .id(line.id)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                .onChange(of: active) { _, id in
                    guard follow, !quoting, matches.isEmpty, let id else { return }
                    withAnimation(.easeInOut) { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: match) { _, _ in jump(proxy) }
                .onChange(of: matches) { _, _ in jump(proxy) }
                .onChange(of: lines.count) { _, _ in
                    if let active { proxy.scrollTo(active, anchor: .center) }
                }
                .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
            }
            .safeAreaInset(edge: .bottom) { bar }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Find in transcript")
            .onChange(of: query) { _, text in find(text) }
            .navigationTitle(quoting ? "Pick a Quote" : "Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !lines.isEmpty {
                        Button(quoting ? "Cancel" : "Quote") {
                            quoting.toggle()
                            picked = nil
                            copied = false
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            #if DEBUG
            .onChange(of: lines.count) { _, count in
                guard count > 12, RunMode.sheet == "quote" else { return }
                quoting = true
                picked = 9...11
            }
            #endif
        }
        .task(id: transcriber.savedCount) { await load() }
    }

    @ViewBuilder private var notice: some View {
        if fromDevice {
            Label("Transcribed on your iPhone, so expect a few mistakes.", systemImage: "iphone")
                .font(.footnote).foregroundStyle(.secondary)
        } else if !aligned {
            Label("Ads were added to this episode after its transcript was made, so the times here are off.", systemImage: "clock.badge.exclamationmark")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func row(_ line: SpokenLine, active: Int?) -> some View {
        let newSpeaker = line.speaker != nil && (line.id == 0 || lines[line.id - 1].speaker != line.speaker)
        let chosen = picked?.contains(line.id) == true
        let lit = quoting ? chosen : (active == nil || line.id == active || !matches.isEmpty)
        return VStack(alignment: .leading, spacing: 4) {
            if newSpeaker, let speaker = line.speaker {
                Text(speaker.uppercased()).font(.caption.weight(.bold)).foregroundStyle(.secondary).padding(.top, 10)
            }
            Text(styled(line))
                .font(.title3.weight(.semibold))
                .foregroundStyle(lit ? Color.primary : Color.primary.opacity(0.5))
                .padding(.horizontal, quoting ? 8 : 0)
                .padding(.vertical, quoting ? 4 : 0)
                .background { if chosen { RoundedRectangle(cornerRadius: 8).fill(Color.auxRed.opacity(0.3)) } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { tap(line) }
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }

    private func styled(_ line: SpokenLine) -> AttributedString {
        var text = AttributedString(line.text)
        let term = query.trimmingCharacters(in: .whitespaces)
        guard term.count >= 2 else { return text }
        var from = text.startIndex
        while from < text.endIndex, let found = text[from...].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[found].backgroundColor = matches.indices.contains(match) && matches[match] == line.id ? .yellow : .yellow.opacity(0.35)
            text[found].foregroundColor = matches.indices.contains(match) && matches[match] == line.id ? .black : .primary
            from = found.upperBound
        }
        return text
    }

    private func tap(_ line: SpokenLine) {
        if quoting {
            copied = false
            guard let current = picked else {
                picked = line.id...line.id
                return
            }
            if line.id < current.lowerBound {
                picked = line.id...current.upperBound
            } else if line.id > current.upperBound {
                picked = current.lowerBound...line.id
            } else {
                // Tapping inside starts over from there.
                picked = current == line.id...line.id ? nil : line.id...line.id
            }
            return
        }
        guard let start = line.start, aligned else { return }
        engine.play(episode, at: start)
        follow = true
    }

    // MARK: Bottom bar

    @ViewBuilder private var bar: some View {
        if quoting {
            VStack(spacing: 10) {
                if let picked {
                    let words = QuoteText.words(lines[picked]).split(whereSeparator: \.isWhitespace).count
                    Text(fromDevice ? "\(words) words. Transcribed by your phone, so listen before you quote it." : "\(words) words")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack {
                        barButton("Hear It", "play.fill") {
                            if let start = lines[picked.lowerBound].start { engine.play(episode, at: max(start - 1, 0)) }
                        }
                        .disabled(lines[picked.lowerBound].start == nil || !aligned)
                        barButton(copied ? "Copied" : "Copy", copied ? "checkmark" : "doc.on.doc") {
                            UIPasteboard.general.string = QuoteText.full(lines[picked], episode: episode)
                            copied = true
                        }
                        ShareLink(item: QuoteText.full(lines[picked], episode: episode)) { barLabel("Share", "square.and.arrow.up") }
                        barButton("Bookmark", "bookmark") {
                            if let start = lines[picked.lowerBound].start, engine.isCurrent(episode) {
                                engine.addBookmark(note: "", quote: QuoteText.words(lines[picked]), at: start)
                                quoting = false
                                self.picked = nil
                            }
                        }
                        .disabled(!engine.isCurrent(episode) || !aligned)
                    }
                } else {
                    Text("Tap the first line, then the last.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .barBackground()
        } else if !query.isEmpty {
            HStack {
                Text(matches.isEmpty ? "No matches" : "\(match + 1) of \(matches.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                Spacer()
                Button("Previous", systemImage: "chevron.up") { match = (match - 1 + matches.count) % matches.count }
                    .labelStyle(.iconOnly).frame(width: 44, height: 32).disabled(matches.count < 2)
                Button("Next", systemImage: "chevron.down") { match = (match + 1) % matches.count }
                    .labelStyle(.iconOnly).frame(width: 44, height: 32).disabled(matches.count < 2)
            }
            .barBackground()
        } else if !follow, activeID != nil {
            Button("Follow Along", systemImage: "arrow.down.to.line") { follow = true }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 8)
        }
    }

    private func barButton(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { barLabel(title, icon) }
    }

    private func barLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3).frame(height: 24)
            Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: Search

    private func find(_ text: String) {
        let term = text.trimmingCharacters(in: .whitespaces)
        guard term.count >= 2 else {
            matches = []
            match = 0
            return
        }
        match = 0
        matches = lines.filter { $0.text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil }.map(\.id)
    }

    private func jump(_ proxy: ScrollViewProxy) {
        guard matches.indices.contains(match) else { return }
        withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(matches[match], anchor: .center) }
    }

    // MARK: Loading

    /// The show's own transcript first, then one saved on the phone, otherwise an offer to make one.
    private func load() async {
        let length = engine.isCurrent(episode) ? engine.duration : episode.duration
        if let url = episode.transcriptURL, let cues = try? await TranscriptLoader.load(url: url, type: episode.transcriptType), !cues.isEmpty {
            let segments = TranscriptAnalysis.segments(from: cues, duration: length)
            aligned = TranscriptAnalysis.linesUp(segments, duration: length)
            fromDevice = false
            missing = false
            if aligned || !episode.hasLocalTranscript {
                lines = await Task.detached(priority: .userInitiated) { SpokenLines.make(from: segments) }.value
                if aligned { Transcriber.shared.keepFeedTranscript(cues, for: episode) }
                return
            }
            // One made on the phone from this very audio beats the show's, when the show's doesn't line up.
        }
        if episode.hasLocalTranscript {
            let key = episode.key
            let loaded = await Task.detached(priority: .userInitiated) { () -> (StoredTranscript, [SpokenLine])? in
                guard let stored = TranscriptStore.load(key) else { return nil }
                return (stored, SpokenLines.make(from: stored.segments))
            }.value
            if let (stored, made) = loaded {
                fromDevice = stored.source == "device"
                aligned = fromDevice || TranscriptAnalysis.linesUp(stored.segments, duration: length)
                lines = made
                missing = false
                return
            }
        }
        lines = []
        missing = true
    }
}

private extension View {
    func barBackground() -> some View {
        buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: .rect(cornerRadius: 22))
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
    }
}
