// AirDrums: Vision periodically anchors four inexpensive luma patch trackers.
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

struct Tracker {
    var points = [Point?](repeating:nil,count:4)
    private var hands = [HandHistory(),HandHistory()]
    private(set) var offsets = [Point(x:0,y:0),Point(x:0,y:0)]
    // nil means re-acquisition. A Vision anchor correction is never pedal travel.
    private(set) var kickDelta: Double?
    private var previous: CVPixelBuffer?
    private var timestamp = 0.0
    private var anchorTime = -1.0
    // The camera is upright and unmirrored. Screen coordinates are mirrored once.
    mutating func move(_ frame: CVPixelBuffer, _ t: Double, _ pose: Pose) -> [Point?] {
        kickDelta = nil
        offsets[0] = Point(x:0,y:0); offsets[1] = Point(x:0,y:0)
        defer { previous = frame; timestamp = t; anchorTime = pose.time }
        guard pose.points.count == 4, t-pose.time < Tune.poseLife else {
            points = Array(repeating:nil,count:4); return points
        }
        guard let old = previous, t-timestamp < Tune.maxGap,
              CVPixelBufferGetWidth(old) == CVPixelBufferGetWidth(frame) else {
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
        for i in points.indices {
            let anchor = pose.points[i]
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
            let stationary = best
            let range = i < 2 ? 8 : 4
            for v in -range...range { for u in -range...range { check(u*step,v*step) } }
            let u0 = dx, v0 = dy
            for v in (v0-step)...(v0+step) { for u in (u0-step)...(u0+step) { check(u,v) } }
            if best > 81*46 { points[i] = nil; continue }
            if i == 2 {
                // Only count a vertical match that clearly beats the stationary patch.
                let reliable = Double(best) < Double(stationary)*Tune.kickMatch
                    && abs(dy) >= Tune.kickPixels && abs(dy)*2 >= abs(dx)
                kickDelta = reliable ? Double(dy)/Double(h) : 0
            }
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
