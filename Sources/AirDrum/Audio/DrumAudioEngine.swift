import AVFoundation

/// Fixed-volume polyphonic drum sample player.
///
/// Looks for a real sample at "Resources/Sounds/<padId>.wav" in the app
/// bundle first; if none is bundled yet, synthesizes a short placeholder
/// tone so M2 is fully playable before real drum samples are supplied.
/// Drop a "<padId>.wav" into Resources/Sounds (added to the Xcode target)
/// to override any pad with a real sample — no code changes needed.
final class DrumAudioEngine {
    private let engine = AVAudioEngine()
    private var voices: [AVAudioPlayerNode] = []
    private var nextVoiceIndex = 0
    private var buffers: [DrumPad: AVAudioPCMBuffer] = [:]

    private let voiceCount = 6
    private let sampleRate: Double = 44100
    private lazy var voiceFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

    init() {
        let mixer = engine.mainMixerNode
        // Connect every voice with the SAME explicit format we actually
        // schedule buffers in (mono, `sampleRate`). Passing `format: nil`
        // defers to the mixer's own format (commonly stereo, and on a
        // real device not always `sampleRate`); scheduling a buffer whose
        // format doesn't match a player node's connection format throws
        // an NSException ("required condition is false") that crashes
        // the app the first time `play(pad:)` runs — this was reliably
        // reproducible on-device even though it can slip by silently in
        // the simulator.
        for _ in 0..<voiceCount {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: mixer, format: voiceFormat)
            voices.append(node)
        }
        do {
            try engine.start()
        } catch {
            print("AirDrum: failed to start audio engine: \(error)")
        }
        for pad in DrumPad.allCases {
            buffers[pad] = loadOrSynthesizeBuffer(for: pad)
        }
    }

    func play(pad: DrumPad) {
        guard let buffer = buffers[pad] else { return }
        let voice = voices[nextVoiceIndex]
        nextVoiceIndex = (nextVoiceIndex + 1) % voices.count
        voice.stop()
        voice.scheduleBuffer(buffer, at: nil, options: .interrupts)
        voice.play()
    }

    private func loadOrSynthesizeBuffer(for pad: DrumPad) -> AVAudioPCMBuffer? {
        if let url = Bundle.main.url(forResource: pad.rawValue, withExtension: "wav", subdirectory: "Sounds"),
           let file = try? AVAudioFile(forReading: url),
           let rawBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
           (try? file.read(into: rawBuffer)) != nil {
            // A real .wav sample can be any sample rate/channel count
            // (development_plan.md §7 allows 44.1kHz or 48kHz). Convert
            // it to `voiceFormat` so it always matches what the player
            // nodes are connected with, regardless of the source file.
            return convert(rawBuffer, to: voiceFormat) ?? rawBuffer
        }
        return synthesizePlaceholder(for: pad)
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to targetFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard buffer.format != targetFormat else { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: targetFormat) else { return nil }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else { return nil }

        var error: NSError?
        converter.convert(to: output, error: &error) { _, outStatus in
            outStatus.pointee = .haveData
            return buffer
        }
        guard error == nil else { return nil }
        return output
    }

    private func synthesizePlaceholder(for pad: DrumPad) -> AVAudioPCMBuffer? {
        let duration: Double
        let frequency: Double
        let noisy: Bool

        switch pad {
        case .kick:
            duration = 0.35; frequency = 90; noisy = false
        case .snare:
            duration = 0.2; frequency = 220; noisy = true
        case .hihatOpen:
            duration = 0.3; frequency = 6000; noisy = true
        case .hihatClosed, .hihatPedal:
            duration = 0.08; frequency = 6000; noisy = true
        case .tomHigh:
            duration = 0.25; frequency = 180; noisy = false
        case .tomLow:
            duration = 0.3; frequency = 130; noisy = false
        case .tomFloor:
            duration = 0.35; frequency = 100; noisy = false
        case .crashLeft, .crashRight:
            duration = 1.2; frequency = 4000; noisy = true
        case .ride:
            duration = 0.8; frequency = 3000; noisy = true
        }

        let frameCount = AVAudioFrameCount(duration * sampleRate)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
            return nil
        }
        buffer.frameLength = frameCount
        guard let channelData = buffer.floatChannelData?[0] else { return nil }

        var rngState: UInt32 = UInt32(frequency) &+ 12345
        func nextRandom() -> Float {
            rngState = rngState &* 1664525 &+ 1013904223
            return Float(rngState >> 8) / Float(UInt32.max >> 8) * 2 - 1
        }

        for frame in 0..<Int(frameCount) {
            let t = Double(frame) / sampleRate
            let envelope = Float(exp(-t * 8.0))
            let tone = Float(sin(2 * Double.pi * frequency * t))
            let sample: Float = noisy ? (0.5 * tone + 0.5 * nextRandom()) : tone
            channelData[frame] = sample * envelope * 0.6
        }
        return buffer
    }
}
