// AirDrums: synthesize once, then overlap independent voices without file I/O.
import AVFoundation

final class Sound {
    private let engine = AVAudioEngine()
    private var nodes: [AVAudioPlayerNode] = []
    private var buffers: [AVAudioPCMBuffer] = []
    private var cursor = 0
    private let session = AVAudioSession.sharedInstance()
    var route: String { session.currentRoute.outputs.first?.portName ?? "—" }
    var io: Double { session.ioBufferDuration }
    var outputLatency: Double { session.outputLatency }
    func start() throws {
        try session.setCategory(.playback, mode:.default, options:[.mixWithOthers])
        do {
            try session.setPreferredIOBufferDuration(Tune.buffer)
        } catch {
            try session.setPreferredIOBufferDuration(Tune.fallbackBuffer)
        }
        try session.setActive(true)
        if nodes.isEmpty {
            let format = AVAudioFormat(standardFormatWithSampleRate:Tune.sampleRate,channels:1)!
            buffers = Drum.allCases.map { make($0,format) }
            for _ in 0..<Tune.voices {
                let node = AVAudioPlayerNode()
                engine.attach(node)
                engine.connect(node,to:engine.mainMixerNode,format:format)
                nodes.append(node)
            }
        }
        engine.prepare()
        try engine.start()
        nodes.forEach { $0.play() }
    }
    func stop() {
        nodes.forEach { $0.stop() }; engine.stop()
        try? session.setActive(false,options:.notifyOthersOnDeactivation)
    }
    func play(_ hits: [(Int,Drum)]) -> AVAudioTime? {
        guard !hits.isEmpty, engine.isRunning else { return nil }
        let lead = AVAudioTime.hostTime(forSeconds:Tune.audioLead(io))
        let at = AVAudioTime(hostTime:mach_absolute_time()+lead)
        for (_,drum) in hits {
            nodes[cursor].scheduleBuffer(buffers[drum.rawValue],at:at,options:[],completionHandler:nil)
            cursor = (cursor+1)%nodes.count
        }
        return at
    }
    private func make(_ drum: Drum,_ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let n = AVAudioFrameCount(Tune.sampleRate * [0.35,0.17,0.48][drum.rawValue])
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:n)!
        buffer.frameLength = n
        let data = buffer.floatChannelData![0]
        var last = 0.0
        for i in 0..<Int(n) {
            let t = Double(i)/Tune.sampleRate, noise = Double.random(in:-1...1)
            let high = (noise-last)*0.5
            let tone: Double
            switch drum {
            case .kick:
                let phase = 2*Double.pi*(76*t+3.4*(1-exp(-48*t)))
                tone = 0.51*sin(phase)*exp(-12*t)+0.13*noise*exp(-300*t)
            case .snare:
                tone = 0.29*sin(2*Double.pi*192*t)*exp(-26*t)+0.35*noise*exp(-18*t)
            case .hat:
                tone = (0.29*high+0.055*sin(2*Double.pi*6317*t))*exp(-39*t)
            }
            data[i] = Float(tone*min(1,Double(Int(n)-i)/120))
            last = noise
        }
        return buffer
    }
}
