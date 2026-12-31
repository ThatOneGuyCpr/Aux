import Foundation

/// What the app, its widgets and the watch all agree on.
enum AuxShared {
    static let appGroup = "group.com.auxpod.app"

    /// The folder the app and its widgets can both read. Falls back to the app's own when there's no group.
    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static var artworkFolder: URL {
        let folder = container.appendingPathComponent("WidgetArt", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    // Links back into the app from a widget or a Live Activity.
    static func episodeLink(_ key: String) -> URL { link("episode", key) }
    static func showLink(_ feedURL: String) -> URL { link("show", feedURL) }
    static let playerLink = URL(string: "aux://player")!
    static let upNextLink = URL(string: "aux://upnext")!
    static let newLink = URL(string: "aux://new")!
    static let statsLink = URL(string: "aux://stats")!
    static let downloadsLink = URL(string: "aux://downloads")!

    private static func link(_ host: String, _ id: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "aux"
        parts.host = host
        parts.queryItems = [URLQueryItem(name: "id", value: id)]
        return parts.url!
    }
}

/// Everything widgets draw from, written by the app whenever it changes.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Hashable, Identifiable, Sendable {
        var key: String
        var title: String
        var show: String
        /// A picture's name in the shared artwork folder.
        var art: String?
        /// Dark color from the artwork, as 0xRRGGBB.
        var tint: Int?
        var duration: Double
        var position: Double
        var date: Date?
        var isBook = false

        var id: String { key }
        var left: Double { max(duration - position, 0) }
        var fraction: Double { duration > 0 ? min(max(position / duration, 0), 1) : 0 }
    }

    struct Day: Codable, Equatable, Hashable, Sendable {
        var date: Date
        var seconds: Double
    }

    struct Goal: Codable, Equatable, Hashable, Sendable {
        var title: String
        var line: String
        var progress: Double
    }

    var updated = Date()
    var current: Item?
    var isPlaying = false
    var rate: Double = 1
    var upNext: [Item] = []
    var upNextCount = 0
    /// Listening time left in Up Next, at each show's speed.
    var upNextSeconds = 0.0
    var new: [Item] = []
    var newCount = 0
    var newToday = 0
    var week: [Day] = []
    var weekSaved = 0.0
    var weekFinished = 0
    var goal: Goal?

    var weekSeconds: Double { week.reduce(0) { $0 + $1.seconds } }

    static var file: URL { AuxShared.container.appendingPathComponent("widgets.json") }

    static func load() -> WidgetSnapshot {
        guard let data = try? Data(contentsOf: file) else { return WidgetSnapshot() }
        return (try? JSONDecoder().decode(WidgetSnapshot.self, from: data)) ?? WidgetSnapshot()
    }

    func save() { try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic) }

    /// Where the current episode should be by now, since widgets are drawn long after they're written.
    func position(at date: Date) -> Double {
        guard let current else { return 0 }
        guard isPlaying else { return current.position }
        return min(current.position + date.timeIntervalSince(updated) * rate, current.duration)
    }

    /// Made up, for the widget gallery.
    static var sample: WidgetSnapshot {
        let now = Date()
        func item(_ n: Int, _ title: String, _ show: String, _ minutes: Double, at position: Double = 0, tint: Int) -> Item {
            Item(key: "sample\(n)", title: title, show: show, art: nil, tint: tint, duration: minutes * 60, position: position * 60,
                 date: now.addingTimeInterval(-Double(n) * 7200))
        }
        var s = WidgetSnapshot()
        s.current = item(0, "The Vending Machine Incident", "Second Shift", 52, at: 19, tint: 0x5B2A86)
        s.upNext = [item(1, "Budget Night Runs Long", "Statehouse Weekly", 38, tint: 0x0F4C75), item(2, "Chapter 1: The Ledger", "Paper Trail", 61, tint: 0xA87C10),
                    item(3, "Forty Points off the Bench", "Deep Bench", 44, tint: 0xC0392B), item(4, "The Eel Question", "Tidal", 27, tint: 0x128A72)]
        s.upNextCount = 4
        s.upNextSeconds = 10_200
        s.new = [s.upNext[0], item(5, "Ribs, Roads and Rental Cars", "Turnbuckle", 72, tint: 0xE67E22), s.upNext[3], s.upNext[1]]
        s.newCount = 6
        s.newToday = 3
        let calendar = Calendar.current
        s.week = zip(-6...0, [48.0, 95, 20, 130, 66, 12, 84]).map { day, minutes in
            Day(date: calendar.date(byAdding: .day, value: day, to: calendar.startOfDay(for: now))!, seconds: minutes * 60)
        }
        s.weekSaved = 5400
        s.weekFinished = 9
        return s
    }
}

/// "2 hr 41 min", "24 min"
func shortLength(_ seconds: Double) -> String {
    let minutes = max(Int((seconds / 60).rounded()), seconds > 0 ? 1 : 0)
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return "\(m) min" }
    return m == 0 ? "\(h) hr" : "\(h) hr \(m) min"
}
