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
    var rateButton: String?
    var expanded = false, canChangeKit = false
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
    private var standardFormat: AVCaptureDevice.Format?, fastFormat: AVCaptureDevice.Format?
    private var fast = false, rateError = false, formatChanged = -1.0
    private var restoreStandard = false
    private var requestedFPS: Int32 { fast ? Tune.fastFPS : (standardFormat == nil ? 0 : Tune.standardFPS) }
    private func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    private func show(_ d: Display) { DispatchQueue.main.async { self.view = d } }
    func start() {
        AVCaptureDevice.requestAccess(for:.video) { ok in
            self.queue.async {
                guard !self.active else { return }
                guard ok else { self.show(Display(title:"カメラを許可",detail:"設定 → AirDrums",failed:true)); return }
                do {
                    if self.camera.inputs.isEmpty { try self.configure() }
                    else if self.restoreStandard { try self.switchRate() }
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
                self.restoreStandard = self.fast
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
        func format(_ width: Int32, _ height: Int32, _ fps: Int32) -> AVCaptureDevice.Format? {
            device.formats.first { f in
                let size = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                return size.width == width && size.height == height &&
                    f.videoSupportedFrameRateRanges.contains {
                        $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps)
                    }
            }
        }
        standardFormat = format(1280,720,Tune.standardFPS)
        fastFormat = format(1280,720,Tune.fastFPS) ?? format(1920,1080,Tune.fastFPS)
        if let standardFormat {
            try setFormat(standardFormat,on:device,fps:Tune.standardFPS)
        } else { camera.sessionPreset = .hd1280x720 }
    }
    private func setFormat(_ format: AVCaptureDevice.Format, on device: AVCaptureDevice, fps: Int32) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        device.activeFormat = format
        if #available(iOS 18.0,*), device.isAutoVideoFrameRateEnabled {
            device.isAutoVideoFrameRateEnabled = false
        }
        let duration = CMTime(value:1,timescale:fps)
        device.activeVideoMinFrameDuration = duration; device.activeVideoMaxFrameDuration = duration
    }
    private func switchRate() throws {
        guard let input = camera.inputs.first as? AVCaptureDeviceInput,
              let format = fast ? standardFormat : fastFormat else { throw CocoaError(.featureUnsupported) }
        camera.beginConfiguration()
        do {
            defer { camera.commitConfiguration() }
            try setFormat(format,on:input.device,fps:fast ? Tune.standardFPS : Tune.fastFPS)
        }
        fast.toggle()
        rateError = false; restoreStandard = false
        formatChanged = now(); epoch = formatChanged; lastFrame = formatChanged
        frames = 0; analyzed = 0; rates = ""; lastPose = 0
        kit = Kit(expanded:kit.expanded)
    }
    private func waitForSeat() {
        gate = Gate(); ready = false; tracker = Tracker(); pose = Pose(time:-1)
        kit.reset(false); flash = []; lastUI = 0
    }
    enum Action { case back, retry, all, clear, save, rate, changeKit }
    func action(_ a: Action) {
        queue.async {
            switch a {
            case .back: self.kit.reset(true)
            case .retry: self.kit.reset(self.kit.playing)
            case .all: self.kit = Kit(expanded:self.kit.expanded)
            case .changeKit:
                guard self.active, self.kit.index == 0, self.kit.samples.isEmpty else { return }
                self.kit = Kit(expanded:!self.kit.expanded)
            case .rate:
                guard self.active, self.kit.index == 0, self.kit.samples.isEmpty else { return }
                do { try self.switchRate() }
                catch { self.rateError = true; return }
            case .clear: self.lines.removeAll(keepingCapacity:true)
            case .save:
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("AirDrums-\(Int(Date().timeIntervalSince1970)).csv")
                let header = "pts,arrival,posePTS,poseStart,poseEnd,trackStart,trackEnd,decision,scheduled,io,drops,stage,hits,row,hand0,hand1,foot,pads,kickDelta,kickLift,kickDrop,poseHands,shifts,kickSupport,audioTarget,outputLatency,requestedFPS,frameHeight,pedalWait,expanded,leftFoot,hatDelta,hatSupport,hatWait,hatOpen,toePhase,toeMatch\n"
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
        guard t >= formatChanged else { return }
        frames += 1
        if !busy && t-lastPose >= Tune.posePeriod {
            busy = true; lastPose = t
            vision.async {
                let start = self.now()
                let result = Pose.detect(image,t)
                let end = self.now()
                self.queue.async {
                    self.busy = false
                    guard t >= self.formatChanged else { return }
                    // Keep tracking from the last valid anchors during a brief occlusion.
                    // The original pose timestamp still expires at Tune.poseLife.
                    if self.ready && result.points.isEmpty && t-self.pose.time < Tune.poseLife { return }
                    self.pose = result; self.poseStart = start; self.poseEnd = end
                }
            }
        }
        let fresh = t-pose.time < Tune.poseLife
        let seat = fresh ? pose.seat : nil
        let refresh = t-lastUI > Tune.uiPeriod
        var d = Display()
        d.expanded = kit.expanded
        if !ready {
            let n = gate.update(seat,t)
            d.title = seat == nil ? (fresh ? pose.message : "全身を映して") : "あと \(n) 秒"
            d.detail = seat == nil ? "頭から足先まで" : "そのまま静止"
            if kit.expanded && seat != nil { d.detail = "両足を床につけて静止" }
            d.points = fresh ? pose.points.map { Optional($0) } : []
            if n == 0 { ready = true; tracker = Tracker() }
        } else if !fresh || pose.points.isEmpty {
            d.title = "手足を見せて"; d.detail = "追跡を一時停止"
            tracker = Tracker(); kit.strokes = Array(repeating:Stroke(),count:3)
            kit.hatPedal = HatPedal()
        } else {
            let start = now()
            if kit.registeringToe && kit.toeCenter == nil { kit.toeCenter = pose.points[3] }
            let tracks = tracker.move(image,t,pose,fast:fast,expanded:kit.expanded && kit.index == 5,
                                      toeCenter:kit.toeCenter)
            let end = now()
            analyzed += 1
            let stage = kit.stage
            for i in 0..<2 {
                kit.strokes[i].translate(tracker.offsets[i],wrist:pose.points[i],exposure:pose.time,
                                         expanded:kit.expanded && kit.playing)
            }
            let hits = kit.process(tracks,t,kickDelta:tracker.kickDelta,pedalWaiting:tracker.pedalWaiting,
                                   hatDelta:tracker.hatDelta,hatWaiting:tracker.hatWaiting,toeImage:tracker.toeImage)
            let decision = now()
            let target = sound.play(hits,hatOpen:kit.hatPedal.open)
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
                let pads = kit.visiblePads.map(xy).joined(separator:"|")
                let delta = tracker.kickDelta.map { String($0) } ?? ""
                let pedal = "\(delta),\(kit.kick.lift),\(kit.kick.drop)"
                let anchors = pose.points.prefix(2).map(xy).joined(separator:"|")
                let shifts = tracker.offsets.map(xy).joined(separator:"|")
                let audio = target.map { "\(AVAudioTime.seconds(forHostTime:$0.hostTime)),\(sound.outputLatency)" } ?? ","
                let capture = "\(requestedFPS),\(CVPixelBufferGetHeightOfPlane(image,0)),\(tracker.pedalWaiting ? 1 : 0)"
                let left = tracks[3].map(xy) ?? "missing"
                let travel = tracker.hatDelta.map { String($0) } ?? ""
                let phase = stage == 6 || (stage == 3 && kit.expanded) ? String(describing:kit.toe.phase) : ""
                let match = kit.toeMatch.map { $0 ? "1" : "0" } ?? ""
                let hats = "\(kit.expanded ? 1 : 0),\(left),\(travel),\(tracker.hatSupport),\(tracker.hatWaiting ? 1 : 0),\(kit.hatPedal.open ? 1 : 0),\(phase),\(match)"
                lines.append("\(t),\(arrival),\(pose.time),\(poseStart),\(poseEnd),\(start),\(end),\(decision),\(scheduled),\(sound.io),\(lost),\(stage),\(codes),\(lines.count+1),\(trace),\(pads),\(pedal),\(anchors),\(shifts),\(tracker.kickSupport),\(audio),\(capture),\(hats)")
            }
            d.points = tracks
            d.playing = kit.playing
            if kit.playing {
                d.title = "演奏中"
                if refresh {
                    let state = kit.hatPedal.open ? "HH 開" : "HH 閉"
                    d.detail = kit.expanded ? "\(state)   \(sound.route)" : sound.route
                    if kit.expanded && tracker.toeImage.isEmpty { d.detail = "左足を登録位置へ" }
                }
            } else if kit.registeringToe {
                switch kit.toe.phase {
                case .floor: d.title = "左足 閉 1/3"
                case .lift: d.title = "左足 開 2/3"
                case .lower: d.title = "左足 閉 3/3"
                case .ready: break
                }
                d.detail = kit.toe.hint.isEmpty ? kit.toe.instruction : kit.toe.hint
            } else {
                let i = kit.index
                d.title = "\(Drum.allCases[i].name) \(kit.samples.count)/\(Tune.targets[i])"
                d.detail = kit.error.isEmpty ? ["左右交互に叩く","左側を右手で刻む","右つま先を踏み下ろす",
                                                "左上の好きな位置で3打","右の好きな位置で3打"][i] : kit.error
            }
            if tracks.prefix(kit.expanded ? 4 : 3).contains(where:{ $0 == nil }) { d.detail = "手足の位置を確認" }
        }
        if arrival-epoch >= 1 {
            let span = arrival-epoch
            rates = "映像 \(Int(Double(frames)/span))  追跡 \(Int(Double(analyzed)/span)) fps  欠落 \(lost)"
            frames = 0; analyzed = 0; epoch = arrival
        }
        if refresh {
            lastUI = t; d.stats = "\(rates)  #\(lines.count)"; d.counts = kit.counts; d.pads = kit.visiblePads
            if fast { d.stats = "120設定  " + d.stats }
            if kit.index == 0 && kit.samples.isEmpty {
                d.canChangeKit = true
                if standardFormat != nil && fastFormat != nil {
                    d.rateButton = fast ? "60fpsに戻す" : "120fpsを試す"
                    if rateError { d.detail = "映像の切替に失敗" }
                } else { d.stats += "  120切替不可" }
            }
            d.flash = t-lastHit < 0.12 ? flash : []
            let display = d
            DispatchQueue.main.async { var next = display; next.log = self.view.log; self.view = next }
        }
    }
}
