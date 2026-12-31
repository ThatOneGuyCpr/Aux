import Darwin
import Foundation
import SwiftUI
import UIKit

// MARK: Log

/// Aux's own log, kept on the phone. A sideloaded app gets no crash reports, so this is how problems get seen.
/// Writes happen on a private queue, so logging never slows the app down.
final class AuxLog: @unchecked Sendable {
    static let shared = AuxLog()

    enum Level: String, Sendable {
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    private let queue = DispatchQueue(label: "aux.log", qos: .utility)
    private let maxBytes = 1_000_000
    private var handle: FileHandle?
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var current: URL { directory.appendingPathComponent("aux.log") }
    static var previous: URL { directory.appendingPathComponent("aux.1.log") }
    static var crashMarker: URL { directory.appendingPathComponent("crash.txt") }

    private init() {}

    static func info(_ message: String) { shared.write(.info, message) }
    static func warning(_ message: String) { shared.write(.warning, message) }
    static func error(_ message: String) { shared.write(.error, message) }

    /// An error with where it happened: "Refresh failed for Bill Burr: The request timed out."
    static func error(_ what: String, _ error: Error) {
        shared.write(.error, "\(what): \(error.localizedDescription)")
    }

    func write(_ level: Level, _ message: String) {
        let date = Date()
        queue.async { [self] in
            let line = "\(formatter.string(from: date)) \(level.rawValue) \(message)\n"
            if handle == nil { open() }
            guard let handle, let data = line.data(using: .utf8) else { return }
            handle.write(data)
            if (try? handle.offset()) ?? 0 > UInt64(maxBytes) { rotate() }
        }
    }

    private func open() {
        let url = Self.current
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: Self.previous)
        try? FileManager.default.moveItem(at: Self.current, to: Self.previous)
        open()
    }

    /// Both log files, oldest first, as one string.
    func contents() async -> String {
        await withCheckedContinuation { continuation in
            queue.async {
                try? self.handle?.synchronize()
                let older = (try? String(contentsOf: Self.previous, encoding: .utf8)) ?? ""
                let newer = (try? String(contentsOf: Self.current, encoding: .utf8)) ?? ""
                continuation.resume(returning: older + newer)
            }
        }
    }

    func clear() async {
        await withCheckedContinuation { continuation in
            queue.async {
                try? self.handle?.close()
                self.handle = nil
                try? FileManager.default.removeItem(at: Self.current)
                try? FileManager.default.removeItem(at: Self.previous)
                continuation.resume()
            }
        }
    }
}

// MARK: Hangs

/// Notices when the main thread is stuck (a frozen screen or a stuttering tap) and writes down how long.
final class HangDetector: @unchecked Sendable {
    static let shared = HangDetector()
    static let enabledKey = "aux.logHangs"

    private let queue = DispatchQueue(label: "aux.hangs", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var waitingSince: CFAbsoluteTime?
    private var reported = false
    private var lastCheck = CFAbsoluteTimeGetCurrent()
    /// The last thing the person did, so a hang has some context.
    private var breadcrumb = "launch"
    private let threshold = 0.4

    func start() {
        guard timer == nil, UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.check() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func note(_ action: String) {
        queue.async { self.breadcrumb = action }
    }

    private func check() {
        let now = CFAbsoluteTimeGetCurrent()
        let gap = now - lastCheck
        lastCheck = now
        // iOS had the whole app asleep. That isn't a hang.
        if gap > 1 {
            waitingSince = nil
            reported = false
        }
        if let since = waitingSince {
            let stuck = now - since
            if stuck > 5, !reported {
                reported = true
                AuxLog.error("Main thread stuck for over 5s after \"\(breadcrumb)\"")
            }
            return
        }
        waitingSince = now
        DispatchQueue.main.async { [weak self] in
            let answered = CFAbsoluteTimeGetCurrent()
            self?.queue.async {
                guard let self, let since = self.waitingSince else { return }
                guard CFAbsoluteTimeGetCurrent() - self.lastCheck < 1 else {
                    self.waitingSince = nil
                    return
                }
                let stuck = answered - since
                if stuck > self.threshold, !self.reported {
                    AuxLog.warning(String(format: "Hang %.2fs after \"%@\"", stuck, self.breadcrumb))
                }
                self.waitingSince = nil
                self.reported = false
            }
        }
    }
}

// MARK: Crashes

/// Writes a short note when Aux crashes, and turns it into a log entry on the next launch.
enum CrashCatcher {
    private static var markerFD: Int32 = -1
    private static let signals: [Int32] = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE]

    static func install() {
        report()
        // Append: the reason an exception gave is written first, and the signal that follows must not write over it.
        markerFD = Darwin.open(AuxLog.crashMarker.path, O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0o644)
        if markerFD >= 0 { ftruncate(markerFD, 0) }
        for sig in signals {
            signal(sig) { number in
                // Only async-signal-safe calls here.
                let fd = CrashCatcher.markerFD
                if fd >= 0 {
                    var text = "Crashed with signal \(number)\n"
                    _ = text.withUTF8 { write(fd, $0.baseAddress, $0.count) }
                    var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
                    let count = backtrace(&frames, 64)
                    backtrace_symbols_fd(&frames, count, fd)
                }
                signal(number, SIG_DFL)
                raise(number)
            }
        }
        NSSetUncaughtExceptionHandler { exception in
            let text = "Uncaught exception \(exception.name.rawValue): \(exception.reason ?? "")\n"
                + exception.callStackSymbols.prefix(30).joined(separator: "\n")
            try? text.write(to: AuxLog.crashMarker, atomically: false, encoding: .utf8)
        }
    }

    /// Moves last session's crash note, if any, into the log.
    private static func report() {
        guard let text = try? String(contentsOf: AuxLog.crashMarker, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let lines = text.split(separator: "\n").prefix(40).joined(separator: "\n    ")
        AuxLog.error("Aux crashed last time:\n    \(lines)")
        try? FileManager.default.removeItem(at: AuxLog.crashMarker)
        UserDefaults.standard.set(true, forKey: "aux.crashedLastTime")
    }

    static var crashedLastTime: Bool {
        get { UserDefaults.standard.bool(forKey: "aux.crashedLastTime") }
        set { UserDefaults.standard.set(newValue, forKey: "aux.crashedLastTime") }
    }
}

// MARK: Startup

enum Diagnostics {
    @MainActor
    static func start(libraryCounts: () -> String) {
        CrashCatcher.install()
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var system = utsname()
        uname(&system)
        let model = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        AuxLog.info("Launch: Aux \(version) (\(build)), iOS \(UIDevice.current.systemVersion), \(model). \(libraryCounts())")
        HangDetector.shared.start()
    }

    /// Everything someone would want in a bug report, then the log.
    @MainActor
    static func report() async -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let free = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        let header = """
        Aux \(version) · iOS \(UIDevice.current.systemVersion) · \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free
        Report made \(Date().formatted(date: .abbreviated, time: .standard))

        """
        return header + (await AuxLog.shared.contents())
    }
}

// MARK: Screen

struct DiagnosticsView: View {
    @AppStorage(HangDetector.enabledKey) private var logHangs = true
    @State private var lines: [String] = []
    @State private var problemsOnly = true
    @State private var report = ""
    @State private var confirmClear = false

    private var shown: [String] {
        let list = problemsOnly ? lines.filter { $0.contains(" WARN ") || $0.contains(" ERROR ") || $0.hasPrefix("    ") } : lines
        return Array(list.suffix(400).reversed())
    }

    var body: some View {
        List {
            Section {
                if !report.isEmpty {
                    ShareLink(item: report, subject: Text("Aux diagnostics"), message: Text("Aux log")) {
                        Label("Share Log", systemImage: "square.and.arrow.up")
                    }
                }
                Toggle("Record Hangs", isOn: $logHangs)
                    .onChange(of: logHangs) { _, on in on ? HangDetector.shared.start() : HangDetector.shared.stop() }
            } footer: {
                Text("Aux notes errors, failed downloads and streams, playback stalls, pauses where the screen froze, and crashes. It stays on your phone until you share it.")
            }

            Section {
                Picker("Show", selection: $problemsOnly) {
                    Text("Problems").tag(true)
                    Text("Everything").tag(false)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                if shown.isEmpty {
                    Text(problemsOnly ? "No problems logged." : "The log is empty.").foregroundStyle(.secondary)
                }
                ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(line.contains(" ERROR ") ? Color.red : line.contains(" WARN ") ? Color.orange : .primary)
                        .textSelection(.enabled)
                }
            }

            Section {
                Button("Clear Log", role: .destructive) { confirmClear = true }
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog("Clear the log?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) {
                Task {
                    await AuxLog.shared.clear()
                    await load()
                }
            }
        }
    }

    private func load() async {
        let text = await AuxLog.shared.contents()
        lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        report = await Diagnostics.report()
        CrashCatcher.crashedLastTime = false
    }
}
