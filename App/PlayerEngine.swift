import AVFoundation
import CoreMotion
import MediaPlayer
import Observation
import SwiftData
import SwiftUI
import UIKit

enum SleepTimer: Equatable {
    case off
    case at(Date)
    case endOfEpisode
    case endOfChapter
}

/// Playback settings that live outside the engine's own state.
enum PlaybackSettings {
    static let trimKey = "aux.trimLevel"
    static let boostKey = "aux.volumeBoost"
    static let skipAdChaptersKey = "aux.skipAdChapters"
    static let autoplayKey = "aux.autoplay"
    static let remoteNextKey = "aux.remoteNext"
    static let remotePreviousKey = "aux.remotePrevious"
    static let sleepFadeKey = "aux.sleepFade"
    static let sleepShakeKey = "aux.sleepShake"
    static let timeSavedKey = "aux.timeSavedSilence"

    static var trimLevel: Int { UserDefaults.standard.integer(forKey: trimKey) }
    static var volumeBoost: Bool { UserDefaults.standard.bool(forKey: boostKey) }
    static var skipAdChapters: Bool { UserDefaults.standard.bool(forKey: skipAdChaptersKey) }
    static var autoplay: String { UserDefaults.standard.string(forKey: autoplayKey) ?? "show" }
    static var remoteNext: String { UserDefaults.standard.string(forKey: remoteNextKey) ?? "skip" }
    static var remotePrevious: String { UserDefaults.standard.string(forKey: remotePreviousKey) ?? "skip" }
    static var sleepFade: Bool { UserDefaults.standard.object(forKey: sleepFadeKey) as? Bool ?? true }
    static var sleepShake: Bool { UserDefaults.standard.object(forKey: sleepShakeKey) as? Bool ?? true }
    static var timeSaved: Double { UserDefaults.standard.double(forKey: timeSavedKey) }

    static let trimLabels = ["Off", "Mild", "Medium", "Maximum"]

    /// Chapter titles that are almost always ads.
    static func looksLikeAd(_ title: String) -> Bool {
        title.range(of: "\\b(ad|ads|ad break|advert|advertisement|sponsor|sponsors|sponsored|promo|commercial)\\b",
                    options: [.regularExpression, .caseInsensitive]) != nil
    }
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
    private(set) var hasVideo = false
    /// True while trim silence is speeding through a pause.
    private(set) var trimmingPause = false
    /// Ad reads found in this episode's chapters or transcript.
    private(set) var adRanges: [AdRange] = []
    /// A short note after an ad is skipped automatically.
    private(set) var adNotice: String?
    private(set) var sleepTimer: SleepTimer = .off
    /// The current chapter's own picture, when it has one and Chapter Artwork is on.
    private(set) var chapterArtwork: String?
    /// The ad that was just skipped automatically, while its note is up.
    private(set) var lastSkippedAd: AdRange?
    /// True while a dropped stream is being picked back up.
    private(set) var reconnecting = false

    /// The app's one engine, for library upkeep that needs to know what's playing.
    static weak var shared: PlayerEngine?

    /// 0.5× to 3× in tenths.
    static let speeds: [Float] = (5...30).map { Float($0) / 10 }
    static let speedPresets: [Float] = [0.8, 1.0, 1.2, 1.5, 1.8, 2.0, 2.5]

    /// The nearest speed Aux offers.
    static func cleanSpeed(_ value: Float) -> Float { min(max((value * 10).rounded() / 10, 0.5), 3) }

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var sessionConfigured = false
    @ObservationIgnored private var sessionActive = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// What you asked for, as opposed to `isPlaying`, which also changes when a call or a dead stream stops the audio.
    @ObservationIgnored private var wantsPlayback = false
    @ObservationIgnored private var interruptedWhilePlaying = false
    @ObservationIgnored private var seekID = 0
    @ObservationIgnored private var seekPending: Date?
    @ObservationIgnored private var sleepChapterEnd: Double?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemDurationKnown = false
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryTries = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var skippedAds: Set<Int> = []
    @ObservationIgnored private var lastStatTick: Date?
    @ObservationIgnored private var lastStatPosition: Double = 0
    @ObservationIgnored private var loadToken = UUID()
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var outroHandled = false
    @ObservationIgnored private let effects = EffectsState()
    @ObservationIgnored private var tapAttached = false
    @ObservationIgnored private var pauseStarted: Date?
    @ObservationIgnored private var pauseMultiplier: Float = 1
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var lastShake = Date.distantPast
    @ObservationIgnored private var shakeHits = 0
    @ObservationIgnored private var fading = false

    /// The player itself, for drawing video.
    var videoPlayer: AVPlayer { player }

    private static let rateKey = "auxPlaybackRate"
    static let skipBackKey = "auxSkipBack"
    static let skipForwardKey = "auxSkipForward"
    static let smartResumeKey = "auxSmartResume"
    static let pausedAtKey = "aux.pausedAt"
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

    /// The speed for audiobooks without their own, kept apart from podcasts. Starts out as the podcast speed.
    var bookRate: Float {
        let saved = UserDefaults.standard.float(forKey: BookSettings.rateKey)
        return saved > 0 ? saved : globalRate
    }

    /// True when the playing show has its own speed.
    var usesShowSpeed: Bool { current?.podcast?.customSpeed != nil }

    var isPlayingBook: Bool { current?.podcast?.isAudiobook == true }

    /// After a series book ends: the next unfinished book in that series, to offer.
    private(set) var nextInSeries: Podcast?

    func dismissSeriesOffer() { nextInSeries = nil }

    init(context: ModelContext) {
        self.context = context
        let saved = UserDefaults.standard.float(forKey: Self.rateKey)
        rate = saved > 0 ? saved : 1.0
        player.automaticallyWaitsToMinimizeStalling = true
        configureRemoteCommands()
        observePlayer()
        observeSession()
        Self.shared = self
        restoreLastEpisode()
    }

    // MARK: Derived state

    var adMode: AdMode { AdMode.effective(for: current?.podcast) }

    /// The ad playing right now, unless ads are kept for this show.
    var currentAd: AdRange? {
        guard adMode != .keep else { return nil }
        return adRanges.first { currentTime >= $0.start && currentTime < $0.end - 1 }
    }

    func skipAd() {
        guard let ad = currentAd else { return }
        skippedAds.insert(ad.id)
        ListeningStats.shared.addAdSkip(ad.end - currentTime)
        seek(to: ad.end)
    }

    /// Ads from ad-labeled chapters plus any the transcript turned up; generated chapters when the show has none.
    /// The transcript and repeated-audio finds for the episode playing, kept so either can be updated alone.
    @ObservationIgnored private var currentTranscript: StoredTranscript?
    @ObservationIgnored private var repeatRanges: [AdRange] = []
    @ObservationIgnored private var transcriptTrusted = false

    private func applyTranscript(_ stored: StoredTranscript?) {
        currentTranscript = stored
        if let stored, !stored.chapters.isEmpty, chapters.isEmpty || chapters.allSatisfy(\.generated) {
            chapters = stored.chapters.enumerated().map { Chapter(id: $0.offset, start: $0.element.start, title: $0.element.title, generated: true) }
        }
        var ranges = (stored?.ads ?? []) + repeatRanges
        let real = chapters.filter { !$0.generated }
        for (index, chapter) in real.enumerated() where PlaybackSettings.looksLikeAd(chapter.title) {
            let end = index + 1 < real.count ? real[index + 1].start : duration
            if end > chapter.start { ranges.append(AdRange(start: chapter.start, end: end, reason: "Ad chapter")) }
        }
        let refused = PlaybackMath.ranges(from: current?.notAds ?? "")
        ranges.removeAll { ad in refused.contains { PlaybackMath.overlap($0, ad.start...max(ad.end, ad.start)) > 0.5 } }
        var merged: [AdRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, range.start <= last.end {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        adRanges = merged
    }

    private func loadTranscriptData(for episode: Episode, token: UUID) async {
        let key = episode.key
        let length = max(duration, episode.duration)
        let localFile = episode.localURL
        var stored: StoredTranscript?
        if episode.hasLocalTranscript {
            stored = await Task.detached(priority: .utility) { TranscriptStore.loadCurrent(key, duration: length) }.value
        }
        let repeats = await Task.detached(priority: .utility) { RepeatStore.load(key) }.value
        guard loadToken == token else { return }
        // Shows that insert ads on the fly can serve different ads in each copy of an episode. Times worked out
        // from one copy are only trusted for that copy, so a different download doesn't skip real content.
        let size = AdMatcher.fileSize(localFile)
        func sameCopy(_ bytes: Int64?) -> Bool {
            guard let bytes, bytes > 0, size > 0 else { return true }
            return abs(Double(size - bytes)) / Double(bytes) < 0.01
        }
        if let s = stored {
            let known = s.source == "device" && size > 0 && (s.audioBytes ?? 0) > 0
            // A show's own transcript is usually made before ads are dropped in, so every time after the first
            // ad is off. Without a file to compare, check that the transcript ends about where the audio does.
            let trusted = known ? sameCopy(s.audioBytes) : TranscriptAnalysis.linesUp(s.segments, duration: max(duration, episode.duration))
            transcriptTrusted = trusted
            if !trusted {
                AuxLog.info("Transcript for \(episode.title) doesn't line up with this copy of the audio; not using its ad times")
                stored?.ads = []
                stored?.chapters = []
            }
        }
        repeatRanges = repeats.flatMap { sameCopy($0.audioBytes) ? $0.ranges : nil } ?? []
        applyTranscript(stored)
    }

    /// Called when audio matching finds repeats in an episode.
    func repeatsUpdated(_ key: String) {
        guard current?.key == key else { return }
        let localFile = current?.localURL
        Task {
            let info = await Task.detached(priority: .utility) { RepeatStore.load(key) }.value
            guard current?.key == key, let info else { return }
            let size = AdMatcher.fileSize(localFile)
            guard size == 0 || info.audioBytes == 0 || abs(Double(size - info.audioBytes)) / Double(info.audioBytes) < 0.01 else { return }
            repeatRanges = info.ranges
            applyTranscript(currentTranscript)
        }
    }

    /// Called when a transcript finishes, so the episode playing now picks up its chapters and ads.
    func transcriptSaved(_ stored: StoredTranscript) {
        guard current?.key == stored.key else { return }
        transcriptTrusted = stored.source == "device" || TranscriptAnalysis.linesUp(stored.segments, duration: duration)
        applyTranscript(stored)
    }

    var currentChapter: Chapter? {
        chapters.last { $0.start <= currentTime + 0.5 }
    }

    var remaining: Double { max(duration - currentTime, 0) }

    /// What to show for the episode playing: the chapter's picture, or the episode's.
    var nowArtwork: String? { chapterArtwork ?? current?.artwork }

    static let chapterArtKey = "aux.chapterArtwork"

    private func updateChapterArtwork() {
        let on = UserDefaults.standard.object(forKey: Self.chapterArtKey) as? Bool ?? true
        let image = on ? currentChapter?.image : nil
        guard image != chapterArtwork else { return }
        chapterArtwork = image
        // The lock screen follows along.
        let token = loadToken
        guard let url = nowArtwork else { return }
        Task {
            guard let picture = await ImageCache.shared.image(url), loadToken == token, nowArtwork == url else { return }
            artwork = Self.makeArtwork(picture)
            updateNowPlaying()
        }
    }

    // MARK: Words

    /// The episode's transcript as sentences, when its times match the audio. Books and unmatched transcripts have none.
    var spokenLines: [SpokenLine] {
        guard transcriptTrusted, let currentTranscript else { return [] }
        return SpokenLines.make(from: currentTranscript.segments)
    }

    // MARK: Not an ad

    /// Remembers that a stretch isn't an ad, and goes back to it if it was just skipped.
    func markNotAd(_ ad: AdRange, goBack: Bool) {
        guard let current else { return }
        let entry = "\(Int(ad.start))-\(Int(ad.end.rounded(.up)))"
        current.notAds = current.notAds.isEmpty ? entry : current.notAds + "," + entry
        lastSkippedAd = nil
        adNotice = nil
        applyTranscript(currentTranscript)
        if goBack {
            ListeningStats.shared.addAdSkip(-ad.length)
            seek(to: ad.start)
        }
    }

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
        // A timed sleep timer that ran out while paused would stop playback again right away.
        if case .at(let deadline) = sleepTimer, deadline <= .now { setSleepTimer(.off) }
        wantsPlayback = true
        configureSession()
        if player.currentItem?.status == .failed {
            recoveryTries = 0
            reopenItem()
            return
        }
        if current.isPlayed {
            current.isPlayed = false
            seek(to: 0)
        } else if let pausedAt, UserDefaults.standard.object(forKey: Self.smartResumeKey) as? Bool ?? true {
            // Smart resume: the longer the break, the more context you get back. Books get more,
            // since picking up a story's thread takes longer than a conversation's.
            let away = Date().timeIntervalSince(pausedAt)
            var rewind: Double = away < 30 ? 0 : away < 300 ? 3 : away < 3600 ? 10 : 20
            if isPlayingBook, BookSettings.longerRewind {
                rewind = away < 30 ? 0 : away < 300 ? 5 : away < 3600 ? 15 : away < 86_400 ? 30 : 60
            }
            if rewind > 0 { seek(to: currentTime - rewind) }
        }
        pausedAt = nil
        // Touching the episode redraws every list that sorts by it, so only note a new listening session.
        if (current.lastPlayedAt ?? .distantPast).timeIntervalSinceNow < -600 { current.lastPlayedAt = .now }
        // Show the new state right away; the player's own status catches up a moment later.
        HangDetector.shared.note("Play")
        isPlaying = true
        player.play()
        updateNowPlaying()
        confirmPlaying()
    }

    /// If the player never started (a broken stream, say), put the button back after a moment.
    private func confirmPlaying() {
        let token = loadToken
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.loadToken == token, self.isPlaying, self.recoveryTask == nil,
                  self.player.timeControlStatus == .paused, self.player.currentItem?.status != .failed else { return }
            AuxLog.error("Couldn't start \(self.current?.title ?? "episode"): the player never began")
            self.isPlaying = false
            self.updateNowPlaying()
        }
    }

    // MARK: Dropped streams

    /// Tries again from the same spot after a stream dies, waiting a little longer each time.
    private func scheduleRecovery(_ reason: String) {
        guard wantsPlayback, recoveryTask == nil, let episode = current else { return }
        AuxLog.warning("Lost \(episode.title) at \(formatClock(currentTime)): \(reason)")
        let waits: [Double] = [1, 3, 8, 20, 45]
        guard !episode.isBook, !episode.isDownloaded, recoveryTries < waits.count else {
            giveUp(episode)
            return
        }
        let wait = waits[recoveryTries]
        recoveryTries += 1
        reconnecting = true
        let token = loadToken
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.recoveryTask = nil
            guard self.loadToken == token, self.wantsPlayback else {
                self.reconnecting = false
                return
            }
            self.reopenItem()
        }
    }

    private func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryTries = 0
        if reconnecting { reconnecting = false }
    }

    private func giveUp(_ episode: Episode) {
        cancelRecovery()
        wantsPlayback = false
        isPlaying = false
        updateNowPlaying()
        UndoCenter.shared.notify(episode.isDownloaded ? "This download won't play. Remove it and download it again."
                                                      : "Couldn't play this episode. Check your connection and try again.")
    }

    /// Loads the same episode's audio again at the same spot, leaving chapters, ads and colors alone.
    private func reopenItem() {
        guard let current, let url = current.streamURL else { return }
        guard current.bookFileURLs.count < 2 else {
            load(current, autoplay: wantsPlayback)
            return
        }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 60
        endPauseTrim()
        tapAttached = false
        player.replaceCurrentItem(with: item)
        observeItem(item)
        player.defaultRate = rate
        applyEffects()
        movePlayer(to: currentTime)
        if wantsPlayback {
            configureSession()
            isPlaying = true
            player.play()
        }
        updateNowPlaying()
    }

    private func observeItem(_ item: AVPlayerItem) {
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let reason = item.error?.localizedDescription ?? "unknown error"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item else { return }
                    self.scheduleRecovery(reason)
                }
            }
        }
    }

    func pause() {
        HangDetector.shared.note("Pause")
        wantsPlayback = false
        cancelRecovery()
        isPlaying = false
        player.pause()
        pausedAt = .now
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.pausedAtKey)
        endPauseTrim()
        restoreVolume()
        savePosition()
        updateNowPlaying()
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
        guard isCurrent(episode), player.currentItem != nil else {
            load(episode, autoplay: true, at: seconds)
            return
        }
        episode.isPlayed = false
        pausedAt = nil
        seek(to: seconds)
        if !isPlaying { resume() }
    }

    /// Stops and clears the player if this episode is loaded, before its files go away.
    func unloadIfCurrent(_ episode: Episode) {
        guard isCurrent(episode) else { return }
        wantsPlayback = false
        cancelRecovery()
        isPlaying = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        loadToken = UUID()
        current = nil
        nextInSeries = nil
        adRanges = []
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
        outroHandled = false
        updateSleepChapter()
        updateChapterArtwork()
        movePlayer(to: target)
    }

    /// Moves the player. Until it arrives, clock ticks still carry the old time and are ignored,
    /// so the scrubber doesn't jump back.
    private func movePlayer(to seconds: Double) {
        guard player.currentItem != nil else { return }
        seekID += 1
        let id = seekID
        seekPending = .now
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seekID == id else { return }
                self.seekPending = nil
                self.updateNowPlaying()
            }
        }
    }

    /// Changes the speed. A show with its own speed keeps the change; otherwise it's app-wide.
    func setRate(_ requested: Float) {
        let newRate = Self.cleanSpeed(requested)
        rate = newRate
        if let podcast = current?.podcast, podcast.customSpeed != nil {
            podcast.customSpeed = newRate
        } else if isPlayingBook {
            UserDefaults.standard.set(newRate, forKey: BookSettings.rateKey)
        } else {
            UserDefaults.standard.set(newRate, forKey: Self.rateKey)
        }
        player.defaultRate = newRate
        if player.rate > 0 { player.rate = newRate }
        updateNowPlaying()
    }

    /// Sets the app-wide speed without touching a show's own speed.
    func setGlobalRate(_ requested: Float) {
        let newRate = Self.cleanSpeed(requested)
        UserDefaults.standard.set(newRate, forKey: Self.rateKey)
        if !usesShowSpeed && !isPlayingBook { setRate(newRate) }
    }

    func setSleepTimer(_ timer: SleepTimer) {
        sleepTimer = timer
        restoreVolume()
        updateSleepChapter()
        updateShakeWatch()
    }

    /// Where End of Chapter will stop. Worked out when the timer is set or you seek, so crossing into
    /// the next chapter can't move the goal.
    private func updateSleepChapter() {
        sleepChapterEnd = sleepTimer == .endOfChapter
            ? PlaybackMath.chapterEnd(after: currentTime, starts: chapters.map(\.start), duration: duration) : nil
    }

    func setSleepTimer(minutes: Int) {
        setSleepTimer(.at(Date().addingTimeInterval(Double(minutes) * 60)))
    }

    /// Seconds until the sleep timer stops playback, when it can be known.
    var secondsUntilSleep: Double? {
        switch sleepTimer {
        case .off: return nil
        case .at(let date): return date.timeIntervalSinceNow
        case .endOfEpisode: return duration > 0 ? (duration - currentTime) / Double(max(rate, 0.5)) : nil
        case .endOfChapter:
            guard let end = sleepChapterEnd else { return nil }
            return max(end - currentTime, 0) / Double(max(rate, 0.5))
        }
    }

    private func restoreVolume() {
        if fading {
            fading = false
            player.volume = 1
        }
    }

    // MARK: Shake to extend

    /// While a sleep timer runs, a firm shake adds five minutes.
    private func updateShakeWatch() {
        let wanted = sleepTimer != .off && PlaybackSettings.sleepShake && motion.isAccelerometerAvailable
        if wanted, !motion.isAccelerometerActive {
            motion.accelerometerUpdateInterval = 1.0 / 20
            motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
                guard let data else { return }
                let a = data.acceleration
                let force = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
                MainActor.assumeIsolated { self?.sensed(force) }
            }
        } else if !wanted, motion.isAccelerometerActive {
            motion.stopAccelerometerUpdates()
        }
    }

    private func sensed(_ force: Double) {
        guard force > 2.4 else { return }
        let now = Date()
        shakeHits = now.timeIntervalSince(lastShake) < 0.8 ? shakeHits + 1 : 1
        lastShake = now
        guard shakeHits >= 2 else { return }
        shakeHits = 0
        let base = max(secondsUntilSleep ?? 0, 0)
        sleepTimer = .at(Date().addingTimeInterval(base + 300))
        restoreVolume()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: Effects

    /// Trim silence and boost for what's playing: the show's own when it has them, else app-wide.
    var effectiveEffects: EffectsState.Values {
        if let podcast = current?.podcast, podcast.effectsOverride {
            return EffectsState.Values(boost: podcast.volumeBoost, trimLevel: podcast.trimLevel)
        }
        return EffectsState.Values(boost: PlaybackSettings.volumeBoost, trimLevel: PlaybackSettings.trimLevel)
    }

    /// Call after any effects setting changes.
    func applyEffects() {
        let values = effectiveEffects
        effects.update(values)
        if values.trimLevel == 0 { endPauseTrim() }
        if (values.boost || values.trimLevel > 0), !tapAttached, let item = player.currentItem {
            attachTap(to: item)
        }
    }

    private func attachTap(to item: AVPlayerItem) {
        tapAttached = true
        let state = effects
        let token = loadToken
        Task {
            let attached = await AudioTap.attach(to: item, state: state) { [weak self] silent in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.pauseDetected(silent) }
                }
            }
            if !attached, loadToken == token { tapAttached = false }
        }
    }

    private func pauseDetected(_ silent: Bool) {
        let level = min(max(effectiveEffects.trimLevel, 0), 3)
        if silent {
            // A late notice from the audio tap must not restart a player that was just paused.
            guard isPlaying, player.rate > 0, level > 0, pauseStarted == nil else { return }
            pauseMultiplier = EffectsState.pauseSpeed[level]
            pauseStarted = Date()
            trimmingPause = true
            player.rate = min(rate * pauseMultiplier, 4)
        } else {
            endPauseTrim()
        }
    }

    private func endPauseTrim() {
        guard let started = pauseStarted else { return }
        pauseStarted = nil
        trimmingPause = false
        if player.rate > 0 { player.rate = rate }
        // Wall time spent in the pause at the faster speed, against the time it would have taken.
        let saved = Date().timeIntervalSince(started) * Double(pauseMultiplier - 1)
        UserDefaults.standard.set(PlaybackSettings.timeSaved + saved, forKey: PlaybackSettings.timeSavedKey)
        ListeningStats.shared.addSilence(saved)
    }

    // MARK: Headphone buttons

    /// Headphone double and triple presses arrive as next and previous track. Left on Skip,
    /// those commands stay off and the lock screen keeps its skip buttons.
    func applyRemoteSettings() {
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = PlaybackSettings.remoteNext != "skip"
        center.previousTrackCommand.isEnabled = PlaybackSettings.remotePrevious != "skip"
    }

    private func remoteNext() {
        switch PlaybackSettings.remoteNext {
        case "chapter":
            chapters.isEmpty ? skipForward() : nextChapter()
        case "upNext":
            if let next = queue().first { load(next, autoplay: true) } else { skipForward() }
        default:
            skipForward()
        }
    }

    private func remotePrevious() {
        switch PlaybackSettings.remotePrevious {
        case "chapter":
            chapters.isEmpty ? skipBack() : previousChapter()
        case "restart":
            seek(to: 0)
        default:
            skipBack()
        }
    }

    // MARK: Chapter skipping

    func isSkipped(_ chapter: Chapter, in episode: Episode) -> Bool {
        let marks = episode.skippedChapters.split(separator: ",").compactMap { Int($0) }
        return marks.contains(Int(chapter.start))
    }

    func toggleSkip(_ chapter: Chapter, in episode: Episode) {
        var marks = episode.skippedChapters.split(separator: ",").compactMap { Int($0) }
        let start = Int(chapter.start)
        if let index = marks.firstIndex(of: start) { marks.remove(at: index) } else { marks.append(start) }
        episode.skippedChapters = marks.map(String.init).joined(separator: ",")
    }

    func nextChapter() {
        guard let next = chapters.first(where: { $0.start > currentTime + 1 }) else { return }
        seek(to: next.start)
    }

    func previousChapter() {
        // Within the first few seconds of a chapter, go to the one before; otherwise restart this one.
        let starts = chapters.filter { $0.start <= currentTime }.map(\.start)
        guard let currentStart = starts.last else { seek(to: 0); return }
        if currentTime - currentStart < 4, starts.count > 1 {
            seek(to: starts[starts.count - 2])
        } else {
            seek(to: currentStart)
        }
    }

    func markPlayed(_ episode: Episode) {
        episode.isPlayed = true
        episode.isNew = false
        episode.keepOutOfArchive = false
        episode.position = 0
        episode.queueOrder = nil
        if isCurrent(episode) {
            pause()
            currentTime = 0
            pausedAt = nil
            movePlayer(to: 0)
        }
    }

    func markUnplayed(_ episode: Episode) {
        episode.isPlayed = false
        episode.position = 0
    }

    private func load(_ episode: Episode, autoplay: Bool, at start: Double? = nil) {
        savePosition()
        let token = UUID()
        loadToken = token
        cancelRecovery()
        wantsPlayback = autoplay
        seekPending = nil
        itemDurationKnown = false
        // A download whose file has gone missing plays from the web instead of failing.
        if episode.isDownloaded, let file = episode.localURL, !FileManager.default.fileExists(atPath: file.path) {
            AuxLog.warning("Download file missing for \(episode.title); streaming it")
            episode.localFileName = nil
        }

        current = episode
        nextInSeries = nil
        chapters = []
        adRanges = []
        repeatRanges = []
        currentTranscript = nil
        transcriptTrusted = false
        chapterArtwork = nil
        lastSkippedAd = nil
        adNotice = nil
        skippedAds = []
        lastStatTick = nil
        artwork = nil
        pausedAt = nil
        outroHandled = false
        endPauseTrim()
        tapAttached = false
        hasVideo = false
        duration = episode.duration
        rate = episode.podcast?.customSpeed ?? (episode.podcast?.isAudiobook == true ? bookRate : globalRate)
        if episode.isPlayed || (episode.duration > 0 && episode.position > episode.duration - 15) {
            episode.isPlayed = false
            episode.position = 0
        }
        if let intro = episode.podcast?.skipIntro, intro > 0, episode.position < Double(intro) {
            episode.position = Double(intro)
        }
        if let start { episode.position = max(start, 0) }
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
                let stitched = await BookAssets.stitch(files)
                guard loadToken == token else { return }
                guard let book = stitched else {
                    giveUp(episode)
                    return
                }
                if book.duration > 0 {
                    itemDurationKnown = true
                    duration = book.duration
                    if abs(episode.duration - book.duration) > 2 { episode.duration = book.duration }
                }
                chapters = book.chapters
                self.start(AVPlayerItem(asset: book.asset), episode: episode, autoplay: autoplay, token: token, findChapters: false)
            }
        } else if let url = episode.streamURL {
            self.start(AVPlayerItem(url: url), episode: episode, autoplay: autoplay, token: token, findChapters: true)
        } else {
            // Nothing to play. Without this, the last episode's audio would carry on under this one's name.
            player.pause()
            player.replaceCurrentItem(with: nil)
            wantsPlayback = false
            isPlaying = false
            updateNowPlaying()
            UndoCenter.shared.notify("This episode has no audio that can be played.")
            return
        }

        Task {
            if let artworkURL, let image = await ImageCache.shared.image(artworkURL), loadToken == token, chapterArtwork == nil {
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
        observeItem(item)
        player.defaultRate = rate
        applyEffects()
        updateSleepChapter()
        Task {
            let video = (try? await item.asset.loadTracks(withMediaType: .video)) ?? []
            if loadToken == token { hasVideo = !video.isEmpty }
        }
        if episode.position > 1 { movePlayer(to: episode.position) }
        if autoplay {
            configureSession()
            isPlaying = true
            player.play()
            confirmPlaying()
        }
        updateNowPlaying()

        guard findChapters else { return }
        let chaptersURL = episode.chaptersURL
        Task {
            if let loaded = try? await item.asset.load(.duration), loaded.isNumeric, loaded.seconds > 0, loadToken == token {
                duration = loaded.seconds
                itemDurationKnown = true
                if abs(episode.duration - loaded.seconds) > 2 { episode.duration = loaded.seconds }
                updateNowPlaying()
            }
        }
        Task {
            let found = await ChapterLoader.load(jsonURL: chaptersURL, asset: item.asset)
            guard loadToken == token else { return }
            chapters = found
            updateSleepChapter()
            // Times from a transcript are checked against the real length, so wait for it.
            if !itemDurationKnown, let loaded = try? await item.asset.load(.duration), loaded.isNumeric, loaded.seconds > 0 {
                guard loadToken == token else { return }
                duration = loaded.seconds
                itemDurationKnown = true
            }
            await loadTranscriptData(for: episode, token: token)
            if autoplay { Transcriber.shared.scheduleAutomatic() }
        }
    }

    /// Brings back the last unfinished episode, paused, so the mini player has it.
    private func restoreLastEpisode() {
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.lastPlayedAt != nil && !$0.isPlayed },
                                                  sortBy: [SortDescriptor(\.lastPlayedAt, order: .reverse)])
        descriptor.fetchLimit = 1
        if let episode = try? context.fetch(descriptor).first {
            load(episode, autoplay: false)
            // Smart resume still knows how long you've been away after the app was closed.
            let saved = UserDefaults.standard.double(forKey: Self.pausedAtKey)
            if saved > 0 { pausedAt = Date(timeIntervalSince1970: saved) }
        }
    }

    /// After a restore, loads the last episode into the mini player if nothing is loaded yet.
    func restoreIfIdle() {
        if current == nil { restoreLastEpisode() }
    }

    private func finishedCurrent() {
        guard let finished = current else { return }
        ListeningStats.shared.recordFinish(feedURL: finished.feedURL)
        finished.isPlayed = true
        finished.isNew = false
        finished.keepOutOfArchive = false
        finished.position = 0
        currentTime = 0
        try? context.save()

        if let book = finished.podcast, book.isAudiobook {
            nextInSeries = SeriesInfo.next(after: book, context: context)
        }
        if sleepTimer == .endOfEpisode || sleepTimer == .endOfChapter {
            wantsPlayback = false
            setSleepTimer(.off)
            return
        }
        if let next = queue().first ?? autoplayNext(after: finished) {
            load(next, autoplay: true)
        } else {
            wantsPlayback = false
        }
    }

    /// When Up Next is empty: the next episode of the same show, or the newest unplayed anywhere.
    private func autoplayNext(after finished: Episode) -> Episode? {
        guard let podcast = finished.podcast, !podcast.isAudiobook else { return nil }
        switch PlaybackSettings.autoplay {
        case "show":
            let candidates = podcast.episodes.filter { !$0.isPlayed && !$0.isArchived && $0.key != finished.key }
            if podcast.oldestFirst {
                return candidates.filter { $0.pubDate > finished.pubDate }.min { $0.pubDate < $1.pubDate }
            }
            return candidates.max { $0.pubDate < $1.pubDate }
        case "newest":
            let cutoff = Date().addingTimeInterval(-30 * 86_400)
            var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { !$0.isPlayed && !$0.isArchived && $0.pubDate > cutoff },
                                                      sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
            descriptor.fetchLimit = 40
            let recent = (try? context.fetch(descriptor)) ?? []
            return recent.first { $0.key != finished.key && $0.podcast?.isSubscribed == true }
        default:
            return nil
        }
    }

    /// Notes the position now and writes to disk a couple of seconds later, so pausing never waits on a save.
    private func savePosition(immediately: Bool = false) {
        // A finished episode stays at zero, even though the player is still sitting near its end.
        guard let current, player.currentItem != nil, !current.isPlayed else { return }
        let time = seekPending != nil ? currentTime : player.currentTime().seconds
        if time.isFinite, time > 0 { current.position = time }
        if duration > 60, current.position > duration - 20 {
            current.isPlayed = true
            current.position = 0
        }
        saveTask?.cancel()
        if immediately {
            try? context.save()
            return
        }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            try? self.context.save()
        }
    }

    func appDidEnterBackground() {
        savePosition(immediately: true)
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
    func addBookmark(note: String, quote: String = "", at time: Double? = nil) -> Bookmark? {
        guard let current else { return nil }
        let mark = Bookmark(episodeKey: current.key, time: time ?? currentTime)
        mark.quote = quote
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
            // Activating is a slow round trip to the audio server; once is enough until something takes it away.
            if !sessionActive {
                try session.setActive(true)
                sessionActive = true
            }
        } catch {
            AuxLog.error("Audio session", error)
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
                    self.sessionActive = false
                    self.interruptedWhilePlaying = self.wantsPlayback
                    self.savePosition()
                case .ended:
                    // iOS offers to resume even if you'd paused before the call, so only do it when you were
                    // listening, and haven't paused since.
                    let wasPlaying = self.interruptedWhilePlaying && self.wantsPlayback
                    self.interruptedWhilePlaying = false
                    if wasPlaying, AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) { self.resume() }
                @unknown default:
                    break
                }
            }
        })

        // Rare, but when iOS restarts its audio system every player goes silent until it's set up again.
        tokens.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                AuxLog.warning("iOS restarted its audio system")
                self.sessionConfigured = false
                self.sessionActive = false
                self.reopenItem()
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
                // A server that hangs up early looks like the end of the episode. Pick it back up instead.
                if self.itemDurationKnown, let current = self.current, !current.isDownloaded, !current.isBook,
                   self.duration > 120, self.currentTime < self.duration - 20, self.recoveryTries < 3 {
                    self.scheduleRecovery("the server stopped sending early")
                    return
                }
                self.finishedCurrent()
            }
        })

        // Problems worth keeping in the diagnostics log.
        tokens.append(center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem, let episode = self.current else { return }
                AuxLog.warning("Playback stalled at \(formatClock(self.currentTime)) in \(episode.title) (\(episode.isDownloaded ? "downloaded" : "streaming"))")
            }
        })
        tokens.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let reason = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "unknown error"
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                self.scheduleRecovery(reason)
            }
        })
        tokens.append(center.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let entry = item?.errorLog()?.events.last
            let text = entry.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? "unknown"
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem, let episode = self.current else { return }
                AuxLog.warning("Stream error in \(episode.title): \(text)")
            }
        })
    }

    // MARK: Player observation

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }

        // Reads the player's state at the moment it's handled, so a late notice can't flip the button back.
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            let reconcile: () -> Void = {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let playing = self.player.timeControlStatus != .paused
                    guard self.isPlaying != playing else { return }
                    self.isPlaying = playing
                    if !playing { self.pausedAt = self.pausedAt ?? .now }
                    self.updateNowPlaying()
                }
            }
            if Thread.isMainThread { reconcile() } else { DispatchQueue.main.async(execute: reconcile) }
        }
    }

    private func tick(_ time: CMTime) {
        guard time.isNumeric, let item = player.currentItem else { return }
        if let since = seekPending {
            // Still on the way to where you asked. If the finish is never reported, stop waiting after a few seconds.
            guard item.status == .readyToPlay, Date().timeIntervalSince(since) > 4 else { return }
            seekPending = nil
        }
        if recoveryTask == nil, recoveryTries > 0 || reconnecting, isPlaying, time.seconds > currentTime + 0.1 {
            recoveryTries = 0
            reconnecting = false
        }
        currentTime = time.seconds
        ticks += 1
        updateChapterArtwork()
        recordListening(at: time.seconds)
        // Ads: skip on their own when the show is set to, once per ad (seek back to hear one).
        if isPlaying, adMode == .auto, let ad = currentAd, !skippedAds.contains(ad.id) {
            skippedAds.insert(ad.id)
            let length = ad.end - currentTime
            ListeningStats.shared.addAdSkip(length)
            seek(to: ad.end)
            let seconds = Int(length.rounded())
            lastSkippedAd = ad
            showAdNotice(seconds < 90 ? "Skipped a \(seconds)-second ad" : "Skipped a \(seconds / 60)-minute ad")
        }
        if ticks % 20 == 0, isPlaying {
            current?.position = currentTime
        }
        if case .at(let deadline) = sleepTimer, Date() >= deadline {
            pause()
            setSleepTimer(.off)
        }
        // The last chapter runs to the end, where the episode finishes the usual way.
        if sleepTimer == .endOfChapter, isPlaying, let end = sleepChapterEnd, end < duration - 1, currentTime >= end - 0.2 {
            pause()
            setSleepTimer(.off)
            return
        }
        // Fade out over the last 30 seconds before the sleep timer stops, and back up if that moves away.
        if PlaybackSettings.sleepFade, isPlaying, let left = secondsUntilSleep, left < 30 {
            fading = true
            player.volume = Float(max(left / 30, 0.05))
        } else {
            restoreVolume()
        }
        // Skipped chapters: jump to the next chapter you haven't skipped.
        if isPlaying, !outroHandled, let episode = current, let chapter = currentChapter, isSkipped(chapter, in: episode) {
            if let next = chapters.first(where: { $0.start > chapter.start && !isSkipped($0, in: episode) }) {
                seek(to: next.start)
            } else {
                // Everything left is skipped: the episode is done.
                outroHandled = true
                player.pause()
                finishedCurrent()
            }
        }
        // Skip outro: treat the episode as finished once the outro starts.
        if !outroHandled, isPlaying, let outro = current?.podcast?.skipOutro, outro > 0,
           duration > Double(outro) + 60, currentTime >= duration - Double(outro) {
            outroHandled = true
            player.pause()
            finishedCurrent()
        }
    }

    private func recordListening(at position: Double) {
        let now = Date()
        if isPlaying, let last = lastStatTick, let episode = current {
            let wall = now.timeIntervalSince(last)
            let content = position - lastStatPosition
            if wall > 0, wall < 3, content > 0, content < 10 {
                ListeningStats.shared.add(wall: wall, content: content, rate: Double(rate),
                                          feedURL: episode.feedURL, showTitle: episode.showTitle)
            }
        }
        lastStatTick = isPlaying ? now : nil
        lastStatPosition = position
    }

    private func showAdNotice(_ text: String) {
        adNotice = text
        let shown = text
        Task {
            // Long enough to notice, reach over and say it wasn't an ad.
            try? await Task.sleep(for: .seconds(10))
            if adNotice == shown {
                adNotice = nil
                lastSkippedAd = nil
            }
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
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remoteNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remotePrevious() }
            return .success
        }
        applyRemoteSettings()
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

/// Small sums behind playback, kept apart so they can be tested.
enum PlaybackMath {
    /// Where the chapter being heard at `time` ends: the next chapter's start, or the end of the episode.
    static func chapterEnd(after time: Double, starts: [Double], duration: Double) -> Double? {
        guard !starts.isEmpty else { return nil }
        if let next = starts.sorted().first(where: { $0 > time + 0.5 }) { return next }
        return duration > 0 ? duration : nil
    }

    /// Reads "12-90,400-460".
    static func ranges(from text: String) -> [ClosedRange<Double>] {
        text.split(separator: ",").compactMap { part in
            let ends = part.split(separator: "-").compactMap { Double($0) }
            guard ends.count == 2, ends[0] <= ends[1] else { return nil }
            return ends[0]...ends[1]
        }
    }

    /// How much of the shorter stretch the two share, 0 to 1.
    static func overlap(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> Double {
        let shared = min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound)
        let shorter = max(min(a.upperBound - a.lowerBound, b.upperBound - b.lowerBound), 1)
        return max(shared, 0) / shorter
    }
}
