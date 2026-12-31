import Foundation
import Observation
import SwiftData
import SwiftUI

/// One download, from waiting to done. Each is its own object, so a row only redraws for its own progress.
@MainActor
@Observable
final class DownloadItem: Identifiable {
    enum Phase: Equatable {
        case waiting
        case waitingForWiFi
        case running
        case retrying(Date)
        case failed(String)
    }

    let key: String
    let title: String
    let show: String
    let artwork: String?
    let url: URL
    /// Started by auto-download with Wi-Fi Only on.
    let wifiOnly: Bool
    fileprivate(set) var phase: Phase = .waiting
    fileprivate(set) var fraction = 0.0
    @ObservationIgnored fileprivate var tries = 0

    nonisolated var id: String { key }

    var isFailed: Bool { if case .failed = phase { true } else { false } }

    var status: String {
        switch phase {
        case .waiting: "Waiting"
        case .waitingForWiFi: "Waiting for Wi-Fi"
        case .running: fraction > 0 ? "\(Int(fraction * 100))%" : "Starting"
        case .retrying: "Trying again soon"
        case .failed(let message): message
        }
    }

    init(episode: Episode, url: URL, wifiOnly: Bool) {
        key = episode.key
        title = episode.title
        show = episode.showTitle
        artwork = episode.artwork
        self.url = url
        self.wifiOnly = wifiOnly
    }
}

/// Runs a few downloads at a time and lines up the rest. A dropped connection picks up where it stopped,
/// failures get a few more tries, and anything unfinished starts again the next time Aux opens.
/// Downloads only run while Aux is open or playing; LiveContainer apps can't use system background downloads.
@MainActor
@Observable
final class DownloadManager {
    private(set) var items: [String: DownloadItem] = [:]
    /// Keys in the order they were asked for.
    private(set) var order: [String] = []

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let relay = DownloadRelay()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid

    static let atOnce = 3
    static let pendingKey = "aux.pendingDownloads"
    /// Seconds to wait before each new try.
    static var retryWaits: [Double] = [3, 10, 30, 60, 120]

    /// The app's one download manager, for library upkeep after a refresh.
    static weak var current: DownloadManager?

    static let sessionID = "com.auxpod.app.downloads"
    /// Cancelled ones, so a file that lands in the same moment isn't kept.
    @ObservationIgnored private var cancelled: Set<String> = []

    /// `background` hands downloads to iOS, which carries on with them after Aux is closed.
    init(context: ModelContext, defaults: UserDefaults = .standard, background: Bool = false) {
        self.context = context
        self.defaults = defaults
        let configuration = background ? URLSessionConfiguration.background(withIdentifier: Self.sessionID) : .default
        if background {
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
        }
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 60
        configuration.httpMaximumConnectionsPerHost = Self.atOnce
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: relay, delegateQueue: nil)
        relay.onProgress = { [weak self] key, fraction in
            Task { @MainActor in
                guard let item = self?.items[key] else { return }
                item.fraction = fraction
                ActivityKeeper.shared.downloadMoved(key, fraction: fraction, bytes: self?.tasks[key]?.countOfBytesExpectedToReceive)
            }
        }
        relay.onFinish = { [weak self] key, result in
            Task { @MainActor in self?.finished(key, result) }
        }
        relay.onAllDone = {
            Task { @MainActor in
                AuxDelegate.finishedBackgroundDownloads?()
                AuxDelegate.finishedBackgroundDownloads = nil
            }
        }
        Self.current = self
        NetworkStatus.shared.onChange { [weak self] in
            Task { @MainActor in self?.pump() }
        }
    }

    // MARK: Asking

    var list: [DownloadItem] { order.compactMap { items[$0] } }

    func item(_ episode: Episode) -> DownloadItem? { items[episode.key] }

    /// Waiting, running or about to try again.
    func isDownloading(_ episode: Episode) -> Bool {
        guard let item = items[episode.key] else { return false }
        return !item.isFailed
    }

    func download(_ episode: Episode, automatic: Bool = false) {
        guard episode.localFileName == nil, !episode.isBook, !isDownloading(episode) else { return }
        guard let url = URL(string: episode.audioURL), url.scheme?.hasPrefix("http") == true else {
            UndoCenter.shared.notify("This episode has no audio to download.")
            return
        }
        episode.skipAutoDownload = false
        let item = DownloadItem(episode: episode, url: url, wifiOnly: automatic && LibrarySettings.wifiOnly)
        items[episode.key] = item
        order.removeAll { $0 == episode.key }
        // What you ask for goes ahead of what auto-download lined up.
        if !automatic, let firstAutomatic = order.firstIndex(where: { items[$0]?.wifiOnly == true && tasks[$0] == nil }) {
            order.insert(episode.key, at: firstAutomatic)
        } else {
            order.append(episode.key)
        }
        remember()
        ActivityKeeper.shared.downloadAsked(episode.key, seconds: episode.duration, art: episode.artwork)
        pump()
    }

    func retry(_ item: DownloadItem) {
        item.tries = 0
        item.phase = .waiting
        remember()
        pump()
    }

    func cancel(_ episode: Episode) { cancel(key: episode.key) }

    func cancel(key: String) {
        cancelled.insert(key)
        tasks[key]?.cancel()
        tasks[key] = nil
        ResumeFiles.delete(key)
        drop(key)
        ActivityKeeper.shared.downloadCancelled(key)
        pump()
    }

    /// Picks up downloads iOS has been running since before Aux opened.
    func adoptRunning() async {
        for task in await session.allTasks {
            guard let task = task as? URLSessionDownloadTask, let (key, _) = DownloadRelay.parts(task), tasks[key] == nil,
                  let episode = AuxLibrary.episode(key, in: context), episode.localFileName == nil, let url = URL(string: episode.audioURL) else {
                continue
            }
            let item = items[key] ?? DownloadItem(episode: episode, url: url, wifiOnly: false)
            item.phase = .running
            items[key] = item
            if !order.contains(key) { order.append(key) }
            tasks[key] = task
        }
    }

    /// Starts again whatever was unfinished when Aux last closed.
    func resumePending() async {
        await adoptRunning()
        let keys = defaults.stringArray(forKey: Self.pendingKey) ?? []
        guard !keys.isEmpty else { return }
        let found = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? []
        let byKey = Dictionary(found.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for key in keys {
            if let episode = byKey[key], episode.localFileName == nil, !episode.isArchived { download(episode, automatic: true) }
        }
        remember()
    }

    // MARK: Running

    private func pump() {
        for key in order where tasks.count < Self.atOnce && tasks[key] == nil {
            guard let item = items[key] else { continue }
            switch item.phase {
            case .waiting, .waitingForWiFi: break
            case .retrying(let when) where when <= .now: break
            default: continue
            }
            if item.wifiOnly && !NetworkStatus.shared.isOnWiFi {
                item.phase = .waitingForWiFi
                continue
            }
            begin(item)
        }
        keepAwake()
    }

    private func begin(_ item: DownloadItem) {
        let task: URLSessionDownloadTask
        if let saved = ResumeFiles.load(item.key) {
            ResumeFiles.delete(item.key)
            task = session.downloadTask(withResumeData: saved)
        } else {
            var request = URLRequest(url: item.url)
            request.setValue(FeedFetcher.userAgent, forHTTPHeaderField: "User-Agent")
            request.allowsExpensiveNetworkAccess = !item.wifiOnly
            request.allowsConstrainedNetworkAccess = !item.wifiOnly
            task = session.downloadTask(with: request)
        }
        let ext = item.url.pathExtension.isEmpty || item.url.pathExtension.count > 4 ? "mp3" : item.url.pathExtension.lowercased()
        let name = UUID().uuidString + "." + ext
        // The task carries its own label, for when iOS finishes it in a later launch.
        task.taskDescription = item.key + "\n" + name
        cancelled.remove(item.key)
        relay.add(task, key: item.key, destination: DownloadPaths.directory.appendingPathComponent(name))
        tasks[item.key] = task
        item.phase = .running
        task.resume()
    }

    private func finished(_ key: String, _ result: DownloadRelay.Outcome) {
        guard tasks[key] != nil, let item = items[key] else {
            guard case .saved(let name) = result else { return }
            let file = DownloadPaths.directory.appendingPathComponent(name)
            // Finished while Aux was closed: iOS started it back up to hand this over.
            if !cancelled.contains(key), let episode = AuxLibrary.episode(key, in: context), episode.localFileName == nil {
                episode.localFileName = name
                try? context.save()
                Notifier.shared.downloaded(episode)
            } else {
                // Cancelled in the last moment: don't leave the file lying around.
                try? FileManager.default.removeItem(at: file)
            }
            return
        }
        tasks[key] = nil
        switch result {
        case .saved(let name):
            var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
            descriptor.fetchLimit = 1
            if let episode = try? context.fetch(descriptor).first, episode.localFileName == nil {
                episode.localFileName = name
                try? context.save()
                Notifier.shared.downloaded(episode)
                Transcriber.shared.scheduleAutomatic()
            } else {
                try? FileManager.default.removeItem(at: DownloadPaths.directory.appendingPathComponent(name))
            }
            drop(key)
            ActivityKeeper.shared.downloadEnded(key, saved: true)
        case .dropped(let reason, let resume):
            if let resume { ResumeFiles.save(resume, key: key) }
            guard item.tries < Self.retryWaits.count else {
                fail(item, reason)
                break
            }
            let wait = Self.retryWaits[item.tries]
            item.tries += 1
            item.phase = .retrying(Date().addingTimeInterval(wait))
            AuxLog.info("Download of \(item.title) stopped (\(reason)); trying again in \(Int(wait))s")
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait + 0.05))
                self?.pump()
            }
        case .refused(let reason):
            fail(item, reason)
        }
        pump()
    }

    private func fail(_ item: DownloadItem, _ reason: String) {
        item.phase = .failed(reason)
        ActivityKeeper.shared.downloadEnded(item.key, saved: false)
        AuxLog.error("Download failed for \(item.title): \(reason)")
        UndoCenter.shared.notify("Couldn't download \(item.title). It's in Downloaded, where you can try again.")
        remember()
    }

    private func drop(_ key: String) {
        items[key] = nil
        order.removeAll { $0 == key }
        remember()
    }

    private func remember() {
        let pending = order.filter { items[$0]?.isFailed == false }
        if pending.isEmpty { defaults.removeObject(forKey: Self.pendingKey) } else { defaults.set(pending, forKey: Self.pendingKey) }
    }

    /// Asks iOS for the short extra time it gives apps to finish up after you leave them.
    private func keepAwake() {
        if tasks.isEmpty {
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
                background = .invalid
            }
        } else if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    UIApplication.shared.endBackgroundTask(self.background)
                    self.background = .invalid
                }
            }
        }
    }

    // MARK: Files

    func remove(_ episode: Episode) {
        if let url = episode.localURL { try? FileManager.default.removeItem(at: url) }
        episode.localFileName = nil
    }

    func removeAll() {
        cancelled.formUnion(order)
        for key in order { tasks[key]?.cancel() }
        tasks = [:]
        items = [:]
        order = []
        remember()
        let downloaded = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.localFileName != nil }))) ?? []
        for episode in downloaded {
            episode.localFileName = nil
            episode.skipAutoDownload = true
        }
        try? FileManager.default.removeItem(at: DownloadPaths.directory)
        try? context.save()
    }

    /// Deletes files no episode points to, left behind when Aux closed mid-download.
    func sweepOrphans() {
        let known = Set(((try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.localFileName != nil }))) ?? [])
            .compactMap(\.localFileName))
        Task.detached(priority: .background) {
            let files = (try? FileManager.default.contentsOfDirectory(at: DownloadPaths.directory,
                                                                      includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where !known.contains(file.lastPathComponent) {
                let age = -((try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now).timeIntervalSinceNow
                if age > 3600 { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    var bytesOnDisk: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: DownloadPaths.directory,
                                                                  includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}

/// What URLSession needs to pick a stopped download back up, kept until it's used.
enum ResumeFiles {
    private static func url(_ key: String) -> URL {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Resume", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(TranscriptStore.fileURL(key).deletingPathExtension().lastPathComponent)
    }

    static func save(_ data: Data, key: String) { try? data.write(to: url(key), options: .atomic) }
    static func load(_ key: String) -> Data? { try? Data(contentsOf: url(key)) }
    static func delete(_ key: String) { try? FileManager.default.removeItem(at: url(key)) }
}

/// URLSession's side of downloads, off the main thread.
final class DownloadRelay: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Outcome: Sendable {
        case saved(String)
        /// Worth another try, from where it stopped if there's resume data.
        case dropped(String, resume: Data?)
        /// The server said no; trying again won't help.
        case refused(String)
    }

    private struct Entry {
        var key: String
        var destination: URL
        var shown = 0.0
        var outcome: Outcome?
    }

    var onProgress: (@Sendable (String, Double) -> Void)?
    var onFinish: (@Sendable (String, Outcome) -> Void)?
    var onAllDone: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]

    /// Which episode a task is for and the file it's going to, from its label.
    static func parts(_ task: URLSessionTask) -> (key: String, name: String)? {
        guard let label = task.taskDescription, let split = label.lastIndex(of: "\n") else { return nil }
        return (String(label[..<split]), String(label[label.index(after: split)...]))
    }

    /// Call with the lock held. Tasks from an earlier launch are recognized by their label.
    private func know(_ task: URLSessionTask) {
        guard entries[task.taskIdentifier] == nil, let (key, name) = Self.parts(task) else { return }
        entries[task.taskIdentifier] = Entry(key: key, destination: DownloadPaths.directory.appendingPathComponent(name))
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { onAllDone?() }

    func add(_ task: URLSessionTask, key: String, destination: URL) {
        lock.lock()
        entries[task.taskIdentifier] = Entry(key: key, destination: destination)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 1)
        lock.lock()
        know(downloadTask)
        // Progress arrives many times a second. Only pass on steps big enough to see.
        guard var entry = entries[downloadTask.taskIdentifier], abs(fraction - entry.shown) >= 0.02 || fraction >= 1 else {
            lock.unlock()
            return
        }
        entry.shown = fraction
        entries[downloadTask.taskIdentifier] = entry
        lock.unlock()
        onProgress?(entry.key, fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock()
        know(downloadTask)
        let destination = entries[downloadTask.taskIdentifier]?.destination
        lock.unlock()
        guard let destination else { return }
        // The temporary file disappears when this returns, so move it here.
        let outcome: Outcome
        let http = downloadTask.response as? HTTPURLResponse
        let code = http?.statusCode ?? 200
        if code == 429 || code >= 500 {
            outcome = .dropped("server error \(code)", resume: nil)
        } else if !(200..<300).contains(code) {
            outcome = .refused(code == 404 || code == 410 ? "The episode isn't on the server any more" : "The server refused it (error \(code))")
        } else if (http?.mimeType ?? "").hasPrefix("text/") {
            outcome = .refused("The server sent a web page instead of audio")
        } else {
            do {
                _ = DownloadPaths.directory
                try FileManager.default.moveItem(at: location, to: destination)
                outcome = .saved(destination.lastPathComponent)
            } catch {
                outcome = .refused("Couldn't save it: \(error.localizedDescription)")
            }
        }
        lock.lock()
        entries[downloadTask.taskIdentifier]?.outcome = outcome
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        know(task)
        let entry = entries.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let entry else { return }
        if let outcome = entry.outcome {
            onFinish?(entry.key, outcome)
            return
        }
        let failure = error as NSError?
        if failure?.code == NSURLErrorCancelled { return }
        let resume = failure?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let full = failure?.domain == NSPOSIXErrorDomain && failure?.code == Int(ENOSPC)
        onFinish?(entry.key, full ? .refused("There isn't enough space on your iPhone")
                                  : .dropped(failure?.localizedDescription ?? "connection lost", resume: resume))
    }
}

// MARK: Rows

/// Downloads in progress, at the top of the Downloaded list.
struct DownloadQueueSection: View {
    @Environment(DownloadManager.self) private var downloads

    var body: some View {
        if !downloads.order.isEmpty {
            Section {
                ForEach(downloads.list) { item in
                    DownloadQueueRow(item: item)
                        .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18))
                        .listRowBackground(Color.clear)
                }
            } header: {
                Text("DOWNLOADING")
                    .font(.footnote.weight(.bold)).tracking(0.6).foregroundStyle(.secondary)
            }
        }
    }
}

private struct DownloadQueueRow: View {
    @Environment(DownloadManager.self) private var downloads
    let item: DownloadItem

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: item.artwork, cornerRadius: 8).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if item.phase == .running {
                    ProgressCapsule(value: item.fraction).foregroundStyle(Color.auxRed).frame(height: 4)
                }
                Text("\(item.show) · \(item.status)").font(.caption)
                    .foregroundStyle(item.isFailed ? Color.orange : .secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if item.isFailed {
                Button("Try Again", systemImage: "arrow.clockwise") { downloads.retry(item) }
                    .labelStyle(.iconOnly).foregroundStyle(Color.auxRed)
            }
            Button("Cancel", systemImage: "xmark.circle.fill") { downloads.cancel(key: item.key) }
                .labelStyle(.iconOnly).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .font(.title3)
    }
}
