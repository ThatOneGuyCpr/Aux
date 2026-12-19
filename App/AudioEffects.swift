import AVFoundation
import MediaToolbox
import os

/// Trim silence and volume boost run inside an audio tap on AVPlayer's own audio:
/// the tap boosts and evens out voices, and tells the player when a pause starts so
/// it can speed through it. That works for streams and downloads alike.
final class EffectsState: @unchecked Sendable {
    struct Values: Equatable {
        var boost = false
        /// 0 off, 1 mild, 2 medium, 3 maximum.
        var trimLevel = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: Values())

    var values: Values { lock.withLock { $0 } }

    func update(_ new: Values) { lock.withLock { $0 = new } }

    /// How long a pause has to last before trimming starts, per level.
    static let minimumPause: [Double] = [.infinity, 0.7, 0.45, 0.25]
    /// How fast pauses play, as a multiple of the chosen speed, per level.
    static let pauseSpeed: [Float] = [1, 2.0, 2.6, 3.2]
}

/// Lives on the audio thread. Never touched from anywhere else.
private final class TapContext {
    let state: EffectsState
    let onSilence: @Sendable (Bool) -> Void
    var sampleRate: Double = 44_100
    var usable = false
    var envelopes: [Float] = []
    var quiet: Double = 0
    var inSilence = false

    init(state: EffectsState, onSilence: @escaping @Sendable (Bool) -> Void) {
        self.state = state
        self.onSilence = onSilence
    }

    func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard usable, frames > 0 else { return }
        let settings = state.values
        if envelopes.count < buffers.count { envelopes = Array(repeating: 0, count: buffers.count) }

        var sumSquares: Float = 0
        var count = 0
        for (channel, buffer) in buffers.enumerated() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            for i in 0..<n { sumSquares += data[i] * data[i] }
            count += n
            if settings.boost { boost(data, count: n, channel: channel) }
        }

        // Pause detection runs on the original level, before any boost.
        let rms = count > 0 ? (sumSquares / Float(count)).squareRoot() : 0
        let length = Double(frames) / sampleRate
        let level = min(max(settings.trimLevel, 0), 3)
        if level > 0, rms < 0.012 {
            quiet += length
            if !inSilence, quiet >= EffectsState.minimumPause[level] {
                inSilence = true
                onSilence(true)
            }
        } else {
            quiet = 0
            if inSilence {
                inSilence = false
                onSilence(false)
            }
        }
    }

    /// A gentle compressor with make-up gain: quiet voices come up, loud ones are held back.
    private func boost(_ data: UnsafeMutablePointer<Float>, count: Int, channel: Int) {
        var envelope = envelopes[channel]
        let makeup: Float = 2.2
        let threshold: Float = 0.3
        let ratio: Float = 4
        for i in 0..<count {
            let x = data[i]
            let level = abs(x)
            envelope = level > envelope ? level + (envelope - level) * 0.6 : level + (envelope - level) * 0.9997
            let boosted = envelope * makeup
            var gain = makeup
            if boosted > threshold, envelope > 0 {
                gain = (threshold + (boosted - threshold) / ratio) / envelope
            }
            var y = x * gain
            // Soft limit so nothing clips.
            if y > 0.9 { y = 0.9 + (y - 0.9) / (1 + (y - 0.9) * 10) }
            if y < -0.9 { y = -0.9 + (y + 0.9) / (1 - (y + 0.9) * 10) }
            data[i] = y
        }
        envelopes[channel] = envelope
    }
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storage in
    storage.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let description = format.pointee
    context.sampleRate = description.mSampleRate > 0 ? description.mSampleRate : 44_100
    context.usable = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        && description.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        && description.mBitsPerChannel == 32
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { _ in }

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
    let context = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    context.process(UnsafeMutableAudioBufferListPointer(bufferList), frames: Int(framesOut.pointee))
}

enum AudioTap {
    /// Puts the effects tap on an item's audio. Returns false if the item has no tappable audio,
    /// as with some streaming formats; playback then carries on without effects.
    @MainActor
    @discardableResult
    static func attach(to item: AVPlayerItem, state: EffectsState, onSilence: @escaping @Sendable (Bool) -> Void) async -> Bool {
        guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first else { return false }
        let context = TapContext(state: state, onSilence: onSilence)
        let clientInfo = UnsafeMutableRawPointer(Unmanaged.passRetained(context).toOpaque())
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: clientInfo,
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: tapUnprepare,
            process: tapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<TapContext>.fromOpaque(clientInfo).release()
            return false
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
        return true
    }
}
