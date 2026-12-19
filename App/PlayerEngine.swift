import AVFoundation
import MediaPlayer
import Observation
import SwiftData
import SwiftUI
import UIKit

enum SleepTimer: Equatable {
    case off
    case at(Date)
    case endOfEpisode
}

@MainActor
@Observable
final class PlayerEngine {
    private(set) var current: Episode?
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var rate: Float
    private(set) var chapters: [Chapter] = []
    private(set) var tint: Color = Color(white: 0.16)
    private(set) var palette: [Color] = []
    private(set) var sleepTimer: SleepTimer = .off

    static let speeds: [Float] = [0.8, 1.0, 1.2, 1.5, 1.8, 2.0]

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var sessionConfigured = false
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var outroHandled = false

    private static let rateKey = "auxPlaybackRate"
    static let skipBackKey = "auxSkipBack"
    static let skipForwardKey = "auxSkipForward"
    static let smartResumeKey = "auxSmartResume"
    static let skipChoices = [5, 10, 15, 30, 45, 60, 75, 90]

    /// Skip lengths from Settings. SF Symbols has matching icons for every choice.
    var skipBackSeconds: Int { Self.setting(Self.skipBackKey, default: 15) }
    var skipForwardSeconds: Int { Self.setting(Self.skipForwardKey, default: 30) }

    private static func setting(_ key: String, default value: Int) -> Int {
        let stored = UserDefaults.standard.integer(forKey: key)
        return skipChoices.contains(stored) ? stored : value
    }

    /// The app-wide speed, used for shows without their own.
    var globalRate: Float {
        let saved = UserDefaults.standard.float(forKey: Self.rateKey)
        return saved > 0 ? saved : 1.0
    }

    /// True when the playing show has its own speed.
    var usesShowSpeed: Bool { current?.podcast?.customSpeed != nil }

    init(context: ModelContext) {
        self.context = context
        let saved = UserDefaults.standard.float(forKey: Self.rateKey)
        rate = saved > 0 ? saved : 1.0
        player.automaticallyWaitsToMinimizeStalling = true
        configureRemoteCommands()
        observePlayer()
        observeSession()
        restoreLastEpisode()
    }

    // MARK: Derived state

    var currentChapter: Chapter? {
        chapters.last { $0.start <= currentTime + 0.5 }
    }

    var remaining: Double { max(duration - currentTime, 0) }

    func isCurrent(_ episode: Episode) -> Bool {
        current?.key == episode.key
    }

    /// Live position for the playing episode, stored position for the rest.
    func position(of episode: Episode) -> Double {
        isCurrent(episode) ? currentTime : episode.position
    }

    // MARK: Playback

    func play(_ episode: Episode) {
        if isCurrent(episode) {
            resume()
            return
        }
        load(episode, autoplay: true)
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard let current else { return }
        if player.currentItem == nil {
            load(current, autoplay: true)
            return
        }
        configureSession()
        if current.isPlayed {
            current.isPlayed = false
            seek(to: 0)
        } else if let pausedAt, UserDefaults.standard.object(forKey: Self.smartResumeKey) as? Bool ?? true {
            // Smart resume: the longer the break, the more context you get back.
            let away = Date().timeIntervalSince(pausedAt)
            let rewind: Double = away < 30 ? 0 : away < 300 ? 3 : away < 3600 ? 10 : 20
            if rewind > 0 { seek(to: currentTime - rewind) }
        }
        pausedAt = nil
        current.lastPlayedAt = .now
        player.play()
    }

    func pause() {
        player.pause()
        pausedAt = .now
        savePosition()
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func skipBack() { skip(by: -Double(skipBackSeconds)) }
    func skipForward() { skip(by: Double(skipForwardSeconds)) }

    /// Called when skip lengths change in Settings, so the lock screen buttons match.
    func applySkipSettings() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackSeconds)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardSeconds)]
    }

    /// Plays from a given time, loading the episode first if needed (timestamps in show notes).
    func play(_ episode: Episode, at seconds: Double) {
        if !isCurrent(episode) { load(episode, autoplay: true) }
        seek(to: seconds)
        if !isPlaying { resume() }
    }

    /// Stops and clears the player if this episode is loaded, before its files go away.
    func unloadIfCurrent(_ episode: Episode) {
        guard isCurrent(episode) else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        loadToken = UUID()
        current = nil
        chapters = []
        currentTime = 0
        duration = 0
        updateNowPlaying()
    }

    func toggleStar(_ episode: Episode) {
        episode.isStarred.toggle()
        episode.starredAt = episode.isStarred ? .now : nil
    }

    func seek(to seconds: Double) {
        let upper = duration > 0 ? duration - 1 : .greatestFiniteMagnitude
        let target = min(max(seconds, 0), max(upper, 0))
        currentTime = target
        current?.position = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
    }

    /// Changes the speed. A show with its own speed keeps the change; otherwise it's app-wide.
    func setRate(_ newRate: Float) {
        rate = newRate
        if let podcast = current?.podcast, podcast.customSpeed != nil {
            podcast.customSpeed = newRate
        } else {
            UserDefaults.standard.set(newRate, forKey: Self.rateKey)
        }
        player.defaultRate = newRate
        if player.rate > 0 { player.rate = newRate }
        updateNowPlaying()
    }

    /// Sets the app-wide speed without touching a show's own speed.
    func setGlobalRate(_ newRate: Float) {
        UserDefaults.standard.set(newRate, forKey: Self.rateKey)
        if !usesShowSpeed { setRate(newRate) }
    }

    func setSleepTimer(_ timer: SleepTimer) {
        sleepTimer = timer
    }

    func setSleepTimer(minutes: Int) {
        sleepTimer = .at(Date().addingTimeInterval(Double(minutes) * 60))
    }

    func markPlayed(_ episode: Episode) {
        episode.isPlayed = true
        episode.isNew = false
        episode.position = 0
        episode.queueOrder = nil
        if isCurrent(episode) {
            player.pause()
            currentTime = 0
        }
    }

    func markUnplayed(_ episode: Episode) {
        episode.isPlayed = false
        episode.position = 0
    }

    private func load(_ episode: Episode, autoplay: Bool) {
        savePosition()
        let token = UUID()
        loadToken = token

        current = episode
        chapters = []
        artwork = nil
        pausedAt = nil
        outroHandled = false
        duration = episode.duration
        rate = episode.podcast?.customSpeed ?? globalRate
        if episode.isPlayed || (episode.duration > 0 && episode.position > episode.duration - 15) {
            episode.isPlayed = false
            episode.position = 0
        }
        if let intro = episode.podcast?.skipIntro, intro > 0, episode.position < Double(intro) {
            episode.position = Double(intro)
        }
        currentTime = episode.position
        if autoplay {
            episode.lastPlayedAt = .now
            episode.isNew = false
            episode.queueOrder = nil
            if episode.isArchived { Library.unarchive(episode) }
        }

        let artworkURL = episode.artwork
        let files = episode.bookFileURLs
        if files.count > 1 {
            // A book split across files plays as one stitched-together track, each file a chapter.
            player.replaceCurrentItem(with: nil)
            updateNowPlaying()
            Task {
                guard let book = await BookAssets.stitch(files), loadToken == token else { return }
                if book.duration > 0 {
                    duration = book.duration
                    if abs(episode.duration - book.duration) > 2 { episode.duration = book.duration }
                }
                chapters = book.chapters
                start(AVPlayerItem(asset: book.asset), episode: episode, autoplay: autoplay, token: token, findChapters: false)
            }
        } else if let url = episode.streamURL {
            start(AVPlayerItem(url: url), episode: episode, autoplay: autoplay, token: token, findChapters: true)
        } else {
            return
        }

        Task {
            if let artworkURL, let image = await ImageCache.shared.image(artworkURL), loadToken == token {
                artwork = Self.makeArtwork(image)
                updateNowPlaying()
            }
            if let color = await ImageCache.shared.tint(artworkURL), loadToken == token {
                tint = color
            }
            let colors = await ImageCache.shared.palette(artworkURL)
            if loadToken == token { palette = colors }
        }
    }

    private func start(_ item: AVPlayerItem, episode: Episode, autoplay: Bool, token: UUID, findChapters: Bool) {
        item.preferredForwardBufferDuration = 60
        player.replaceCurrentItem(with: item)
        player.defaultRate = rate
        if episode.position > 1 {
            player.seek(to: CMTime(seconds: episode.position, preferredTimescale: 600))
        }
        if autoplay {
            configureSession()
            player.play()
        }
        updateNowPlaying()

        guard findChapters else { return }
        let chaptersURL = episode.chaptersURL
        Task {
            if let loaded = try? await item.asset.load(.duration), loaded.isNumeric, loaded.seconds > 0, loadToken == token {
                duration = loaded.seconds
                if abs(episode.duration - loaded.seconds) > 2 { episode.duration = loaded.seconds }
                updateNowPlaying()
            }
        }
        Task {
            let found = await ChapterLoader.load(jsonURL: chaptersURL, asset: item.asset)
            if loadToken == token { chapters = found }
        }
    }

    /// Brings back the last unfinished episode, paused, so the mini player has it.
    private func restoreLastEpisode() {
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.lastPlayedAt != nil && !$0.isPlayed },
                                                  sortBy: [SortDescriptor(\.lastPlayedAt, order: .reverse)])
        descriptor.fetchLimit = 1
        if let episode = try? context.fetch(descriptor).first {
            load(episode, autoplay: false)
        }
    }

    /// After a restore, loads the last episode into the mini player if nothing is loaded yet.
    func restoreIfIdle() {
        if current == nil { restoreLastEpisode() }
    }

    private func finishedCurrent() {
        guard let finished = current else { return }
        finished.isPlayed = true
        finished.isNew = false
        finished.position = 0
        currentTime = 0
        try? context.save()

        if sleepTimer == .endOfEpisode {
            sleepTimer = .off
            return
        }
        if let next = queue().first {
            load(next, autoplay: true)
        }
    }

    private func savePosition() {
        guard let current, player.currentItem != nil else { return }
        let time = player.currentTime().seconds
        if time.isFinite, time > 0 { current.position = time }
        if duration > 60, current.position > duration - 20 {
            current.isPlayed = true
            current.position = 0
        }
        try? context.save()
    }

    func appDidEnterBackground() {
        savePosition()
    }

    // MARK: Up next

    func queue() -> [Episode] {
        let items = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.queueOrder != nil }))) ?? []
        return items.sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }
    }

    func addToQueue(_ episode: Episode) {
        guard !isCurrent(episode) else { return }
        let last = queue().last?.queueOrder ?? 0
        episode.queueOrder = last + 1
    }

    func playNext(_ episode: Episode) {
        guard !isCurrent(episode) else { return }
        let first = queue().first?.queueOrder ?? 1
        episode.queueOrder = first - 1
    }

    func removeFromQueue(_ episode: Episode) {
        episode.queueOrder = nil
    }

    func moveQueue(_ items: [Episode], from source: IndexSet, to destination: Int) {
        var reordered = items
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, episode) in reordered.enumerated() { episode.queueOrder = index + 1 }
    }

    func clearQueue() {
        for episode in queue() { episode.queueOrder = nil }
    }

    /// Plays the first episode and lines up the rest, either replacing Up Next or after it.
    func playAll(_ episodes: [Episode], replacingQueue: Bool) {
        guard let first = episodes.first else { return }
        if replacingQueue { clearQueue() }
        var order = (replacingQueue ? 0 : queue().last?.queueOrder) ?? 0
        for episode in episodes.dropFirst() where !isCurrent(episode) && episode.key != first.key {
            order += 1
            episode.queueOrder = order
        }
        play(first)
    }

    /// Smart shuffle: unplayed episodes only, each once, in random order.
    func shuffle(_ episodes: [Episode]) {
        let pool = episodes.filter { !$0.isPlayed }.shuffled()
        playAll(pool.isEmpty ? episodes.shuffled() : pool, replacingQueue: true)
    }

    // MARK: Bookmarks

    @discardableResult
    func addBookmark(note: String, at time: Double? = nil) -> Bookmark? {
        guard let current else { return nil }
        let mark = Bookmark(episodeKey: current.key, time: time ?? currentTime)
        mark.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        mark.episodeTitle = current.title
        mark.showTitle = current.showTitle
        context.insert(mark)
        try? context.save()
        return mark
    }

    /// Opens a bookmark: loads its episode if needed and jumps to the spot.
    func open(_ bookmark: Bookmark) {
        let key = bookmark.episodeKey
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        guard let episode = try? context.fetch(descriptor).first else { return }
        play(episode, at: bookmark.time)
    }

    // MARK: Audio session

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if !sessionConfigured {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
                sessionConfigured = true
            }
            try session.setActive(true)
        } catch {
            print("Audio session error: \(error)")
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        tokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self, let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    self.savePosition()
                case .ended:
                    if AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) { self.resume() }
                @unknown default:
                    break
                }
            }
        })

        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let reasonRaw, AVAudioSession.RouteChangeReason(rawValue: reasonRaw) == .oldDeviceUnavailable else { return }
                self?.pause()
            }
        })

        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                self.finishedCurrent()
            }
        })
    }

    // MARK: Player observation

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }

        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in
                guard let self, self.isPlaying != playing else { return }
                self.isPlaying = playing
                self.updateNowPlaying()
            }
        }
    }

    private func tick(_ time: CMTime) {
        guard time.isNumeric, player.currentItem != nil else { return }
        currentTime = time.seconds
        ticks += 1
        if ticks % 20 == 0, isPlaying {
            current?.position = currentTime
        }
        if case .at(let deadline) = sleepTimer, Date() >= deadline {
            sleepTimer = .off
            pause()
        }
        // Skip outro: treat the episode as finished once the outro starts.
        if !outroHandled, isPlaying, let outro = current?.podcast?.skipOutro, outro > 0,
           duration > Double(outro) + 60, currentTime >= duration - Double(outro) {
            outroHandled = true
            player.pause()
            finishedCurrent()
        }
    }

    // MARK: Lock screen and Control Center

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skipBack() }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skipForward() }
            return .success
        }
        applySkipSettings()
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            MainActor.assumeIsolated { self?.seek(to: position) }
            return .success
        }
        center.changePlaybackRateCommand.supportedPlaybackRates = Self.speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            let newRate = event.playbackRate
            MainActor.assumeIsolated { self?.setRate(newRate) }
            return .success
        }
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
    }

    private func updateNowPlaying() {
        guard let current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.showTitle,
            MPMediaItemPropertyAlbumTitle: current.showTitle,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Built outside the main actor: the system calls this handler on a background queue.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
