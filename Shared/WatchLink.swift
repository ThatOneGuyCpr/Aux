import Foundation

/// What the phone and the watch say to each other.
enum WatchLink {
    static let contextKey = "state"
    static let commandKey = "do"
    static let progressKey = "progress"
    static let itemKey = "item"
    static let artKey = "art"
    static let removeKey = "remove"

    enum Command: Codable, Equatable {
        case refresh
        case playPause, skipBack, skipForward, skipAd, bookmark
        case play(key: String)
        case speed(Double)
        case sleep(minutes: Int)
        case sleepEndOfChapter, sleepOff
    }

    static func pack(_ value: some Encodable) -> Data { (try? JSONEncoder().encode(value)) ?? Data() }
    static func unpack<T: Decodable>(_ type: T.Type, _ value: Any?) -> T? {
        (value as? Data).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}

/// Everything the watch shows, sent whenever it changes.
struct WatchState: Codable, Equatable, Sendable {
    var snapshot = WidgetSnapshot()
    var skipBack = 15
    var skipForward = 30
    var chapter: String?
    var adPlaying = false
    var sleepEnds: Date?
    var sleepOn = false
    /// Episodes that belong on the watch, in order, with how far along copying is.
    var onWatch: [OnWatch] = []

    struct OnWatch: Codable, Equatable, Hashable, Identifiable, Sendable {
        var item: WidgetSnapshot.Item
        var fraction: Double
        var id: String { item.key }
    }
}

/// Where you got to in something played on the watch.
struct WatchProgress: Codable, Equatable, Sendable {
    var key: String
    var position: Double
    var played: Bool
    var at: Date
    var listened: Double
}
