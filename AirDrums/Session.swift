// AirDrums: keep camera, gestures and commands serialized; run Vision off the hit path.
import SwiftUI
import AVFoundation

struct Display {
    var title = "準備中", detail = "", stats = ""
    var points: [Point?] = [], pads: [Point] = []
    var playing = false, failed = false
    var counts = [0,0,0]
    var flash: [Int] = []
    var log: URL?
}

final class Session: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var view = Display()
    let camera = AVCaptureSession()
    private let queue = DispatchQueue(label:"drums.capture",qos:.userInteractive)
    private let vision = DispatchQueue(label:"drums.pose",qos:.userInitiated)
    private var sound = Sound(), kit = Kit(), gate = Gate(), tracker = Tracker()
    private var pose = Pose(time:-1), busy = false, ready = false, active = false
    private var lastPose = 0.0, lastUI = 0.0, lastHit = 0.0, epoch = 0.0
    private var frames = 0, analyzed = 0, lost = 0, rates = "", flash: [Int] = []
    private var lines = [String](), poseStart = 0.0, poseEnd = 0.0
    private var started = 0.0, lastFrame = 0.0
    private func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    private func show(_ d: Display) { DispatchQueue.main.async { self.view = d } }
    func start() {
        AVCaptureDevice.requestAccess(for:.video) { ok in
            self.queue.async {
                guard !self.active else { return }
                guard ok else { self.show(Display(title:"カメラを許可",detail:"設定 → AirDrums",failed:true)); return }
                do {
                    if self.camera.inputs.isEmpty { try self.configure() }
                    try self.sound.start()
                    self.active = true; self.waitForSeat()
                    self.camera.startRunning()
                    self.started = self.now(); self.lastFrame = 0
                    self.watch()
                } catch {
                    self.show(Display(title:"起動できません",detail:error.localizedDescription,failed:true))
                }
            }
        }
    }
    private func watch() {
        let stamp = started
        queue.asyncAfter(deadline:.now()+3) {
            guard self.active, self.started == stamp else { return }
            if self.now()-self.lastFrame > 2 {
                self.halt()
                self.show(Display(title:"映像が停止",detail:"再起動してください",failed:true))
            } else { self.watch() }
        }
    }
    private func halt() {
        active = false; camera.stopRunning(); sound.stop()
    }
    func stop() { queue.async { self.halt() } }
    private func configure() throws {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera,for:.video,position:.front)
        else { throw CocoaError(.featureUnsupported) }
        let input = try AVCaptureDeviceInput(device:device)
        let output = AVCaptureVideoDataOutput()
        camera.beginConfiguration()
        defer { camera.commitConfiguration() }
        guard camera.canAddInput(input) else { throw CocoaError(.featureUnsupported) }
        camera.addInput(input)
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self,queue:queue)
        guard camera.canAddOutput(output) else { camera.removeInput(input); throw CocoaError(.featureUnsupported) }
        camera.addOutput(output)
        if let c = output.connection(with:.video) {
            c.videoOrientation = .portrait
            c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = false
        }
        let formats = device.formats.filter { f in
            let size = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return size.width == 1280 && size.height == 720 &&
                f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 60 && $0.maxFrameRate >= 60 }
        }
        if let format = formats.first {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value:1,timescale:60)
            device.activeVideoMinFrameDuration = duration; device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } else { camera.sessionPreset = .hd1280x720 }
    }
    private func waitForSeat() {
        gate = Gate(); ready = false; tracker = Tracker(); pose = Pose(time:-1)
        kit.reset(false); flash = []; lastUI = 0
    }
    enum Action { case back, retry, all, clear, save }
    func action(_ a: Action) {
        queue.async {
            switch a {
            case .back: self.kit.reset(true)
            case .retry: self.kit.reset(self.kit.playing)
            case .all: self.kit = Kit()
            case .clear: self.lines.removeAll(keepingCapacity:true)
            case .save:
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("AirDrums-\(Int(Date().timeIntervalSince1970)).csv")
                let header = "pts,arrival,posePTS,poseStart,poseEnd,trackStart,trackEnd,decision,scheduled,io,drops,stage,hits,row,hand0,hand1,foot,pads,kickDelta,kickLift,kickDrop,poseHands,shifts,kickSupport,audioTarget,outputLatency\n"
                let data = self.lines
                DispatchQueue.global().async {
                    do {
                        try (header+data.joined(separator:"\n")).write(to:url,atomically:true,encoding:.utf8)
                        DispatchQueue.main.async { self.view.log = url }
                    } catch { DispatchQueue.main.async { self.view.detail = "保存失敗" } }
                }
                return
            }
            self.waitForSeat()
        }
    }
    func captureOutput(_ output: AVCaptureOutput,didDrop sampleBuffer: CMSampleBuffer,from connection: AVCaptureConnection) {
        lost += 1
    }
    func captureOutput(_ output: AVCaptureOutput,didOutput sampleBuffer: CMSampleBuffer,from connection: AVCaptureConnection) {
        guard active, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let arrival = now()
        lastFrame = arrival
        let stamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let t = camera.synchronizationClock.map { CMSyncConvertTime(stamp,from:$0,to:CMClockGetHostTimeClock()).seconds } ?? stamp.seconds
        frames += 1
        if !busy && t-lastPose >= Tune.posePeriod {
            busy = true; lastPose = t
            vision.async {
                let start = self.now()
                let result = Pose.detect(image,t)
                let end = self.now()
                self.queue.async {
                    self.busy = false
                    // Keep tracking from the last valid anchors during a brief occlusion.
                    // The original pose timestamp still expires at Tune.poseLife.
                    if self.ready && result.points.isEmpty && t-self.pose.time < Tune.poseLife { return }
                    self.pose = result; self.poseStart = start; self.poseEnd = end
                }
            }
        }
        let fresh = t-pose.time < Tune.poseLife
        let seat = fresh ? pose.seat : nil
        var d = Display()
        if !ready {
            let n = gate.update(seat,t)
            d.title = seat == nil ? (fresh ? pose.message : "全身を映して") : "あと \(n) 秒"
            d.detail = seat == nil ? "頭から足先まで" : "そのまま静止"
            d.points = fresh ? pose.points.map { Optional($0) } : []
            if n == 0 { ready = true; tracker = Tracker() }
        } else if !fresh || pose.points.isEmpty {
            d.title = "手足を見せて"; d.detail = "追跡を一時停止"
            tracker = Tracker(); kit.strokes = Array(repeating:Stroke(),count:3)
        } else {
            let start = now()
            let tracks = tracker.move(image,t,pose)
            let end = now()
            analyzed += 1
            let stage = kit.index
            for i in 0..<2 {
                kit.strokes[i].translate(tracker.offsets[i],wrist:pose.points[i],exposure:pose.time)
            }
            let hits = kit.process(tracks,t,kickDelta:tracker.kickDelta)
            let decision = now()
            let target = sound.play(hits)
            let scheduled = target == nil ? "" : String(now())
            if !hits.isEmpty { lastHit = t; flash = hits.map { $0.1.rawValue } }
            let codes = hits.map { "\($0.0)-\($0.1.rawValue)" }.joined(separator:"|")
            if lines.count < 80000 {
                func xy(_ point: Point) -> String {
                    "\(Int(point.x*10000)):\(Int(point.y*10000))"
                }
                let trace = (0..<3).map { i -> String in
                    guard let p = tracks[i] else { return "missing" }
                    return "\(xy(p)):\(kit.selected[i]):\(kit.strokes[i].reason)"
                }.joined(separator:",")
                let pads = kit.pads.map(xy).joined(separator:"|")
                let delta = tracker.kickDelta.map { String($0) } ?? ""
                let pedal = "\(delta),\(kit.kick.lift),\(kit.kick.drop)"
                let anchors = pose.points.prefix(2).map(xy).joined(separator:"|")
                let shifts = tracker.offsets.map(xy).joined(separator:"|")
                let audio = target.map { "\(AVAudioTime.seconds(forHostTime:$0.hostTime)),\(sound.outputLatency)" } ?? ","
                lines.append("\(t),\(arrival),\(pose.time),\(poseStart),\(poseEnd),\(start),\(end),\(decision),\(scheduled),\(sound.io),\(lost),\(stage),\(codes),\(lines.count+1),\(trace),\(pads),\(pedal),\(anchors),\(shifts),\(tracker.kickSupport),\(audio)")
            }
            d.points = tracks
            d.playing = kit.playing
            if kit.playing {
                d.title = "演奏中"
                d.detail = sound.route
            } else {
                let i = kit.index
                d.title = "\(Drum.allCases[i].name) \(kit.samples.count)/\(Tune.targets[i])"
                d.detail = kit.error.isEmpty ? ["左右交互に叩く","左側を右手で刻む","右つま先を踏み下ろす"][i] : kit.error
            }
            if tracks.prefix(3).contains(where:{ $0 == nil }) { d.detail = "手足の位置を確認" }
        }
        if arrival-epoch >= 1 {
            let span = arrival-epoch
            rates = "映像 \(Int(Double(frames)/span))  追跡 \(Int(Double(analyzed)/span)) fps  欠落 \(lost)"
            frames = 0; analyzed = 0; epoch = arrival
        }
        if t-lastUI > Tune.uiPeriod {
            lastUI = t; d.stats = "\(rates)  #\(lines.count)"; d.counts = kit.counts; d.pads = kit.pads
            d.flash = t-lastHit < 0.12 ? flash : []
            let display = d
            DispatchQueue.main.async { var next = display; next.log = self.view.log; self.view = next }
        }
    }
}
