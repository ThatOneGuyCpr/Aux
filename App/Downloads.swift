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

    init(context: ModelContext) {
        self.context = context
    }

    func isDownloading(_ episode: Episode) -> Bool {
        progress[episode.key] != nil
    }

    func download(_ episode: Episode) {
        guard episode.localFileName == nil, tasks[episode.key] == nil,
              let remote = URL(string: episode.audioURL) else { return }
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
        observations[key] = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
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
            if !wasCancelled { lastError = error }
            return
        }
        guard let fileName else { return }
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        if let episode = try? context.fetch(descriptor).first {
            episode.localFileName = fileName
            try? context.save()
        }
    }

    private func clear(_ key: String) {
        tasks[key] = nil
        observations[key] = nil
        progress[key] = nil
    }
}

// MARK: OPML

enum OPML {
    static func export(_ podcasts: [Podcast]) -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let outlines = podcasts.map {
            "    <outline type=\"rss\" text=\"\(escape($0.title))\" title=\"\(escape($0.title))\" xmlUrl=\"\(escape($0.feedURL))\"/>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head>
            <title>Aux subscriptions</title>
            <dateCreated>\(Date().formatted(.iso8601))</dateCreated>
          </head>
          <body>
        \(outlines.joined(separator: "\n"))
          </body>
        </opml>
        """
    }

    static func exportFile(_ podcasts: [Podcast]) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Aux Subscriptions.opml")
        do {
            try export(podcasts).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    static func feedURLs(in data: Data) -> [String] {
        let reader = OutlineReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.parse()
        return reader.urls
    }

    private final class OutlineReader: NSObject, XMLParserDelegate {
        var urls: [String] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            guard name.lowercased() == "outline" else { return }
            if let url = attributes["xmlUrl"] ?? attributes["xmlurl"] ?? attributes["url"], !url.isEmpty, !urls.contains(url) {
                urls.append(url)
            }
        }
    }
}
