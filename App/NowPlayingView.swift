import AVKit
import MediaPlayer
import SwiftData
import SwiftUI

struct NowPlayingView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var showingTranscript = false
    @State private var showingQueue = false
    @State private var showingChapters = false
    @State private var addingBookmark = false
    @State private var showingEffects = false
    @State private var showingFullVideo = false
    @State private var bookmarkTime: Double = 0
    @State private var bookmarkNote = ""
    @AppStorage(PlayerEngine.skipBackKey) private var skipBack = 15
    @AppStorage(PlayerEngine.skipForwardKey) private var skipForward = 30

    var body: some View {
        ZStack {
            NowPlayingBackground(style: Appearance.shared.nowPlayingStyle, tint: engine.tint,
                                 palette: engine.palette, artwork: engine.current?.artwork)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.5), value: engine.tint)

            if let episode = engine.current {
                content(episode)
            } else {
                Text("Nothing playing").foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.white)
        // The bar on the main screens sits behind this one.
        .overlay(alignment: .top) { UndoBar(edge: .top).padding(.top, 36) }
        .environment(\.colorScheme, .dark)
        .sheet(isPresented: $showingTranscript) {
            if let episode = engine.current { TranscriptView(episode: episode) }
        }
        .sheet(isPresented: $showingQueue) { UpNextSheet() }
        .sheet(isPresented: $showingChapters) { ChaptersSheet() }
        .sheet(isPresented: $showingEffects) { EffectsSheet() }
        .fullScreenCover(isPresented: $showingFullVideo) { FullScreenVideo(player: engine.videoPlayer) }
        #if DEBUG
        .onAppear {
            switch RunMode.sheet {
            case "transcript": showingTranscript = true
            case "queue": showingQueue = true
            case "chapters": showingChapters = true
            case "effects": showingEffects = true
            default: break
            }
        }
        #endif
        .alert("Bookmark at \(formatClock(bookmarkTime))", isPresented: $addingBookmark) {
            TextField("Note (optional)", text: $bookmarkNote)
            Button("Save") { engine.addBookmark(note: bookmarkNote, at: bookmarkTime) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func content(_ episode: Episode) -> some View {
        VStack(spacing: 0) {
            Button {
                dismiss()
            } label: {
                Capsule().fill(.white.opacity(0.4)).frame(width: 40, height: 5)
                    .frame(width: 80, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close player")

            Spacer(minLength: 12)

            Group {
                if engine.hasVideo {
                    VideoSurface(player: engine.videoPlayer)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .background(Color.black)
                        .clipShape(.rect(cornerRadius: 14))
                        .overlay(alignment: .bottomTrailing) {
                            Button { showingFullVideo = true } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.footnote.weight(.bold))
                                    .padding(8)
                                    .background(Circle().fill(.black.opacity(0.5)))
                            }
                            .buttonStyle(.plain)
                            .padding(8)
                            .accessibilityLabel("Full screen video")
                        }
                } else {
                    // The shadow comes from a plain shape behind the art: far cheaper to redraw while it scales.
                    ArtworkView(url: episode.artwork, cornerRadius: 14)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(.black)
                                .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
                        )
                        .scaleEffect(engine.isPlaying ? 1 : 0.86)
                        .animation(.spring(response: 0.4, dampingFraction: 0.82), value: engine.isPlaying)
                }
            }
            .padding(.horizontal, 6)
            .overlay(alignment: .top) {
                if engine.reconnecting {
                    Label("Reconnecting", systemImage: "wifi.exclamationmark")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.6)))
                        .padding(.top, 10)
                        .transition(.opacity)
                } else if engine.trimmingPause {
                    Label("Trimming pause", systemImage: "forward.fill")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.45)))
                        .padding(.top, 10)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: engine.trimmingPause)

            Spacer(minLength: 24)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(episode.title).font(.title3.weight(.bold)).lineLimit(1)
                    Button(episode.showTitle) {
                        if let podcast = episode.podcast { router.open(podcast) }
                    }
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .buttonStyle(.plain)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                moreMenu(episode)
            }

            if let next = engine.nextInSeries {
                SeriesOfferCard(next: next)
                    .environment(\.colorScheme, .dark)
                    .padding(.top, 14)
            }

            if (!engine.adRanges.isEmpty && engine.adMode != .keep) || engine.adNotice != nil {
                AdBanner()
                    .padding(.top, 14)
                    .padding(.bottom, -12)
            }

            // The scrubber reads the time itself, so the rest of this screen doesn't redraw twice a second.
            Scrubber { showingChapters = true }
                .padding(.top, 22)

            controls.padding(.top, 22)

            HStack(spacing: 12) {
                Image(systemName: "speaker.fill").font(.caption)
                VolumeSlider().frame(height: 30)
                Image(systemName: "speaker.wave.3.fill").font(.caption)
            }
            .foregroundStyle(.white.opacity(0.6))
            .padding(.top, 22)

            Spacer(minLength: 16)

            bottomBar(episode)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 8)
    }

    private var controls: some View {
        HStack {
            Button { engine.skipBack() } label: {
                Image(systemName: "gobackward.\(skipBack)").font(.system(size: 34, weight: .medium))
                    .frame(width: 72, height: 72)
            }
            .accessibilityLabel("Back \(skipBack) seconds")
            Spacer()
            Button { engine.togglePlayPause() } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 52))
                    .frame(width: 88, height: 88)
                    .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(engine.isPlaying ? "Pause" : "Play")
            Spacer()
            Button { engine.skipForward() } label: {
                Image(systemName: "goforward.\(skipForward)").font(.system(size: 34, weight: .medium))
                    .frame(width: 72, height: 72)
            }
            .accessibilityLabel("Forward \(skipForward) seconds")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    private func bottomBar(_ episode: Episode) -> some View {
        HStack {
            ForEach(Appearance.shared.playerButtons) { button in
                playerButton(button, episode: episode)
                    .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .frame(height: 44)
    }

    @ViewBuilder
    private func playerButton(_ button: PlayerButton, episode: Episode) -> some View {
        switch button {
        case .speed:
            Menu {
                if engine.usesShowSpeed {
                    Text(engine.isPlayingBook ? "Saved for this book only" : "Saved for this show only")
                } else if engine.isPlayingBook {
                    Text("Book speed, kept apart from podcasts")
                }
                Picker("Speed", selection: Binding(get: { engine.rate }, set: { engine.setRate($0) })) {
                    ForEach(PlayerEngine.speeds, id: \.self) { speed in
                        Text(formatSpeed(speed)).tag(speed)
                    }
                }
            } label: {
                Text(formatSpeed(engine.rate))
                    .font(.footnote.weight(.heavy))
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .overlay(Capsule().strokeBorder(.white.opacity(0.7), lineWidth: 1.5))
            }
            .accessibilityLabel("Playback speed \(formatSpeed(engine.rate))")
        case .transcript:
            Button { showingTranscript = true } label: {
                Image(systemName: button.icon).font(.title3)
            }
            .disabled(!Transcriber.canTranscribe(episode) && episode.transcriptURL == nil)
            .opacity(episode.transcriptURL == nil && !episode.hasLocalTranscript ? 0.55 : 1)
            .accessibilityLabel("Transcript")
        case .airplay:
            AirPlayButton().frame(width: 44, height: 44)
        case .sleep:
            SleepTimerMenu()
        case .upNext:
            Button { showingQueue = true } label: {
                Image(systemName: button.icon).font(.title3)
            }
            .accessibilityLabel("Up Next")
        case .chapters:
            Button { showingChapters = true } label: {
                Image(systemName: button.icon).font(.title3)
            }
            .disabled(engine.chapters.isEmpty)
            .opacity(engine.chapters.isEmpty ? 0.35 : 1)
            .accessibilityLabel("Chapters")
        case .star:
            Button { engine.toggleStar(episode) } label: {
                Image(systemName: episode.isStarred ? "star.fill" : "star").font(.title3)
                    .foregroundStyle(episode.isStarred ? Color.yellow : Color.white.opacity(0.85))
            }
            .accessibilityLabel(episode.isStarred ? "Unstar" : "Star")
        case .share:
            if let link = URL(string: episode.link ?? episode.audioURL) {
                ShareLink(item: link, subject: Text(episode.title)) {
                    Image(systemName: button.icon).font(.title3)
                }
                .accessibilityLabel("Share episode")
            }
        case .bookmark:
            Button { startBookmark() } label: {
                Image(systemName: button.icon).font(.title3)
            }
            .accessibilityLabel("Add bookmark")
        case .effects:
            Button { showingEffects = true } label: {
                let on = engine.effectiveEffects.boost || engine.effectiveEffects.trimLevel > 0
                Image(systemName: button.icon).font(.title3)
                    .foregroundStyle(on ? Color.auxRed : Color.white.opacity(0.85))
            }
            .accessibilityLabel("Effects")
        }
    }

    private func startBookmark() {
        bookmarkTime = engine.currentTime
        bookmarkNote = ""
        addingBookmark = true
    }

    private func moreMenu(_ episode: Episode) -> some View {
        Menu {
            if let podcast = episode.podcast {
                Button("Go to Show", systemImage: "square.stack") { router.open(podcast) }
            }
            if !engine.chapters.isEmpty {
                Button("Chapters", systemImage: "list.number") { showingChapters = true }
            }
            Button("Add Bookmark", systemImage: "bookmark") { startBookmark() }
            Button("Effects", systemImage: "dial.medium") { showingEffects = true }
            Button("Mark as Played", systemImage: "checkmark.circle") { Undoable.markPlayed(episode, engine: engine) }
            if let link = URL(string: episode.link ?? episode.audioURL) {
                ShareLink(item: link, subject: Text(episode.title)) { Label("Share Episode", systemImage: "square.and.arrow.up") }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.bold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(.white.opacity(0.14)))
        }
        .accessibilityLabel("More options")
    }
}

// MARK: Background

private struct NowPlayingBackground: View {
    let style: NowPlayingStyle
    let tint: Color
    let palette: [Color]
    let artwork: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PlayerEngine.self) private var engine

    /// Still while paused, and in Low Power Mode: thirty redraws a second is real battery.
    private var resting: Bool { reduceMotion || !engine.isPlaying || ProcessInfo.processInfo.isLowPowerModeEnabled }

    var body: some View {
        switch style {
        case .tint:
            LinearGradient(colors: [tint, tint.mix(with: .black, by: 0.6)], startPoint: .top, endPoint: .bottom)
        case .blur:
            GeometryReader { geo in
                ZStack {
                    Color.black
                    ArtworkView(url: artwork, cornerRadius: 0)
                        .frame(width: geo.size.height, height: geo.size.height)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        .blur(radius: 70)
                        .opacity(0.9)
                    Color.black.opacity(0.32)
                }
            }
        case .animated:
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: resting)) { context in
                let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                MeshGradient(width: 3, height: 3, points: points(at: t), colors: meshColors)
            }
        case .black:
            Color.black
        }
    }

    /// The middle and edge points drift slowly; the corners stay put.
    private func points(at t: Double) -> [SIMD2<Float>] {
        let a = Float(sin(t * 0.35) * 0.16), b = Float(cos(t * 0.29) * 0.16)
        let c = Float(sin(t * 0.21) * 0.12), d = Float(cos(t * 0.24) * 0.12)
        return [
            [0, 0], [0.5 + c, 0], [1, 0],
            [0, 0.5 + d], [0.5 + a, 0.5 + b], [1, 0.5 - d],
            [0, 1], [0.5 - c, 1], [1, 1],
        ]
    }

    private var meshColors: [Color] {
        let p = palette.count >= 4 ? palette : [tint, tint, tint, tint]
        let deep = tint.mix(with: .black, by: 0.55)
        return [p[0], tint, p[1],
                p[2].mix(with: p[0], by: 0.5), tint.mix(with: .white, by: 0.08), p[3].mix(with: p[1], by: 0.5),
                deep, p[2].mix(with: .black, by: 0.4), deep]
    }
}

// MARK: Scrubber

/// "Ad" with a Skip button while an ad plays, or a note after one is skipped automatically.
private struct AdBanner: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        Group {
            if let ad = engine.currentAd, engine.adMode != .auto {
                HStack(spacing: 10) {
                    Label("Ad · \(Int(max(ad.end - engine.currentTime, 0)))s left", systemImage: "megaphone.fill")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.yellow)
                    Spacer(minLength: 0)
                    // Mark Ads only points them out; Skip on Tap adds the button.
                    if engine.adMode == .tap {
                        Button("Skip Ad") { engine.skipAd() }
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(Capsule().fill(.yellow))
                            .foregroundStyle(.black)
                    }
                }
            } else if let notice = engine.adNotice {
                Label(notice, systemImage: "forward.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.yellow)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: 32)
        .animation(.easeInOut(duration: 0.2), value: engine.currentAd?.id)
        .animation(.easeInOut(duration: 0.2), value: engine.adNotice)
    }
}

private struct Scrubber: View {
    @Environment(PlayerEngine.self) private var engine
    @AppStorage(BookSettings.chapterScrubKey) private var chapterScrub = true
    var onChapterTap: () -> Void

    private var chapterTitle: String? { engine.currentChapter?.title }

    @State private var dragValue: Double?

    /// For books: the current chapter's span, when scrubbing within the chapter.
    private var chapterSpan: (index: Int, start: Double, end: Double)? {
        guard engine.isPlayingBook, engine.chapters.count > 1, let chapter = engine.currentChapter,
              let index = engine.chapters.firstIndex(of: chapter) else { return nil }
        let end = index + 1 < engine.chapters.count ? engine.chapters[index + 1].start : engine.duration
        guard end > chapter.start else { return nil }
        return (index, chapter.start, end)
    }

    var body: some View {
        let span = chapterSpan
        let chapterMode = chapterScrub && span != nil
        let lower = chapterMode ? span!.start : 0
        let duration = chapterMode ? span!.end - span!.start : engine.duration
        let value = (dragValue ?? engine.currentTime) - lower
        let fraction = duration > 0 ? min(max(value / duration, 0), 1) : 0

        VStack(spacing: 8) {
            if let span {
                HStack {
                    Text("Chapter \(span.index + 1) of \(engine.chapters.count)")
                    if chapterMode {
                        Text("· \(formatLength(max(engine.duration - engine.currentTime, 0))) left in book")
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    Spacer()
                    Button(chapterMode ? "Chapter" : "Book") { chapterScrub.toggle() }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                        .accessibilityLabel(chapterMode ? "Scrubbing the chapter. Switch to the whole book" : "Scrubbing the whole book. Switch to the chapter")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
                .buttonStyle(.plain)
            }
            GeometryReader { geo in
                let width = geo.size.width
                let height: CGFloat = dragValue == nil ? 6 : 10
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(dragValue == nil ? 0.85 : 1)).frame(width: width * fraction)
                    if duration > 0, !chapterMode {
                        ForEach(engine.chapters.dropFirst()) { chapter in
                            Rectangle()
                                .fill(Color.black.opacity(0.45))
                                .frame(width: 2, height: height)
                                .offset(x: width * min(chapter.start / duration, 1) - 1)
                        }
                        if engine.adMode != .keep {
                            ForEach(engine.adRanges) { ad in
                                Rectangle()
                                    .fill(Color.yellow.opacity(0.8))
                                    .frame(width: max(width * ad.length / duration, 3), height: height)
                                    .offset(x: width * min(ad.start / duration, 1))
                            }
                        }
                    }
                }
                .frame(height: height)
                .clipShape(Capsule())
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            guard duration > 0 else { return }
                            dragValue = lower + min(max(drag.location.x / width, 0), 1) * duration
                        }
                        .onEnded { _ in
                            if let dragValue { engine.seek(to: dragValue) }
                            dragValue = nil
                        }
                )
                .animation(.snappy(duration: 0.2), value: dragValue == nil)
            }
            .frame(height: 22)

            HStack(alignment: .firstTextBaseline) {
                Text(formatClock(value)).frame(minWidth: 60, alignment: .leading)
                Spacer(minLength: 4)
                if let chapterTitle, !chapterTitle.isEmpty {
                    Button(action: onChapterTap) {
                        Text(chapterTitle).lineLimit(1).foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 4)
                Text("-" + formatClock(max(duration - value, 0))).frame(minWidth: 60, alignment: .trailing)
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.62))
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(chapterMode ? "\(formatClock(value)) of \(formatClock(duration)) in this chapter"
                                        : "\(formatClock(value)) of \(formatClock(duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: engine.skipForward()
            case .decrement: engine.skipBack()
            @unknown default: break
            }
        }
    }
}

// MARK: Sleep timer

private struct SleepTimerMenu: View {
    @Environment(PlayerEngine.self) private var engine

    private var isActive: Bool { engine.sleepTimer != .off }

    var body: some View {
        Menu {
            if isActive {
                Section(statusText) {
                    Button("Turn Off Timer", systemImage: "xmark") { engine.setSleepTimer(.off) }
                }
            }
            // Books offer the end of the chapter first: it's the natural place to stop a story.
            if engine.isPlayingBook, !engine.chapters.isEmpty {
                Section {
                    Button("End of chapter", systemImage: "book.pages") { engine.setSleepTimer(.endOfChapter) }
                }
            }
            Section("Stop playing in") {
                ForEach([5, 10, 15, 30, 45, 60], id: \.self) { minutes in
                    Button(minutes == 60 ? "1 hour" : "\(minutes) minutes") { engine.setSleepTimer(minutes: minutes) }
                }
                if !engine.chapters.isEmpty, !engine.isPlayingBook {
                    Button("End of chapter") { engine.setSleepTimer(.endOfChapter) }
                }
                Button(engine.isPlayingBook ? "End of book" : "End of episode") { engine.setSleepTimer(.endOfEpisode) }
            }
        } label: {
            Image(systemName: isActive ? "moon.zzz.fill" : "moon.zzz")
                .font(.title3)
                .foregroundStyle(isActive ? Color.auxRed : Color.white.opacity(0.85))
        }
        .accessibilityLabel(isActive ? "Sleep timer, \(statusText)" : "Sleep timer")
    }

    private var statusText: String {
        switch engine.sleepTimer {
        case .off: return "Off"
        case .endOfEpisode: return "Stops at end of episode"
        case .endOfChapter: return "Stops at end of chapter"
        case .at(let date):
            let minutes = max(Int((date.timeIntervalSinceNow / 60).rounded(.up)), 1)
            return "Stops in \(minutes) min"
        }
    }
}

// MARK: System controls

private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.85)
        view.activeTintColor = UIColor(Color.auxRed)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private struct VolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

// MARK: Sheets

private struct ChaptersSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(engine.chapters) { chapter in
                        let skipped = engine.current.map { engine.isSkipped(chapter, in: $0) } ?? false
                        HStack(spacing: 12) {
                            Button {
                                if let episode = engine.current { engine.toggleSkip(chapter, in: episode) }
                            } label: {
                                Image(systemName: skipped ? "circle" : "checkmark.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(skipped ? Color.secondary : Color.auxRed)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(skipped ? "Play this chapter" : "Skip this chapter")
                            Button {
                                engine.seek(to: chapter.start)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(chapter.title)
                                        .fontWeight(engine.currentChapter == chapter ? .bold : .regular)
                                        .foregroundStyle(skipped ? Color.secondary : (engine.currentChapter == chapter ? Color.auxRed : Color.primary))
                                        .strikethrough(skipped)
                                    Spacer()
                                    Text(formatClock(chapter.start)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } footer: {
                    if engine.chapters.contains(where: \.generated) {
                        Text("Aux made these chapters from the transcript, so the names are rough. Tap a circle to skip a chapter in this episode.")
                    } else {
                        Text("Tap a circle to skip that chapter in this episode. Ads are handled in Settings > Playback and each show's settings.")
                    }
                }
            }
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct UpNextSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Episode> { $0.queueOrder != nil }) private var queued: [Episode]

    private var ordered: [Episode] { queued.sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) } }

    var body: some View {
        NavigationStack {
            List {
                if let current = engine.current {
                    Section("Now Playing") { QueueRow(episode: current) }
                }
                Section("Up Next") {
                    if ordered.isEmpty {
                        Text("Long-press any episode and choose Add to Up Next.").foregroundStyle(.secondary)
                    }
                    ForEach(ordered) { episode in
                        QueueRow(episode: episode)
                            .contentShape(Rectangle())
                            .onTapGesture { engine.play(episode) }
                    }
                    .onMove { source, destination in engine.moveQueue(ordered, from: source, to: destination) }
                    .onDelete { offsets in
                        let items = ordered
                        for index in offsets { Undoable.removeFromQueue(items[index], engine: engine) }
                    }
                }
            }
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !ordered.isEmpty { Button("Clear") { Undoable.clearQueue(engine: engine) } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .overlay(alignment: .bottom) { UndoBar().padding(.bottom, 12) }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct QueueRow: View {
    let episode: Episode

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: episode.artwork, cornerRadius: 6).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(episode.showTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

private struct TranscriptView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    let episode: Episode

    @State private var cues: [TranscriptCue] = []
    @State private var error: String?
    @State private var follow = true
    @State private var missing = false
    @State private var fromDevice = false
    private var transcriber: Transcriber { .shared }

    private var activeID: Int? {
        guard engine.isCurrent(episode) else { return nil }
        return cues.last { ($0.start ?? .infinity) <= engine.currentTime }?.id
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if missing {
                            TranscribePrompt(episode: episode)
                        } else if cues.isEmpty && error == nil {
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                        }
                        if let error {
                            Text(error).foregroundStyle(.secondary)
                        }
                        if fromDevice, !cues.isEmpty {
                            Label("Transcribed on your iPhone, so expect a few mistakes.", systemImage: "iphone")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(cues) { cue in
                            VStack(alignment: .leading, spacing: 4) {
                                if let speaker = cue.speaker {
                                    Text(speaker.uppercased()).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                                }
                                Text(cue.text)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(cue.id == activeID ? Color.white : Color.white.opacity(0.45))
                            }
                            .id(cue.id)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if let start = cue.start {
                                    if !engine.isCurrent(episode) { engine.play(episode) }
                                    engine.seek(to: start)
                                    follow = true
                                }
                            }
                        }
                    }
                    .padding(20)
                }
                .onChange(of: activeID) { _, id in
                    guard follow, let id else { return }
                    withAnimation(.easeInOut) { proxy.scrollTo(id, anchor: .center) }
                }
                .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
            }
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !follow && activeID != nil {
                        Button("Follow Along") { follow = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .task(id: transcriber.savedCount) { await load() }
    }

    /// The show's own transcript first, then one saved on the phone, otherwise an offer to make one.
    private func load() async {
        error = nil
        if let url = episode.transcriptURL, let loaded = try? await TranscriptLoader.load(url: url, type: episode.transcriptType),
           !loaded.isEmpty {
            cues = loaded
            missing = false
            Transcriber.shared.keepFeedTranscript(loaded, for: episode)
            return
        }
        if episode.hasLocalTranscript {
            let key = episode.key
            if let stored = await Task.detached(priority: .userInitiated, operation: { TranscriptStore.load(key) }).value {
                cues = stored.cues
                fromDevice = stored.source == "device"
                missing = false
                return
            }
        }
        missing = true
    }
}

/// Offers to transcribe an episode on the phone, and shows how it's going.
struct TranscribePrompt: View {
    let episode: Episode
    private var transcriber: Transcriber { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let phase = transcriber.phase(episode) {
                switch phase {
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    Button("Try Again") { transcriber.request(episode) }
                        .buttonStyle(.borderedProminent)
                case .transcribing(let progress):
                    Text(phase.label).font(.headline)
                    ProgressView(value: progress)
                    Text("Keep Aux open or playing while it works. Long episodes take a few minutes.")
                        .font(.footnote).foregroundStyle(.secondary)
                default:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(phase.label).font(.headline)
                    }
                }
            } else if Transcriber.canTranscribe(episode) {
                Text("No transcript yet").font(.headline)
                Text("Aux can transcribe this episode on your iPhone. It also finds chapters and ad reads, and makes the episode searchable.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button {
                    transcriber.request(episode)
                } label: {
                    Label("Transcribe on iPhone", systemImage: "waveform.and.magnifyingglass")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Text("Audiobooks can't be transcribed yet.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20)
    }
}

// MARK: Video

/// Draws the player's video. It lets go of the player in the background so audio keeps playing.
private struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var keptPlayer: AVPlayer?
        private var tokens: [NSObjectProtocol] = []

        func watchAppState() {
            let center = NotificationCenter.default
            tokens.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.playerLayer.player = nil }
            })
            tokens.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.playerLayer.player = self?.keptPlayer }
            })
        }

        deinit {
            tokens.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.keptPlayer = player
        view.playerLayer.player = player
        view.watchAppState()
        return view
    }

    func updateUIView(_ uiView: PlayerView, context: Context) {}

    static func dismantleUIView(_ uiView: PlayerView, coordinator: ()) {
        uiView.playerLayer.player = nil
    }
}

private struct FullScreenVideo: View {
    @Environment(\.dismiss) private var dismiss
    let player: AVPlayer

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VideoSurface(player: player).ignoresSafeArea()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(Circle().fill(.white.opacity(0.18)))
            }
            .padding()
            .accessibilityLabel("Close video")
        }
    }
}
