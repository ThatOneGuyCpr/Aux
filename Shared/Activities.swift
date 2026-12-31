import ActivityKit
import Foundation

/// "Saving for the road": a batch of downloads.
struct DownloadsActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var done: Int
        var total: Int
        var bytesDone: Int64
        var bytesTotal: Int64
        /// About when everything will be here, once there's a speed to go by.
        var ends: Date?
        /// Pictures of the saved ones, by name in the shared artwork folder.
        var saved: [String]
        var waitingForWiFi = false
        var failed = 0

        var fraction: Double { bytesTotal > 0 ? min(Double(bytesDone) / Double(bytesTotal), 1) : 0 }
        var finished: Bool { done + failed >= total }

        var headline: String {
            if finished { return failed > 0 ? "\(done) saved, \(failed) failed" : "Ready for the road" }
            return waitingForWiFi ? "Waiting for Wi-Fi" : "Saving for the road"
        }
        var sizes: String {
            let format = ByteCountFormatter()
            format.countStyle = .file
            format.allowedUnits = bytesTotal > 1_000_000_000 ? .useGB : .useMB
            let total = format.string(fromByteCount: bytesTotal)
            format.includesUnit = false
            return finished ? total : "\(format.string(fromByteCount: bytesDone)) of \(total)"
        }
    }

    var startedAt: Date
}

struct SleepActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// When playback stops. Nothing while paused, when the end of a chapter doesn't get any closer.
        var ends: Date?
        /// "Stops at the end of Chapter 7", or "Sleep timer".
        var headline: String
        var art: String?
    }

    var startedAt: Date
}
