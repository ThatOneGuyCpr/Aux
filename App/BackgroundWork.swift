import BackgroundTasks
import Intents
import SwiftData
import UIKit
import UserNotifications

/// The bits of app life SwiftUI doesn't cover.
final class AuxDelegate: NSObject, UIApplicationDelegate {
    /// Told to iOS once background downloads have been handed over.
    @MainActor static var finishedBackgroundDownloads: (() -> Void)?

    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? PlayMediaHandler() : nil
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        Self.finishedBackgroundDownloads = completionHandler
    }
}

/// Looks for new episodes while Aux is closed. iOS decides exactly when, from how often you open it.
enum BackgroundWork {
    static let refreshID = "com.auxpod.app.refresh"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = Date().addingTimeInterval(30 * 60)
        do { try BGTaskScheduler.shared.submit(request) } catch { AuxLog.info("Background refresh isn't available: \(error.localizedDescription)") }
    }

    @MainActor
    static func refresh() async {
        // Ask for the next one first, in case this one runs out of time.
        schedule()
        let started = Date()
        await FeedService.refreshAll(context: AuxCore.context)
        Notifier.shared.settle()
        Notifier.shared.scheduleGoals()
        await CloudSync.shared.syncNow()
        AuxLog.info(String(format: "Background refresh took %.1fs", Date().timeIntervalSince(started)))
    }
}

/// Notifications: new episodes and book goals. Off until you turn them on.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    static let episodesKey = "aux.notifyEpisodes"
    static let goalsKey = "aux.notifyGoals"
    static let goalHourKey = "aux.notifyGoalHour"

    enum Episodes: String, CaseIterable, Identifiable {
        case off, chosen, all
        var id: Self { self }
        var label: String {
            switch self {
            case .off: "Off"
            case .chosen: "Shows I Pick"
            case .all: "Every Show"
            }
        }
    }

    static var episodes: Episodes { Episodes(rawValue: UserDefaults.standard.string(forKey: episodesKey) ?? "") ?? .off }
    static var goals: Bool { UserDefaults.standard.bool(forKey: goalsKey) }
    static var goalHour: Int { UserDefaults.standard.object(forKey: goalHourKey) as? Int ?? 19 }

    /// New since the last time notifications went out.
    private var waiting: [Note] = []

    struct Note: Equatable {
        var key: String
        var feedURL: String
        var show: String
        var title: String
        var art: String?
        /// Set to come down by itself, so the notification waits until it has.
        var downloading: Bool
        var downloaded = false
    }

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let play = UNNotificationAction(identifier: "play", title: "Play", options: [], icon: UNNotificationActionIcon(systemImageName: "play.fill"))
        let queue = UNNotificationAction(identifier: "queue", title: "Add to Up Next", options: [], icon: UNNotificationActionIcon(systemImageName: "text.badge.plus"))
        center.setNotificationCategories([UNNotificationCategory(identifier: "episode", actions: [play, queue], intentIdentifiers: [])])
    }

    /// Asks permission the first time something is turned on.
    static func allow() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func wants(_ show: Podcast) -> Bool {
        switch episodes {
        case .off: false
        case .chosen: show.notify == 1
        case .all: show.notify != 0
        }
    }

    // MARK: New episodes

    /// Called as feeds are read. Only counts while you're not looking at Aux.
    func arrived(_ episodes: [Episode]) {
        guard Self.episodes != .off, UIApplication.shared.applicationState != .active else { return }
        for episode in episodes {
            guard let show = episode.podcast, Self.wants(show), !waiting.contains(where: { $0.key == episode.key }) else { continue }
            waiting.append(Note(key: episode.key, feedURL: show.feedURL, show: show.displayTitle, title: episode.title, art: episode.artwork,
                                downloading: show.autoDownload))
        }
    }

    func downloaded(_ episode: Episode) {
        guard let index = waiting.firstIndex(where: { $0.key == episode.key }) else { return }
        waiting[index].downloaded = true
        waiting[index].downloading = false
        Task { await post(Self.messages([waiting.remove(at: index)])) }
    }

    /// Sends what's ready. Ones still downloading follow when they're here.
    func settle() {
        for index in waiting.indices where waiting[index].downloading {
            // Not actually coming down (no Wi-Fi, or the storage limit): don't hold it back.
            if let episode = AuxLibrary.episode(waiting[index].key, in: AuxCore.context), !AuxCore.downloads.isDownloading(episode) {
                waiting[index].downloading = false
                waiting[index].downloaded = episode.isDownloaded
            }
        }
        let ready = waiting.filter { !$0.downloading }
        waiting.removeAll { !$0.downloading }
        Task { await post(Self.messages(ready)) }
    }

    struct Message: Equatable {
        var id: String
        var title: String
        var body: String
        var art: String?
        var thread: String
        var key: String?
    }

    /// Two at most get their own; a morning's worth of new episodes becomes one line.
    nonisolated static func messages(_ notes: [Note]) -> [Message] {
        let single = notes.count <= 3 ? notes : Array(notes.prefix(2))
        var messages = single.map {
            Message(id: $0.key, title: $0.show, body: "\u{201C}\($0.title)\u{201D} is out\($0.downloaded ? " and downloaded" : "").",
                    art: $0.art, thread: $0.feedURL, key: $0.key)
        }
        let rest = notes.dropFirst(single.count)
        if !rest.isEmpty {
            var names: [String] = []
            for note in rest where !names.contains(note.show) { names.append(note.show) }
            let shown = names.count > 3 ? names.prefix(2) + ["\(names.count - 2) other shows"] : names[...]
            messages.append(Message(id: "more", title: "\(rest.count) more new episodes", body: ListFormatter.localizedString(byJoining: Array(shown)),
                                    art: rest.first?.art, thread: "more", key: nil))
        }
        return messages
    }

    private func post(_ messages: [Message]) async {
        for message in messages {
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.body
            content.sound = .default
            content.threadIdentifier = message.thread
            if let key = message.key {
                content.categoryIdentifier = "episode"
                content.userInfo = ["key": key]
            } else {
                content.userInfo = ["go": "new"]
            }
            await attach(message.art, to: content)
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: message.id, content: content, trigger: nil))
        }
    }

    /// iOS takes the file it's given, so hand over a copy.
    private func attach(_ art: String?, to content: UNMutableNotificationContent) async {
        guard let art, let name = await WidgetFeed.art(art) else { return }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard (try? FileManager.default.copyItem(at: AuxShared.artworkFolder.appendingPathComponent(name), to: copy)) != nil,
              let picture = try? UNNotificationAttachment(identifier: "art", url: copy) else { return }
        content.attachments = [picture]
    }

    // MARK: Book goals

    /// One reminder a day for the book due soonest, worked out again each time so the number is right.
    func scheduleGoals() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["goal"])
        guard Self.goals else { return }
        let books = AuxLibrary.books(in: AuxCore.context).compactMap { book in BookGoal(book: book, engine: AuxCore.engine).map { (book, $0) } }
        guard let (book, goal) = books.filter({ !$0.1.finished && !$0.1.missed }).min(by: { $0.1.date < $1.1.date }) else { return }
        let calendar = Calendar.current
        let now = Date()
        var when = calendar.date(bySettingHour: Self.goalHour, minute: 0, second: 0, of: now) ?? now
        // Today's listening is done, or the time has passed: tomorrow it is.
        var minutes = max(goal.perDay - goal.today, 0)
        if when <= now || minutes < 60 {
            when = calendar.date(byAdding: .day, value: 1, to: when) ?? now
            minutes = goal.perDay
        }
        let content = UNMutableNotificationContent()
        content.title = book.displayTitle
        content.body = Self.goalLine(seconds: minutes, hour: Self.goalHour, by: goal.date)
        content.sound = .default
        content.threadIdentifier = "goals"
        if let key = book.episodes.first?.key { content.userInfo = ["key": key, "book": true] }
        let art = book.displayArtwork
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: when)
        Task {
            await attach(art, to: content)
            try? await center.add(UNNotificationRequest(identifier: "goal", content: content,
                                                        trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    nonisolated static func goalLine(seconds: Double, hour: Int, by date: Date) -> String {
        "\(formatLength(max(seconds, 60))) \(hour >= 17 ? "tonight" : "today") keeps you on track to finish by \(date.formatted(.dateTime.month(.abbreviated).day()))."
    }

    // MARK: Tapping one

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let key = info["key"] as? String, isBook = info["book"] as? Bool ?? false, action = response.actionIdentifier
        await MainActor.run {
            guard let key, let episode = AuxLibrary.episode(key, in: AuxCore.context) else {
                UIApplication.shared.open(AuxShared.newLink)
                return
            }
            switch action {
            case "play": AuxCore.engine.play(episode)
            case "queue": AuxCore.engine.addToQueue(episode)
            default: UIApplication.shared.open(isBook ? AuxShared.showLink(episode.feedURL) : AuxShared.episodeLink(key))
            }
        }
    }
}
