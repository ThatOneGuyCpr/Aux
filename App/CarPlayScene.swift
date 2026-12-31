import CarPlay
import MediaPlayer
import Observation
import SwiftData
import UIKit

/// Aux on a car's screen: four tabs and Now Playing, drawn by CarPlay from what's listed here.
@MainActor
final class CarPlayScene: UIResponder, CPTemplateApplicationSceneDelegate {
    private var controller: CarPlayController?

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interface: CPInterfaceController) {
        AuxLog.info("CarPlay connected")
        controller = CarPlayController(interface: interface, core: AuxCore.engine, context: AuxCore.context)
        controller?.start()
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnectInterfaceController interface: CPInterfaceController) {
        AuxLog.info("CarPlay disconnected")
        controller?.stop()
        controller = nil
    }
}

/// What a row in the car shows, apart from CarPlay so it can be tested.
struct CarRow: Equatable {
    var id: String
    var title: String
    var detail: String
    var art: String?
    /// 0 to 1, or nothing for something you haven't started.
    var progress: Double?
    var playing = false
    var opens = false
}

@MainActor
enum CarContent {
    static func row(_ episode: Episode, engine: PlayerEngine, showName: Bool = true) -> CarRow {
        let position = engine.position(of: episode)
        let started = position > 1 && !episode.isPlayed && episode.duration > 0
        let length = started ? "\(formatLength(episode.duration - position)) left" : episode.duration > 0 ? formatLength(episode.duration) : ""
        let when = showName ? episode.showTitle : episodeDateLabel(episode.pubDate)
        return CarRow(id: episode.key, title: episode.title, detail: [when, length].filter { !$0.isEmpty }.joined(separator: " · "),
                      art: episode.artwork, progress: episode.isPlayed ? 1 : started ? position / episode.duration : nil,
                      playing: engine.isCurrent(episode))
    }

    static func row(_ show: Podcast) -> CarRow {
        let new = show.newCount
        return CarRow(id: show.feedURL, title: show.displayTitle, detail: new > 0 ? "\(new) new" : show.author, art: show.displayArtwork, opens: true)
    }

    static func row(book: Podcast, engine: PlayerEngine) -> CarRow? {
        guard let episode = book.episodes.first else { return nil }
        let position = engine.position(of: episode)
        let detail = episode.isPlayed ? "Finished" : position > 1 ? "\(formatLength(max(episode.duration - position, 0))) left" : book.author
        return CarRow(id: episode.key, title: book.displayTitle, detail: detail, art: book.displayArtwork,
                      progress: position > 1 && episode.duration > 0 ? position / episode.duration : nil, playing: engine.isCurrent(episode))
    }

    /// The buttons across the top of Shows: your playlists first, then the usual ones.
    static func pins(context: ModelContext, engine: PlayerEngine) -> [(title: String, icon: String, episodes: () -> [Episode])] {
        var pins: [(String, String, () -> [Episode])] = []
        for list in AuxLibrary.playlists(in: context).prefix(2) {
            pins.append((list.name, list.icon, { Library.episodes(for: list, context: context) }))
        }
        pins.append(("Downloaded", "arrow.down.circle.fill", { AuxLibrary.downloaded(in: context) }))
        pins.append(("Starred", "star.fill", { AuxLibrary.starred(in: context) }))
        return pins.map { (title: $0.0, icon: $0.1, episodes: $0.2) }
    }
}

@MainActor
final class CarPlayController: NSObject, CPNowPlayingTemplateObserver, CPInterfaceControllerDelegate {
    private let interface: CPInterfaceController
    private let engine: PlayerEngine
    private let context: ModelContext
    private var observer: NSObjectProtocol?
    private var refresh: Task<Void, Never>?
    private var running = false

    private lazy var shows = list("Shows", icon: "square.stack.fill", empty: "Follow shows on your iPhone and they appear here.", siri: true)
    private lazy var new = list("New", icon: "clock.fill", empty: "You're caught up.")
    private lazy var upNext = list("Up Next", icon: "list.bullet", empty: "Up Next is empty.")
    private lazy var books = list("Books", icon: "books.vertical.fill", empty: "Add audiobooks on your iPhone.")

    init(interface: CPInterfaceController, core engine: PlayerEngine, context: ModelContext) {
        self.interface = interface
        self.engine = engine
        self.context = context
    }

    private func list(_ title: String, icon: String, empty: String, siri: Bool = false) -> CPListTemplate {
        // "Ask Siri" at the top of Shows, for playing something without scrolling.
        let assistant = siri ? CPAssistantCellConfiguration(position: .top, visibility: .always, assistantAction: .playMedia) : nil
        let template = CPListTemplate(title: title, sections: [], assistantCellConfiguration: assistant)
        template.tabTitle = title
        template.tabImage = UIImage(systemName: icon)
        template.emptyViewTitleVariants = [empty]
        return template
    }

    func start() {
        running = true
        interface.delegate = self
        fill()
        interface.setRootTemplate(CPTabBarTemplate(templates: [shows, new, upNext, books]), animated: false, completion: nil)
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.add(self)
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.upNextTitle = "Up Next"
        nowPlaying.isAlbumArtistButtonEnabled = true
        updateButtons()
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fillSoon() }
        }
        watch()
        // Something was playing when you got in: go straight to it.
        if engine.isPlaying { interface.pushTemplate(nowPlaying, animated: false, completion: nil) }
    }

    func stop() {
        running = false
        refresh?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        CPNowPlayingTemplate.shared.remove(self)
    }

    /// Follows the parts of the player the car shows.
    private func watch() {
        withObservationTracking {
            _ = engine.current
            _ = engine.isPlaying
            _ = engine.rate
            _ = engine.currentAd
            _ = engine.sleepTimer
            _ = engine.chapters
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.updateButtons()
                self.fillSoon()
                self.watch()
            }
        }
    }

    private func fillSoon() {
        refresh?.cancel()
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.fill()
        }
    }

    // MARK: Tabs

    private var most: Int { Int(CPListTemplate.maximumItemCount) }

    private func fill() {
        let followed = AuxLibrary.shows(in: context)
        shows.headerGridButtons = CarContent.pins(context: context, engine: engine).prefix(4).map { pin in
            CPGridButton(titleVariants: [pin.title], image: UIImage(systemName: pin.icon) ?? UIImage()) { [weak self] _ in
                self?.openEpisodes(pin.title, pin.episodes())
            }
        }
        shows.updateSections([CPListSection(items: followed.prefix(most).map { show in
            item(CarContent.row(show)) { [weak self] in self?.open(show) }
        })])

        let fresh = AuxLibrary.new(in: context, limit: most)
        let calendar = Calendar.current
        let today = fresh.filter { calendar.isDateInToday($0.pubDate) }, earlier = fresh.filter { !calendar.isDateInToday($0.pubDate) }
        new.updateSections([("Today", today), ("Earlier", earlier)].filter { !$0.1.isEmpty }.map { title, episodes in
            CPListSection(items: episodes.map(playable), header: title, sectionIndexTitle: nil)
        })

        let queued = engine.queue()
        let total = QueueTime.line(queued, engine: engine)
        upNext.updateSections(queued.isEmpty ? [] : [CPListSection(items: queued.prefix(most).map(playable), header: total, sectionIndexTitle: nil)])

        books.updateSections([CPListSection(items: AuxLibrary.books(in: context).prefix(most).compactMap { book in
            guard let row = CarContent.row(book: book, engine: engine), let episode = book.episodes.first else { return nil }
            return item(row) { [weak self] in self?.play(episode) }
        })])
    }

    private func playable(_ episode: Episode) -> CPListItem {
        item(CarContent.row(episode, engine: engine)) { [weak self] in self?.play(episode) }
    }

    private func item(_ row: CarRow, action: @escaping () -> Void) -> CPListItem {
        let item = CPListItem(text: row.title, detailText: row.detail)
        item.accessoryType = row.opens ? .disclosureIndicator : .none
        item.isPlaying = row.playing
        item.playingIndicatorLocation = .trailing
        if let progress = row.progress { item.playbackProgress = min(max(progress, 0), 1) }
        item.handler = { _, done in
            action()
            done()
        }
        if let art = row.art {
            if let ready = ImageCache.shared.cached(art) { item.setImage(ready) } else {
                Task { if let image = await ImageCache.shared.image(art, size: .small) { item.setImage(image) } }
            }
        }
        return item
    }

    // MARK: Going deeper

    private func open(_ show: Podcast) {
        let ordered = show.episodes.filter { !$0.isArchived && (!show.hidePlayed || !$0.isPlayed) }
            .sorted { show.oldestFirst ? $0.pubDate < $1.pubDate : $0.pubDate > $1.pubDate }
        let items = ordered.prefix(most).map { episode in
            item(CarContent.row(episode, engine: engine, showName: false)) { [weak self] in self?.play(episode) }
        }
        push(show.displayTitle, items)
    }

    private func openEpisodes(_ title: String, _ episodes: [Episode]) {
        var items = episodes.prefix(most - 1).map(playable)
        if episodes.count > 1 {
            let all = CPListItem(text: "Play All", detailText: QueueTime.line(episodes, engine: engine), image: UIImage(systemName: "play.fill"))
            all.handler = { [weak self] _, done in
                AuxCore.play(episodes)
                self?.showNowPlaying()
                done()
            }
            items.insert(all, at: 0)
        }
        push(title, items)
    }

    private func push(_ title: String, _ items: [CPListItem]) {
        let template = CPListTemplate(title: title, sections: [CPListSection(items: items)])
        template.emptyViewTitleVariants = ["Nothing here yet."]
        interface.pushTemplate(template, animated: true, completion: nil)
    }

    private func play(_ episode: Episode) {
        engine.play(episode)
        showNowPlaying()
    }

    private func showNowPlaying() {
        guard interface.topTemplate !== CPNowPlayingTemplate.shared else { return }
        interface.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    // MARK: Now Playing

    private func updateButtons() {
        // CarPlay's own speed button reads "0×" whenever playback is paused, so this one draws the real speed.
        var buttons: [CPNowPlayingButton] = [
            CPNowPlayingImageButton(image: Self.picture(of: formatSpeed(engine.rate))) { [weak self] _ in
                guard let engine = self?.engine else { return }
                engine.setRate(PlayerEngine.speedPresets.first { $0 > engine.rate + 0.01 } ?? PlayerEngine.speedPresets[0])
            }
        ]
        func add(_ icon: String, on: Bool = false, _ run: @escaping (CarPlayController) -> Void) {
            guard let image = UIImage(systemName: icon) else { return }
            let button = CPNowPlayingImageButton(image: image) { [weak self] _ in if let self { run(self) } }
            button.isSelected = on
            buttons.append(button)
        }
        if engine.currentAd != nil {
            add("forward.end.alt.fill") { $0.engine.skipAd() }
        } else if !engine.chapters.isEmpty {
            add("forward.end.fill") { $0.engine.nextChapter() }
        }
        add("bookmark") { $0.bookmark() }
        add(engine.sleepTimer == .off ? "moon.zzz" : "moon.zzz.fill", on: engine.sleepTimer != .off) { $0.sleepMenu() }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons(buttons)
    }

    private static func picture(of text: String) -> UIImage {
        let most = CPNowPlayingButtonMaximumImageSize
        let font = UIFont.systemFont(ofSize: most.height * 0.62, weight: .semibold)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let fit = min(1, most.width / max(size.width, 1))
        return UIGraphicsImageRenderer(size: most).image { _ in
            let scaled = UIFont.systemFont(ofSize: font.pointSize * fit, weight: .semibold)
            let real = (text as NSString).size(withAttributes: [.font: scaled])
            (text as NSString).draw(at: CGPoint(x: (most.width - real.width) / 2, y: (most.height - real.height) / 2),
                                    withAttributes: [.font: scaled, .foregroundColor: UIColor.white])
        }.withRenderingMode(.alwaysTemplate)
    }

    /// Eyes on the road: the words are filled in from the transcript, no typing.
    private func bookmark() {
        let lines = engine.spokenLines
        let guess = SpokenLines.likelyQuote(at: engine.currentTime, in: lines)
        engine.addBookmark(note: "", quote: guess.map { QuoteText.words(lines[$0]) } ?? "", at: guess.flatMap { lines[$0.lowerBound].start })
        let done = CPAlertAction(title: "OK", style: .default) { [weak self] _ in self?.interface.dismissTemplate(animated: true, completion: nil) }
        interface.presentTemplate(CPAlertTemplate(titleVariants: ["Bookmarked at \(formatClock(engine.currentTime))", "Bookmarked"], actions: [done]),
                                  animated: true, completion: nil)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if self?.interface.presentedTemplate is CPAlertTemplate { self?.interface.dismissTemplate(animated: true, completion: nil) }
        }
    }

    private func sleepMenu() {
        func action(_ title: String, _ timer: SleepTimer?) -> CPAlertAction {
            CPAlertAction(title: title, style: timer == .off ? .destructive : .default) { [weak self] _ in
                if let timer { self?.engine.setSleepTimer(timer) }
                self?.interface.dismissTemplate(animated: true, completion: nil)
            }
        }
        var actions = [action("15 Minutes", .at(.now.addingTimeInterval(900))), action("30 Minutes", .at(.now.addingTimeInterval(1800)))]
        if !engine.chapters.isEmpty { actions.append(action("End of Chapter", .endOfChapter)) }
        actions.append(action("End of \(engine.isPlayingBook ? "Book" : "Episode")", .endOfEpisode))
        if engine.sleepTimer != .off { actions.append(action("Turn Off", .off)) }
        interface.presentTemplate(CPActionSheetTemplate(title: "Sleep Timer", message: nil, actions: actions), animated: true, completion: nil)
    }

    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ template: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            let queued = engine.queue()
            push("Playing Next", queued.prefix(most).map(playable))
        }
    }

    /// The show's name under the title goes to the show.
    nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_ template: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            if let show = engine.current?.podcast, !show.isAudiobook { open(show) }
        }
    }
}
