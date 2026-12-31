import AVFoundation
import CoreMotion
import MediaPlayer
import Observation
import SwiftData
import SwiftUI
import UIKit

/// Plays episodes and books. This file holds its state and the basic controls; the rest is in the files next to it:
/// Loading, Clock, Ads, Chapters, Sleep, Effects, Queue, Session and LockScreen.
@MainActor
@Observable
final class PlayerEngine {
    var current: Episode?
    var isPlaying = false
    var currentTime: Double = 0
    var duration: Double = 0
    var rate: Float
    var chapters: [Chapter] = []
    var tint: Color = Color(white: 0.16)
    var palette: [Color] = []
    var hasVideo = false

    /// True while trim silence is speeding through a pause.
    var trimmingPause = false

    /// Ad reads found in this episode's chapters or transcript.
    var adRanges: [AdRange] = []

    /// A short note after an ad is skipped automatically.
    var adNotice: String?

    var sleepTimer: SleepTimer = .off

    /// The current chapter's own picture, when it has one and Chapter Artwork is on.
    var chapterArtwork: String?

    /// The ad that was just skipped automatically, while its note is up.
    var lastSkippedAd: AdRange?

    /// True while a dropped stream is being picked back up.
    var reconnecting = false

    /// The app's one engine, for library upkeep that needs to know what's playing.
    static weak var shared: PlayerEngine?

    static let speedPresets: [Float] = [0.8, 1.0, 1.2, 1.5, 1.8, 2.0, 2.5]

    // Shared with the engine's other files. Nothing outside this folder should touch these.
    @ObservationIgnored let context: ModelContext
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored var timeObserver: Any?
    @ObservationIgnored var statusObservation: NSKeyValueObservation?
    @ObservationIgnored var tokens: [NSObjectProtocol] = []
    @ObservationIgnored var artwork: MPMediaItemArtwork?
    @ObservationIgnored var sessionConfigured = false
    @ObservationIgnored var sessionActive = false
    @ObservationIgnored var saveTask: Task<Void, Never>?

    /// What you asked for, as opposed to `isPlaying`, which also changes when a call or a dead stream stops the audio.
    @ObservationIgnored var wantsPlayback = false

    @ObservationIgnored var interruptedWhilePlaying = false
    @ObservationIgnored private var seekID = 0
    @ObservationIgnored var seekPending: Date?
    @ObservationIgnored var sleepChapterEnd: Double?
    @ObservationIgnored var itemObservation: NSKeyValueObservation?
    @ObservationIgnored var itemDurationKnown = false
    @ObservationIgnored var recoveryTask: Task<Void, Never>?
    @ObservationIgnored var recoveryTries = 0
    @ObservationIgnored var ticks = 0
    @ObservationIgnored var skippedAds: Set<Int> = []
    @ObservationIgnored var lastStatTick: Date?
    @ObservationIgnored var lastStatPosition: Double = 0
    @ObservationIgnored var loadToken = UUID()
    @ObservationIgnored var pausedAt: Date?
    @ObservationIgnored var outroHandled = false
    @ObservationIgnored let effects = EffectsState()
    @ObservationIgnored var tapAttached = false
    @ObservationIgnored var pauseStarted: Date?
    @ObservationIgnored var pauseMultiplier: Float = 1
    @ObservationIgnored let motion = CMMotionManager()
    @ObservationIgnored var lastShake = Date.distantPast
    @ObservationIgnored var shakeHits = 0
    @ObservationIgnored var fading = false
    @ObservationIgnored var noticeTask: Task<Void, Never>?

    private static let rateKey = "auxPlaybackRate"
    static let skipBackKey = "auxSkipBack"
    static let skipForwardKey = "auxSkipForward"
    static let smartResumeKey = "auxSmartResume"
    static let pausedAtKey = "aux.pausedAt"
    static let skipChoices = [5, 10, 15, 30, 45, 60, 75, 90]

    /// After a series book ends: the next unfinished book in that series, to offer.
    var nextInSeries: Podcast?

    /// The transcript and repeated-audio finds for the episode playing, kept so either can be updated alone.
    @ObservationIgnored var currentTranscript: StoredTranscript?

    @ObservationIgnored var repeatRanges: [AdRange] = []
    @ObservationIgnored var transcriptTrusted = false
    static let chapterArtKey = "aux.chapterArtwork"

    // MARK: Settings

    /// 0.5× to 3× in tenths.
    static let speeds: [Float] = (5...30).map { Float($0) / 10 }

    /// The nearest speed Aux offers.
    static func cleanSpeed(_ value: Float) -> Float { min(max((value * 10).rounded() / 10, 0.5), 3) }

    /// The player itself, for drawing video.
    var videoPlayer: AVPlayer { player }

    /// Skip lengths from Settings. SF Symbols has matching icons for every choice.
    var skipBackSeconds: Int { Self.setting(Self.skipBackKey, default: 15) }

    var skipForwardSeconds: Int { Self.setting(Self.skipForwardKey, default: 30) }

    static func setting(_ key: String, default value: Int) -> Int {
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

    var remaining: Double { max(duration - currentTime, 0) }

    // MARK: Playback

    func isCurrent(_ episode: Episode) -> Bool {
        current?.key == episode.key
    }

    /// Live position for the playing episode, stored position for the rest.
    func position(of episode: Episode) -> Double {
        isCurrent(episode) ? currentTime : episode.position
    }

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
            // Otherwise a retry already on its way would open it a second time.
            cancelRecovery()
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
    func confirmPlaying() {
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
        CloudSync.shared.changed()
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func skipBack() { skip(by: -Double(skipBackSeconds)) }
    func skipForward() { skip(by: Double(skipForwardSeconds)) }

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
        chapterArtwork = nil
        lastSkippedAd = nil
        adNotice = nil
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
    func movePlayer(to seconds: Double) {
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
}
