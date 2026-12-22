import Foundation
import Observation
import SwiftData

/// Downloads run while Aux is open. LiveContainer apps can't use system
/// background downloads, so an interrupted download just starts over.
@MainActor
@Observable
final class DownloadManager {
    private(set) var progress: [String: Double] = [:]
    private(set) var lastError: String?

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var observations: [String: NSKeyValueObservation] = [:]

    /// The app's one download manager, for library upkeep after a refresh.
    static weak var current: DownloadManager?

    init(context: ModelContext) {
        self.context = context
        Self.current = self
    }

    func isDownloading(_ episode: Episode) -> Bool {
        progress[episode.key] != nil
    }

    func download(_ episode: Episode) {
        guard episode.localFileName == nil, tasks[episode.key] == nil,
              let remote = URL(string: episode.audioURL) else { return }
        episode.skipAutoDownload = false
        let key = episode.key
        let ext = remote.pathExtension.isEmpty || remote.pathExtension.count > 4 ? "mp3" : remote.pathExtension
        let fileName = String(UInt64(bitPattern: Int64(key.hashValue))) + "-\(Int(Date().timeIntervalSince1970))." + ext
        let destination = DownloadPaths.directory.appendingPathComponent(fileName)

        var request = URLRequest(url: remote)
        request.setValue(FeedFetcher.userAgent, forHTTPHeaderField: "User-Agent")
        let task = URLSession.shared.downloadTask(with: request) { [weak self] temp, response, error in
            // The temp file disappears when this returns, so move it here.
            var failure = error?.localizedDescription
            if failure == nil, let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failure = "Download failed (error \(http.statusCode))."
            }
            if failure == nil, let temp {
                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(at: temp, to: destination)
                } catch {
                    failure = error.localizedDescription
                }
            }
            Task { @MainActor in self?.finish(key: key, fileName: failure == nil ? fileName : nil, error: failure) }
        }
        // Progress arrives many times a second. Only pass on steps big enough to see.
        let shown = ProgressStep()
        observations[key] = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            guard shown.advance(to: fraction) else { return }
            Task { @MainActor in
                guard let self, self.tasks[key] != nil else { return }
                self.progress[key] = max(fraction, 0.02)
            }
        }
        tasks[key] = task
        progress[key] = 0.02
        task.resume()
    }

    func cancel(_ episode: Episode) {
        tasks[episode.key]?.cancel()
        clear(episode.key)
    }

    func remove(_ episode: Episode) {
        if let url = episode.localURL { try? FileManager.default.removeItem(at: url) }
        episode.localFileName = nil
    }

    func removeAll() {
        let downloaded = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.localFileName != nil }))) ?? []
        for episode in downloaded { episode.localFileName = nil }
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

    private func finish(key: String, fileName: String?, error: String?) {
        let wasCancelled = tasks[key] == nil
        clear(key)
        if let error {
            if !wasCancelled {
                lastError = error
                AuxLog.error("Download failed for \(key): \(error)")
                UndoCenter.shared.notify("A download failed: \(error)")
            }
            return
        }
        guard let fileName else { return }
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        if let episode = try? context.fetch(descriptor).first {
            episode.localFileName = fileName
            try? context.save()
            Transcriber.shared.scheduleAutomatic()
        }
    }

    private func clear(_ key: String) {
        tasks[key] = nil
        observations[key] = nil
        progress[key] = nil
    }
}

/// Lets through only every second percent or so, plus the finish.
private final class ProgressStep: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0.0

    func advance(to fraction: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard fraction - last >= 0.02 || fraction >= 1 else { return false }
        last = fraction
        return true
    }
}
