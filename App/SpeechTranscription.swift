import AVFoundation
import CoreMedia
import Foundation
import Speech

enum TranscriptionError: LocalizedError {
    case unreadable
    case unsupportedLanguage
    case notAllowed
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unreadable: "Couldn't read this episode's audio"
        case .unsupportedLanguage: "This language can't be transcribed on the phone"
        case .notAllowed: "Speech recognition is turned off for Aux in Settings"
        case .unavailable: "On-device transcription isn't available"
        }
    }
}

/// Speech to text on the phone. iOS 26's SpeechAnalyzer first, the older recognizer as a fallback.
enum SpeechTranscription {
    static func transcribe(file: URL, duration: Double,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        do {
            return try await modern(file: file, duration: duration, progress: progress)
        } catch let error as TranscriptionError where error == .unreadable {
            throw error
        } catch {
            return try await legacy(file: file, progress: progress)
        }
    }

    // MARK: SpeechAnalyzer

    private static func modern(file: URL, duration: Double,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        guard SpeechTranscriber.isAvailable else { throw TranscriptionError.unavailable }
        let wanted = Locale.current.language.languageCode == nil ? Locale(identifier: "en-US") : Locale.current
        var found = await SpeechTranscriber.supportedLocale(equivalentTo: wanted)
        if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = found else { throw TranscriptionError.unsupportedLanguage }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await install.downloadAndInstall()
        }

        let audio: AVAudioFile
        do {
            audio = try AVAudioFile(forReading: file)
        } catch {
            throw TranscriptionError.unreadable
        }
        let total = duration > 0 ? duration : Double(audio.length) / audio.processingFormat.sampleRate

        let collector = Task { () throws -> [TranscriptSegment] in
            var segments: [TranscriptSegment] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = result.range.start.seconds
                let end = CMTimeRangeGetEnd(result.range).seconds
                segments.append(TranscriptSegment(start: start.isFinite ? start : -1,
                                                  end: end.isFinite ? end : -1, text: text, speaker: nil))
                if total > 0, end.isFinite { progress(min(end / total, 0.99)) }
            }
            return segments
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            if let last = try await analyzer.analyzeSequence(from: audio) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                try? await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        return try await collector.value
    }

    // MARK: SFSpeechRecognizer, in one-minute pieces

    private static func legacy(file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        // Ask once. If asking ever took the app down (LiveContainer may lack the usage text), don't ask again.
        var status = SFSpeechRecognizer.authorizationStatus()
        let askedKey = "aux.speechAuthAsked"
        if status == .notDetermined {
            guard !UserDefaults.standard.bool(forKey: askedKey) else { throw TranscriptionError.notAllowed }
            UserDefaults.standard.set(true, forKey: askedKey)
            status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard status == .authorized else { throw TranscriptionError.notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable
        }

        let audio: AVAudioFile
        do {
            audio = try AVAudioFile(forReading: file)
        } catch {
            throw TranscriptionError.unreadable
        }
        let format = audio.processingFormat
        let sampleRate = format.sampleRate
        let chunkFrames = AVAudioFramePosition(sampleRate * 55)
        let totalFrames = audio.length
        var segments: [TranscriptSegment] = []
        var chunkStart: AVAudioFramePosition = 0

        while chunkStart < totalFrames {
            try Task.checkCancellation()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.addsPunctuation = true
            request.taskHint = .dictation

            audio.framePosition = chunkStart
            var remaining = min(chunkFrames, totalFrames - chunkStart)
            while remaining > 0 {
                let count = AVAudioFrameCount(min(remaining, 8192))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { break }
                try audio.read(into: buffer, frameCount: count)
                if buffer.frameLength == 0 { break }
                request.append(buffer)
                remaining -= AVAudioFramePosition(buffer.frameLength)
            }
            request.endAudio()

            let offset = Double(chunkStart) / sampleRate
            if let transcription = try? await recognize(request, with: recognizer) {
                segments.append(contentsOf: group(transcription, offset: offset))
            }
            chunkStart += chunkFrames
            progress(min(Double(chunkStart) / Double(totalFrames), 0.99))
        }
        return segments
    }

    private static func recognize(_ request: SFSpeechAudioBufferRecognitionRequest,
                                  with recognizer: SFSpeechRecognizer) async throws -> SFTranscription {
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func claim() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if done { return false }
                done = true
                return true
            }
        }
        let once = Once()
        return try await withCheckedThrowingContinuation { continuation in
            _ = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if once.claim() { continuation.resume(returning: result.bestTranscription) }
                } else if let error {
                    if once.claim() { continuation.resume(throwing: error) }
                }
            }
        }
    }

    /// Words with timings, grouped into sentence-sized segments.
    private static func group(_ transcription: SFTranscription, offset: Double) -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        var words: [String] = []
        var start: Double?
        var end = 0.0
        for piece in transcription.segments {
            if start == nil { start = piece.timestamp }
            words.append(piece.substring)
            end = piece.timestamp + piece.duration
            let sentenceEnd = piece.substring.hasSuffix(".") || piece.substring.hasSuffix("?") || piece.substring.hasSuffix("!")
            if sentenceEnd || end - (start ?? end) > 12 {
                result.append(TranscriptSegment(start: offset + (start ?? 0), end: offset + end,
                                                text: words.joined(separator: " "), speaker: nil))
                words = []
                start = nil
            }
        }
        if !words.isEmpty {
            result.append(TranscriptSegment(start: offset + (start ?? 0), end: offset + end,
                                            text: words.joined(separator: " "), speaker: nil))
        }
        return result
    }
}
