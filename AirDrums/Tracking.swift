// AirDrums: Vision periodically anchors hand patches and a multi-column pedal tracker.
import AVFoundation
import Vision

struct Pose {
    var time: Double
    var seat: Point?
    var points: [Point] = []
    var message = "全身を映して"
    static func detect(_ image: CVPixelBuffer, _ time: Double) -> Pose {
        var result = Pose(time:time)
        let request = VNDetectHumanBodyPoseRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer:image, orientation:.up, options:[:])
        guard (try? handler.perform([request])) != nil,
              let body = request.results?.first, let joints = try? body.recognizedPoints(.all) else { return result }
        func read(_ key: VNHumanBodyPoseObservation.JointName) -> Point? {
            guard let j = joints[key], j.confidence >= Tune.confidence else { return nil }
            return Point(x:1-Double(j.x), y:1-Double(j.y))
        }
        guard let nose = read(.nose), nose.y > 0.055,
              let l = read(.leftShoulder), let r = read(.rightShoulder),
              let hip = read(.root) else { return result }
        result.message = "両手を見せて"
        guard let a = read(.leftWrist), let b = read(.rightWrist) else { return result }
        result.message = "両足を画面内へ"
        guard let ka = read(.leftKnee), let kb = read(.rightKnee),
              let fa = read(.leftAnkle), let fb = read(.rightAnkle) else { return result }
        let feet = [fa,fb].sorted { $0.x > $1.x }.map {
            Point(x:$0.x,y:$0.y+0.038)
        }
        let hands = [a,b].enumerated().map { i,w -> Point in
            guard let e = read(i == 0 ? .leftElbow : .rightElbow) else { return w }
            return Point(x:w.x+(w.x-e.x)*0.18,y:w.y+(w.y-e.y)*0.18)
        }
        result.points = hands + feet
        guard result.points.allSatisfy({ $0.x > 0.035 && $0.x < 0.965 && $0.y < 0.982 && $0.y > 0.02 }) else {
            result.message = "少し離れて"; return result
        }
        let torso = hip.y - (l.y+r.y)/2
        guard torso > 0.10, abs((ka.y+kb.y)/2-hip.y) < torso*0.8,
              min(fa.y,fb.y) > hip.y+0.08 else {
            result.message = "椅子に座って"; return result
        }
        result.seat = hip; result.message = ""
        return result
    }
}

// Sample across the instep and toe. Compare old and new at the SAME image
// coordinates, even when the latest ankle estimate moves the search area.
private struct FootColumns {
    // Fixed 21 x 61 grid around the left toe. Do not recenter it on a lift.
    static func toeImage(_ p: UnsafePointer<UInt8>, _ stride: Int, _ w: Int, _ h: Int,
                         _ center: Point) -> [Int] {
        let x = Int((1-center.x)*Double(w)), y = Int(center.y*Double(h))
        let dx = max(1,Int((Double(h)*0.004).rounded()))
        let dy = max(1,Int((Double(h)*0.002).rounded()))
        var result = [Int]()
        result.reserveCapacity(21*61)
        for row in -25...35 {
            let v = y+row*dy
            guard v > 0 && v+1 < h else { continue }
            for col in -10...10 {
                let u = x+col*dx
                if u > 0 && u+1 < w { result.append(luma(p,v*stride+u,stride)) }
            }
        }
        return result
    }
    static let halfCount = 7, minimumGain = 20, travelCost = 2
    static let above = 0.05, below = 0.07, search = 0.022
    static let spacing = 0.0055, sampleStep = 0.0026
    // Three adjacent pixels per row; smooth vertically to avoid one-pixel aliasing.
    private static func luma(_ p: UnsafePointer<UInt8>, _ k: Int, _ stride: Int) -> Int {
        func sum(_ i: Int) -> Int { Int(p[i-1])+Int(p[i])+Int(p[i+1]) }
        return (sum(k-stride)+2*sum(k)+sum(k+stride))/12
    }
    // Retain only sampled luma across a short interval, never another camera buffer.
    let time: Double
    private let first: Int, step: Int, end: Int, h: Int
    private var columns = [Int](), samples = [Int]()
    init(_ a: UnsafePointer<UInt8>, _ sa: Int, _ w: Int, _ h: Int, _ center: Point, at time: Double) {
        self.time = time; self.h = h
        let height = Double(h)
        let x = Int((1-center.x)*Double(w)), y = Int(center.y*height)
        step = max(1,Int((height*Self.sampleStep).rounded()))
        let pitch = max(1,Int((height*Self.spacing).rounded()))
        first = max(1,y-Int(Self.above*height)); end = min(h-1,y+Int(Self.below*height))
        guard end-first >= 12*step else { return }
        columns.reserveCapacity(2*Self.halfCount+1)
        samples.reserveCapacity((2*Self.halfCount+1)*((end-first+step-1)/step))
        for i in -Self.halfCount...Self.halfCount {
            let u = x+i*pitch
            guard u > 0 && u+1 < w else { continue }
            columns.append(u)
            for row in stride(from:first,to:end,by:step) {
                samples.append(Self.luma(a,row*sa+u,sa))
            }
        }
    }
    func measure(_ b: UnsafePointer<UInt8>, _ sb: Int) -> (Double,Int) {
        let height = Double(h)
        let limit = max(1,Int((Self.search*height).rounded()))
        var votes = [Int](), still = [Int]()
        var column = [Int](repeating:0,count:h)
        let count = (end-first+step-1)/step
        for (i,u) in columns.enumerated() {
            let base = i*count
            still.removeAll(keepingCapacity:true)
            for row in max(1,first-limit)..<min(h-1,end+limit) {
                let k = row*sb+u
                column[row] = Self.luma(b,k,sb)
            }
            for j in 0..<count {
                still.append(abs(samples[base+j]-column[first+j*step]))
            }
            if still.reduce(0,+) < Self.minimumGain { continue }
            var best = Self.minimumGain-1, shift = 0
            for d in -limit...limit where d != 0 {
                var gain = -abs(d)*Self.travelCost
                // Only compare overlapping rows so leaving the frame earns no credit.
                for j in 0..<count {
                    let row = first+j*step+d
                    if row > 0 && row < h-1 { gain += still[j]-abs(samples[base+j]-column[row]) }
                }
                if gain > best { best = gain; shift = d }
            }
            if shift != 0 { votes.append(shift) }
        }
        let result = PedalFlow.consensus(votes)
        return (result.pixels/height,result.votes)
    }
}

struct Tracker {
    var points = [Point?](repeating:nil,count:4)
    private var hands = [HandHistory(),HandHistory()]
    private(set) var offsets = [Point(x:0,y:0),Point(x:0,y:0)]
    // nil means re-acquisition or an intervening frame. Anchor shifts never count as travel.
    private(set) var kickDelta: Double?
    private(set) var kickSupport = 0
    private var pendingFoot: FootColumns?
    var pedalWaiting: Bool { pendingFoot != nil }
    private(set) var hatDelta: Double?
    private(set) var toeImage = [Int]()
    private(set) var hatSupport = 0
    private var pendingHat: FootColumns?
    var hatWaiting: Bool { pendingHat != nil }
    private var footCenters: [Point?] = [nil,nil]
    private var previous: CVPixelBuffer?
    private var timestamp = 0.0
    private var anchorTime = -1.0
    // The camera is upright and unmirrored. Screen coordinates are mirrored once.
    mutating func move(_ frame: CVPixelBuffer, _ t: Double, _ pose: Pose,
                       fast: Bool, expanded: Bool, toeCenter: Point?) -> [Point?] {
        toeImage = []
        let right = pendingFoot, left = pendingHat
        pendingFoot = nil; pendingHat = nil
        kickDelta = nil; kickSupport = 0; hatDelta = nil; hatSupport = 0
        offsets[0] = Point(x:0,y:0); offsets[1] = Point(x:0,y:0)
        defer { previous = frame; timestamp = t; anchorTime = pose.time }
        guard pose.points.count == 4, t-pose.time < Tune.poseLife else {
            points = Array(repeating:nil,count:4); return points
        }
        guard let old = previous, t-timestamp < Tune.maxGap,
              CVPixelBufferGetWidthOfPlane(old,0) == CVPixelBufferGetWidthOfPlane(frame,0),
              CVPixelBufferGetHeightOfPlane(old,0) == CVPixelBufferGetHeightOfPlane(frame,0) else {
            footCenters = [pose.points[2],pose.points[3]]
            points = pose.points.map { Optional($0) }; return points
        }
        CVPixelBufferLockBaseAddress(old,.readOnly)
        CVPixelBufferLockBaseAddress(frame,.readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(frame,.readOnly)
            CVPixelBufferUnlockBaseAddress(old,.readOnly)
        }
        let w = CVPixelBufferGetWidthOfPlane(frame,0), h = CVPixelBufferGetHeightOfPlane(frame,0)
        let sa = CVPixelBufferGetBytesPerRowOfPlane(old,0), sb = CVPixelBufferGetBytesPerRowOfPlane(frame,0)
        guard let a = CVPixelBufferGetBaseAddressOfPlane(old,0)?.assumingMemoryBound(to:UInt8.self),
              let b = CVPixelBufferGetBaseAddressOfPlane(frame,0)?.assumingMemoryBound(to:UInt8.self) else { return points }
        if let center = toeCenter, abs(center.x-pose.points[3].x) < 0.08,
           abs(center.y-pose.points[3].y) < 0.10 {
            toeImage = FootColumns.toeImage(b,sb,w,h,center)
        }
        for i in points.indices {
            let anchor = pose.points[i]
            if i == 2 || (expanded && i == 3) {
                let side = i-2
                guard var center = footCenters[side], center.distance(anchor) < 0.09,
                      let prior = points[i] else {
                    footCenters[side] = anchor; points[i] = anchor; continue
                }
                if pose.time != anchorTime {
                    center.x += (anchor.x-center.x)*0.25
                    center.y += (anchor.y-center.y)*0.25
                    footCenters[side] = center
                }
                let reference = i == 2 ? right : left
                let source = reference ?? FootColumns(a,sa,w,h,center,at:timestamp)
                switch PedalInterval.action(t-source.time,fast:fast) {
                case .reset: points[i] = center; continue
                case .wait:
                    if i == 2 { pendingFoot = source } else { pendingHat = source }
                    continue
                case .measure: break
                }
                let (dy,count) = source.measure(b,sb)
                if i == 2 { kickDelta = dy; kickSupport = count }
                else { hatDelta = dy; hatSupport = count }
                // The display follows the foot; its gradual recentering is never pedal input.
                let y = prior.y+dy+(center.y-prior.y)*0.04
                points[i] = Point(x:center.x,y:min(1,max(0,y)))
                continue
            }
            guard let p = points[i], i < 2 || p.distance(anchor) < 0.09 else {
                if i < 2 { hands[i] = HandHistory() }
                points[i] = pose.time == anchorTime ? nil : anchor; continue
            }
            let x = Int((1-p.x)*Double(w)), y = Int(p.y*Double(h))
            let step = max(2,h/240), radius = step*4
            guard x > radius, x+radius < w, y > radius, y+radius < h else { points[i] = nil; continue }
            var best = Int.max, dx = 0, dy = 0
            func check(_ u:Int,_ v:Int) {
                guard x+u >= radius, x+u+radius < w, y+v >= radius, y+v+radius < h else { return }
                var cost = abs(u)+abs(v)
                for j in -4...4 {
                    let ia = (y+j*step)*sa+x, ib = (y+j*step+v)*sb+x+u
                    for k in -4...4 { cost += abs(Int(a[ia+k*step])-Int(b[ib+k*step])) }
                    if cost >= best { return }
                }
                if cost < best { best = cost; dx = u; dy = v }
            }
            check(0,0)
            let range = i < 2 ? 8 : 4
            for v in -range...range { for u in -range...range { check(u*step,v*step) } }
            let u0 = dx, v0 = dy
            for v in (v0-step)...(v0+step) { for u in (u0-step)...(u0+step) { check(u,v) } }
            if best > 81*46 { points[i] = nil; continue }
            var next = Point(x:p.x-Double(dx)/Double(w),y:p.y+Double(dy)/Double(h))
            if i < 2 {
                let shift = hands[i].align(next,at:t,anchor:anchor,exposure:pose.time,
                                           updated:pose.time != anchorTime)
                offsets[i] = shift
                next = next.shifted(shift)
            } else if pose.time != anchorTime {
                next.x += max(-0.003,min(0.003,(anchor.x-next.x)*0.12))
                next.y += max(-0.001,min(0.001,(anchor.y-next.y)*0.10))
            }
            points[i] = next
        }
        return points
    }
}
