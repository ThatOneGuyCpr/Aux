import AVFoundation
import SwiftData
import XCTest
@testable import Aux

/// Plays real (generated) audio in the simulator.
@MainActor
final class PlaybackTests: XCTestCase {
    fileprivate var container: ModelContainer!
    fileprivate var engine: PlayerEngine!
    fileprivate var episode: Episode!

    override func setUp() async throws {
        container = try makeContainer()
        let context = container.mainContext
        let podcast = Podcast(feedURL: "https://x.invalid/play")
        context.insert(podcast)
        podcast.title = "Playback"
        episode = Episode(key: "https://x.invalid/play#\(UUID().uuidString)")
        context.insert(episode)
        episode.feedURL = podcast.feedURL
        episode.title = "Tone"
        episode.duration = 40
        let name = "test-\(UUID().uuidString).wav"
        _ = DemoLibrary.makeAudio(named: name, seconds: 40)
        episode.localFileName = name
        episode.podcast = podcast
        try context.save()
        UserDefaults.standard.set("off", forKey: PlaybackSettings.autoplayKey)
        engine = PlayerEngine(context: context)
    }

    override func tearDown() async throws {
        engine.unloadIfCurrent(episode)
        if let url = episode.localURL { try? FileManager.default.removeItem(at: url) }
        TranscriptStore.delete(episode.key)
        engine = nil
    }

    fileprivate func wait(_ seconds: Double, until done: () -> Bool = { false }) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    fileprivate func start(at seconds: Double) async {
        engine.play(episode, at: seconds)
        await wait(8) { engine.currentTime > seconds + 0.4 }
        XCTAssertGreaterThan(engine.currentTime, seconds + 0.3, "Playback should be moving")
    }

    private func addChapters(_ starts: [Double]) {
        let stored = StoredTranscript(key: episode.key, source: "feed", created: Date(), episodeTitle: "Tone", showTitle: "Playback",
                                      segments: [TranscriptSegment(start: 0, end: 5, text: "Hi", speaker: nil),
                                                 TranscriptSegment(start: 30, end: 40, text: "Bye", speaker: nil)],
                                      ads: [], chapters: starts.enumerated().map { StoredChapter(start: $0.element, title: "Part \($0.offset + 1)") },
                                      analysisVersion: TranscriptAnalysis.version)
        TranscriptStore.save(stored)
        episode.hasLocalTranscript = true
    }

    func testChapterEndMath() {
        let starts = [0.0, 100, 200]
        XCTAssertEqual(PlaybackMath.chapterEnd(after: 50, starts: starts, duration: 300), 100)
        XCTAssertEqual(PlaybackMath.chapterEnd(after: 99.8, starts: starts, duration: 300), 200)
        XCTAssertEqual(PlaybackMath.chapterEnd(after: 250, starts: starts, duration: 300), 300)
        XCTAssertNil(PlaybackMath.chapterEnd(after: 5, starts: [], duration: 300))
    }

    func testEndOfChapterStopsAndRestoresVolume() async {
        addChapters([0, 10, 20])
        await start(at: 7)
        await wait(4) { !engine.chapters.isEmpty }
        XCTAssertEqual(engine.chapters.count, 3)
        engine.setSleepTimer(.endOfChapter)
        await wait(8) { !engine.isPlaying }
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(engine.currentTime, 10, accuracy: 0.7)
        XCTAssertEqual(engine.sleepTimer, .off)
        XCTAssertEqual(engine.videoPlayer.volume, 1)
    }

    func testSeekDoesNotJumpBack() async {
        await start(at: 2)
        engine.seek(to: 25)
        var lowest = Double.infinity
        let end = Date().addingTimeInterval(1.5)
        while Date() < end {
            lowest = min(lowest, engine.currentTime)
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThanOrEqual(lowest, 24.9)
        XCTAssertGreaterThan(engine.currentTime, 25.2)
    }

    private func interruption(_ type: AVAudioSession.InterruptionType) {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if type == .ended { info[AVAudioSessionInterruptionOptionKey] = AVAudioSession.InterruptionOptions.shouldResume.rawValue }
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), userInfo: info)
    }

    func testCallWhilePausedStaysPaused() async {
        await start(at: 2)
        engine.pause()
        interruption(.began)
        interruption(.ended)
        await wait(0.5)
        XCTAssertFalse(engine.isPlaying)
    }

    func testCallWhilePlayingResumes() async {
        await start(at: 2)
        interruption(.began)
        engine.videoPlayer.pause()
        await wait(1) { !engine.isPlaying }
        XCTAssertFalse(engine.isPlaying)
        interruption(.ended)
        await wait(1)
        XCTAssertTrue(engine.isPlaying)
    }

    func testPlayButtonFlipsAtOnce() async {
        await start(at: 2)
        engine.pause()
        XCTAssertFalse(engine.isPlaying)
        engine.togglePlayPause()
        XCTAssertTrue(engine.isPlaying)
        // And never flickers back while the player catches up.
        for _ in 0..<40 {
            XCTAssertTrue(engine.isPlaying)
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    func testExpiredSleepTimerDoesNotStopTheNextSession() async {
        await start(at: 2)
        engine.setSleepTimer(.at(Date().addingTimeInterval(0.4)))
        engine.pause()
        await wait(0.6)
        engine.resume()
        await wait(1.5)
        XCTAssertTrue(engine.isPlaying)
    }

    func testEpisodeWithNoAudioStopsTheLastOne() async {
        await start(at: 2)
        let empty = Episode(key: "https://x.invalid/play#none")
        container.mainContext.insert(empty)
        empty.title = "Nothing"
        engine.play(empty)
        await wait(0.5)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertNil(engine.videoPlayer.currentItem)
    }

    func testMarkPlayedUndoPutsYouBack() async {
        await start(at: 12)
        engine.pause()
        let spot = episode.position
        Undoable.markPlayed(episode, engine: engine)
        XCTAssertTrue(episode.isPlayed)
        UndoCenter.shared.undo()
        XCTAssertFalse(episode.isPlayed)
        XCTAssertEqual(engine.currentTime, spot, accuracy: 0.1)
    }

    func testMissingDownloadFallsBackToStreaming() async {
        let lost = Episode(key: "https://x.invalid/play#lost")
        container.mainContext.insert(lost)
        lost.localFileName = "gone.mp3"
        lost.audioURL = "https://x.invalid/lost.mp3"
        engine.play(lost)
        XCTAssertNil(lost.localFileName)
        engine.unloadIfCurrent(lost)
    }

    func testRemovedDownloadStaysRemoved() {
        Undoable.removeDownload(episode)
        XCTAssertFalse(episode.isDownloaded)
        XCTAssertTrue(episode.skipAutoDownload)
        UndoCenter.shared.undo()
        XCTAssertTrue(episode.isDownloaded)
        XCTAssertFalse(episode.skipAutoDownload)
    }
}

extension PlaybackTests {
    func testNotAnAdGoesBackAndSticks() async {
        let words = [TranscriptSegment(start: 0, end: 5, text: "Hi", speaker: nil), TranscriptSegment(start: 30, end: 40, text: "Bye", speaker: nil)]
        TranscriptStore.save(StoredTranscript(key: episode.key, source: "feed", created: Date(), episodeTitle: "", showTitle: "", segments: words,
                                              ads: [AdRange(start: 6, end: 20, reason: "Ad read")], chapters: [],
                                              analysisVersion: TranscriptAnalysis.version))
        episode.hasLocalTranscript = true
        episode.podcast?.adMode = AdMode.auto.rawValue
        engine.play(episode, at: 4)
        await wait(8) { engine.currentTime > 19 }
        XCTAssertGreaterThan(engine.currentTime, 19, "The ad is skipped")
        guard let ad = engine.lastSkippedAd else { return XCTFail("The skip should be offered back") }
        engine.markNotAd(ad, goBack: true)
        XCTAssertEqual(engine.currentTime, 6, accuracy: 0.5)
        XCTAssertTrue(engine.adRanges.isEmpty)
        await wait(2.5)
        XCTAssertLessThan(engine.currentTime, 12, "It isn't skipped again")
    }
}

/// The last seconds of an episode.
extension PlaybackTests {
    private func longer() {
        let name = "test-\(UUID().uuidString).wav"
        _ = DemoLibrary.makeAudio(named: name, seconds: 80)
        if let old = episode.localURL { try? FileManager.default.removeItem(at: old) }
        episode.localFileName = name
        episode.duration = 80
    }

    func testPausingNearTheEndKeepsYourPlace() async {
        longer()
        await start(at: 66)
        engine.pause()
        XCTAssertFalse(episode.isPlayed)
        XCTAssertGreaterThan(episode.position, 66)
        engine.appDidEnterBackground()
        XCTAssertFalse(episode.isPlayed)
        engine.resume()
        await wait(1)
        XCTAssertGreaterThan(engine.currentTime, 65, "It picks up where it stopped, not at the start")
    }

    func testMovingOnNearTheEndFinishesIt() async {
        longer()
        await start(at: 66)
        let other = Episode(key: "https://x.invalid/play#other")
        container.mainContext.insert(other)
        other.audioURL = "https://x.invalid/other.mp3"
        engine.play(other)
        XCTAssertTrue(episode.isPlayed)
        XCTAssertEqual(episode.position, 0)
        engine.unloadIfCurrent(other)
    }

    func testOneClosedInItsLastSecondsIsNotBroughtBack() async throws {
        episode.duration = 3600
        episode.position = 3595
        episode.lastPlayedAt = .now
        let earlier = Episode(key: "https://x.invalid/play#earlier")
        container.mainContext.insert(earlier)
        earlier.duration = 3600
        earlier.position = 100
        earlier.lastPlayedAt = .now.addingTimeInterval(-500)
        earlier.audioURL = "https://x.invalid/earlier.mp3"
        try container.mainContext.save()
        let fresh = PlayerEngine(context: container.mainContext)
        XCTAssertEqual(fresh.current?.key, earlier.key)
        XCTAssertTrue(episode.isPlayed)
        fresh.unloadIfCurrent(earlier)
    }

    func testUndoingAnArchiveKeepsItOutOfTheArchive() {
        episode.keepOutOfArchive = true
        Undoable.archive(episode)
        XCTAssertFalse(episode.keepOutOfArchive)
        UndoCenter.shared.undo()
        XCTAssertTrue(episode.keepOutOfArchive)
        XCTAssertTrue(episode.isDownloaded)
    }
}
