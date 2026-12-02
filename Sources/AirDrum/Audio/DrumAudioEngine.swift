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

    init() {
        let mixer = engine.mainMixerNode
        for _ in 0..<voiceCount {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: mixer, format: nil)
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
           let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) {
            try? file.read(into: buffer)
            return buffer
        }
        return synthesizePlaceholder(for: pad)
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
