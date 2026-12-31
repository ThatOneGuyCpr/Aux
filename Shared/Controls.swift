import AppIntents
import Foundation

/// Buttons on widgets, the lock screen and Live Activities run in Aux itself. This is how they reach it:
/// the app fills these in when it starts, and iOS starts the app first if it isn't running.
@MainActor
final class AuxControls {
    static let shared = AuxControls()

    enum Command {
        case playPause
        case skipForward
        case skipBack
        case play(String)
        case addToSleepTimer(minutes: Int)
        case cancelSleepTimer
        case pauseDownloads
    }

    var run: ((Command) async -> Void)?

    func send(_ command: Command) async {
        // Started just for this: give the app a moment to set itself up.
        for _ in 0..<40 where run == nil { try? await Task.sleep(for: .milliseconds(50)) }
        await run?(command)
    }
}

struct PlayPauseIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await AuxControls.shared.send(.playPause)
        return .result()
    }
}

struct SkipForwardIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip Forward"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await AuxControls.shared.send(.skipForward)
        return .result()
    }
}

struct SkipBackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Skip Back"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await AuxControls.shared.send(.skipBack)
        return .result()
    }
}

/// Plays one episode from a widget.
struct PlayItemIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Episode"
    static let isDiscoverable = false
    @Parameter(title: "Episode") var key: String

    init() {}
    init(key: String) { self.key = key }

    func perform() async throws -> some IntentResult {
        await AuxControls.shared.send(.play(key))
        return .result()
    }
}

struct MoreSleepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Add 5 Minutes"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await AuxControls.shared.send(.addToSleepTimer(minutes: 5))
        return .result()
    }
}

struct CancelSleepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Turn Off Sleep Timer"
    static let isDiscoverable = false
    func perform() async throws -> some IntentResult {
        await AuxControls.shared.send(.cancelSleepTimer)
        return .result()
    }
}
