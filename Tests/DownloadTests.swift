import Network
import SwiftData
import XCTest
@testable import Aux

/// A tiny web server, so downloads can be interrupted on purpose.
final class TestServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.server")
    private let body = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    private var visits: [String: Int] = [:]
    private var running = 0
    private(set) var mostAtOnce = 0
    private(set) var ranges: [String] = []

    init() throws { listener = try NWListener(using: .tcp, on: .any) }

    var size: Int { body.count }

    func start() async -> UInt16 {
        await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state {
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.serve($0) }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, _, _ in
            let request = String(decoding: data ?? Data(), as: UTF8.self)
            let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            visits[path, default: 0] += 1
            let range = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("range:") }.map(String.init)
            if let range { ranges.append(range) }
            running += 1
            mostAtOnce = max(mostAtOnce, running)

            func send(_ head: String, _ data: Data, cut: Bool = false) {
                // Counted until just before the answer goes out, so a finished one never overlaps the next.
                queue.asyncAfter(deadline: .now() + 0.15) { [self] in
                    running -= 1
                    connection.send(content: Data(head.utf8) + data, completion: .contentProcessed { [self] _ in
                        queue.asyncAfter(deadline: .now() + 0.3) { cut ? connection.forceCancel() : connection.cancel() }
                    })
                }
            }
            let kind = "Content-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\nETag: \"abc\"\r\nLast-Modified: Thu, 03 Dec 2026 06:30:00 GMT\r\nConnection: close\r\n"
            if path.contains("missing") {
                send("HTTP/1.1 404 Not Found\r\nContent-Length: 2\r\nConnection: close\r\n\r\n", Data("no".utf8))
            } else if path.contains("page") {
                send("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 2\r\nConnection: close\r\n\r\n", Data("hi".utf8))
            } else if path.contains("busy"), visits[path] == 1 {
                send("HTTP/1.1 503 Busy\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Data())
            } else if path.contains("cut"), visits[path] == 1 {
                send("HTTP/1.1 200 OK\r\n\(kind)Content-Length: \(body.count)\r\n\r\n", body.prefix(300_000), cut: true)
            } else if let range, let from = Int(range.split(separator: "=").last?.split(separator: "-").first ?? "") {
                send("HTTP/1.1 206 Partial Content\r\n\(kind)Content-Range: bytes \(from)-\(body.count - 1)/\(body.count)\r\nContent-Length: \(body.count - from)\r\n\r\n",
                     body.suffix(from: from))
            } else {
                send("HTTP/1.1 200 OK\r\n\(kind)Content-Length: \(body.count)\r\n\r\n", body)
            }
        }
    }
}

@MainActor
final class DownloadTests: XCTestCase {
    private var server: TestServer!
    private var port: UInt16 = 0
    private var container: ModelContainer!
    private var defaults: UserDefaults!
    private var downloads: DownloadManager!

    override func setUp() async throws {
        server = try TestServer()
        port = await server.start()
        container = try makeContainer()
        defaults = UserDefaults(suiteName: "downloads-test")
        defaults.removePersistentDomain(forName: "downloads-test")
        DownloadManager.retryWaits = [0.2, 0.2]
        downloads = DownloadManager(context: container.mainContext, defaults: defaults)
    }

    override func tearDown() async throws {
        server.stop()
        for episode in try container.mainContext.fetch(FetchDescriptor<Episode>()) { downloads.remove(episode) }
        DownloadManager.retryWaits = [3, 10, 30, 60, 120]
    }

    private func episode(_ name: String) -> Episode {
        let episode = Episode(key: "dl#\(name)")
        container.mainContext.insert(episode)
        episode.title = name
        episode.audioURL = "http://127.0.0.1:\(port)/\(name).mp3"
        return episode
    }

    private func wait(_ seconds: Double = 20, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done() { try? await Task.sleep(for: .milliseconds(30)) }
    }

    private func bytes(_ episode: Episode) -> Int { Int(AdMatcher.fileSize(episode.localURL)) }

    func testAFewAtATime() async {
        let all = (0..<7).map { episode("plain\($0)") }
        for one in all { downloads.download(one) }
        XCTAssertEqual(downloads.order.count, 7)
        XCTAssertEqual(defaults.stringArray(forKey: DownloadManager.pendingKey)?.count, 7)
        await wait { all.allSatisfy(\.isDownloaded) }
        XCTAssertTrue(all.allSatisfy { bytes($0) == server.size })
        XCTAssertLessThanOrEqual(server.mostAtOnce, DownloadManager.atOnce)
        XCTAssertTrue(downloads.order.isEmpty)
        XCTAssertNil(defaults.object(forKey: DownloadManager.pendingKey))
    }

    func testBusyServerGetsAnotherTry() async {
        let one = episode("busy")
        downloads.download(one)
        await wait { one.isDownloaded }
        XCTAssertEqual(bytes(one), server.size)
    }

    func testDroppedConnectionPicksUpWhereItStopped() async {
        let one = episode("cut")
        downloads.download(one)
        await wait { one.isDownloaded }
        XCTAssertEqual(bytes(one), server.size)
        XCTAssertFalse(server.ranges.isEmpty, "The second try should ask only for the rest")
    }

    func testMissingEpisodeSaysSo() async {
        let one = episode("missing")
        downloads.download(one)
        await wait { downloads.item(one)?.isFailed == true }
        XCTAssertEqual(downloads.item(one)?.status, "The episode isn't on the server any more")
        XCTAssertFalse(downloads.isDownloading(one))
        XCTAssertNil(defaults.object(forKey: DownloadManager.pendingKey), "Failed ones don't start again by themselves")
    }

    func testWebPageIsNotAnEpisode() async {
        let one = episode("page")
        downloads.download(one)
        await wait { downloads.item(one)?.isFailed == true }
        XCTAssertNil(one.localFileName)
    }

    func testUnfinishedDownloadsStartAgain() async {
        let one = episode("later")
        defaults.set([one.key], forKey: DownloadManager.pendingKey)
        try? container.mainContext.save()
        // Picked up as an automatic download, so it only runs on Wi-Fi; the simulator counts as that.
        await downloads.resumePending()
        XCTAssertNotNil(downloads.item(one))
        downloads.cancel(one)
        XCTAssertNil(downloads.item(one))
        XCTAssertNil(defaults.object(forKey: DownloadManager.pendingKey))
    }
}
