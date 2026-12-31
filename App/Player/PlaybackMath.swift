import Foundation

/// Small sums behind playback, kept apart so they can be tested.
enum PlaybackMath {
    /// The last 20 seconds of anything longer than a minute.
    static func isNearEnd(_ position: Double, duration: Double) -> Bool {
        duration > 60 && position > duration - 20
    }

    /// Where the chapter being heard at `time` ends: the next chapter's start, or the end of the episode.
    static func chapterEnd(after time: Double, starts: [Double], duration: Double) -> Double? {
        guard !starts.isEmpty else { return nil }
        if let next = starts.sorted().first(where: { $0 > time + 0.5 }) { return next }
        return duration > 0 ? duration : nil
    }

    /// Reads "12-90,400-460".
    static func ranges(from text: String) -> [ClosedRange<Double>] {
        text.split(separator: ",").compactMap { part in
            let ends = part.split(separator: "-").compactMap { Double($0) }
            guard ends.count == 2, ends[0] <= ends[1] else { return nil }
            return ends[0]...ends[1]
        }
    }

    /// How much of the shorter stretch the two share, 0 to 1.
    static func overlap(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> Double {
        let shared = min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound)
        let shorter = max(min(a.upperBound - a.lowerBound, b.upperBound - b.lowerBound), 1)
        return max(shared, 0) / shorter
    }
}
