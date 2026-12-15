// AirDrums: normalized, mirrored coordinates keep gesture tests independent of camera resolution.
import Foundation

enum Tune {
    static let hold = 3.0, poseLife = 0.55, maxGap = 0.12
    static let confidence: Float = 0.28
    static let posePeriod = 0.09, uiPeriod = 0.045
    static let hitSpeed = 0.095, rise = 0.011, debounce = 0.075
    static let lead = 0.016, nearPad = 0.032, rebound = 0.60
    static let shortStroke = 0.78, peakAge = 0.10
    static let playingPeakAge = 0.14, hatBrakeFactor = 0.70
    static let correctionBand = 0.020...0.055, snareTravel = 0.0035, snareReach = 0.060
    static let liftSpeed = 0.19, liftAge = 0.26, recoveryGap = 0.24
    static let sampleRate = 48000.0, voices = 24, buffer = 0.003
    static let targets = [4, 6, 4]
    static let kickMatch = 0.93, kickPixels = 1, kickFrames = 2
    static let kickLift = 0.0075, kickDrop = 0.0066, kickFraction = 0.55
    static let kickWindow = 0.45, kickHold = 1.5, kickInterval = 0.085
    static let kickPair = 0.36, kickPause = 0.14, kickReverseTime = 0.065
    static let kickReverse = 0.0032, kickTravel = 0.0045, kickMissing = 0.001
    static let kickJitter = 0.002
    static let kickPartialLift = 0.005, kickEvidence = 0.003, kickStrongDrop = 0.012
    static let handSlack = 0.014, handGain = 0.65, handHistory = 0.25
    static let hatSlope = 0.17, hatRange = 0.060, hatSeparation = 0.065
    static let hatSwing = 0.018, hatReach = 0.145
}

enum Drum: Int, CaseIterable {
    case snare, hat, kick
    var name: String { ["スネア","ハイハット","キック"][rawValue] }
}
struct Point {
    var x: Double
    var y: Double
    func distance(_ b: Point) -> Double { hypot(x-b.x, y-b.y) }
    func shifted(_ d: Point) -> Point { Point(x:x+d.x,y:y+d.y) }
}

// Compare Vision with the tracked position at exposure, not the moving hand now.
// Translate later samples by the same offset to retain the most recent motion.
struct HandHistory {
    var samples: [(Double,Point)] = []
    mutating func align(_ position: Point, at time: Double, anchor: Point,
                        exposure: Double, updated: Bool) -> Point {
        samples.removeAll { time-$0.0 > Tune.handHistory }
        samples.append((time,position))
        let zero = Point(x:0,y:0)
        guard updated, let then = samples.first(where: { $0.0 == exposure })?.1 else { return zero }
        let error = then.distance(anchor)
        guard error > Tune.handSlack else { return zero }
        let gain = Tune.handGain * (1-Tune.handSlack/error)
        let delta = Point(x:(anchor.x-then.x)*gain,y:(anchor.y-then.y)*gain)
        for i in samples.indices {
            let sample = samples[i]
            samples[i] = (sample.0,sample.1.shifted(delta))
        }
        return delta
    }
}
struct Gate {
    var since: Double?
    var anchor: Point?
    var previous: Double?
    mutating func update(_ seat: Point?, _ t: Double) -> Int {
        guard let seat else { self = Gate(); return Int(Tune.hold) }
        if t - (previous ?? t) > Tune.poseLife || (anchor?.distance(seat) ?? 1) > 0.035 {
            since = t
            anchor = seat
        }
        previous = t
        return max(0, Int(ceil(Tune.hold - (t - (since ?? t)))))
    }
}

// A track must rebound before it can trigger again. No global or per-pad lockout.
struct Stroke {
    var last: Point?
    var time = 0.0, fired = -10.0
    var top = 1.0, bottom = 0.0, fastest = 0.0
    var armed = true
    var origin = 0.0, peakTime = -10.0, lifted = -10.0
    var correctedWrist: Point?
    var reason = "init"
    // A change of tracking coordinates is not a stroke or a rebound.
    mutating func translate(_ correction: Point, wrist: Point? = nil) {
        correctedWrist = Tune.correctionBand.contains(correction.y) ? wrist : nil
        guard let old = last else { return }
        last = old.shifted(correction)
        top += correction.y; bottom += correction.y; origin += correction.x
    }
    mutating func step(_ p: Point, _ t: Double, _ pad: Point?, _ rise: Double,
                       hat: Bool = false) -> Point? {
        defer { last = p; time = t; correctedWrist = nil }
        reason = "init"
        let dt = t - time
        guard let old = last, dt > 0, dt < Tune.maxGap, old.distance(p) < 0.13 else {
            top = p.y; bottom = p.y; origin = p.x; fastest = 0; armed = true; lifted = -10
            return nil
        }
        let v = (p.y - old.y) / dt
        if v < -Tune.liftSpeed { lifted = t }
        bottom = max(bottom,p.y)
        if !armed {
            reason = "rebound"
            guard bottom - p.y >= rise * Tune.rebound else { return nil }
            armed = true; top = p.y; origin = p.x; fastest = 0
        }
        // Evaluate the last downward sample before a sharp reversal clears the stroke.
        let reversing = v < -0.04
        defer {
            if reversing || p.y <= top { top = p.y; origin = p.x; fastest = 0 }
        }
        let peakAge = pad == nil ? Tune.peakAge : Tune.playingPeakAge
        if v > fastest || t-peakTime > peakAge { fastest = v; peakTime = t }
        let tip = reversing ? old : p
        let drop = tip.y - top
        // A wrist correction can confirm an observed lift and partial descent, never fire alone.
        if !hat, let pad, let wrist = correctedWrist, t-fired > Tune.recoveryGap,
           t-lifted < Tune.liftAge, v >= 0, drop >= Tune.snareTravel,
           abs(wrist.y-pad.y) < Tune.nearPad, abs(p.y-pad.y) < Tune.snareReach {
            fired = t; armed = false; bottom = p.y; reason = "wrist"
            return p
        }
        reason = "motion"
        // The right hand commonly moves diagonally across the body to the hat.
        let slope = hat ? Tune.hatSlope : 0.30
        let slowing = v < fastest * 0.38
        let closeHat = hat && slowing && (pad.map { abs(tip.y-$0.y) <= Tune.nearPad } ?? false)
        guard drop >= (closeHat ? rise*Tune.hatBrakeFactor : rise), fastest > Tune.hitSpeed,
              drop > abs(tip.x-origin)*slope else { return nil }
        reason = "debounce"
        guard t-fired >= Tune.debounce else { return nil }
        reason = "approach"
        if let pad {
            // Predict at most one frame and never fire solely on elapsed time.
            let lead = min(rise, max(0,v)*Tune.lead)
            let crossing = old.y < pad.y && p.y+lead >= pad.y && v > Tune.hitSpeed
            // Keep the narrow band for small movements.
            let tolerance = hat && drop >= Tune.hatSwing ? Tune.hatRange : Tune.nearPad
            let near = abs(tip.y-pad.y) <= tolerance
            guard crossing || (slowing && near) else { return nil }
            reason = crossing ? "plane" : "brake"
        } else {
            guard slowing else { return nil }
            reason = "register"
        }
        fired = t; armed = false; bottom = max(old.y,p.y)
        return v < 0 ? old : p
    }
}

// Require a fresh lift and return for every kick.
struct KickCycle {
    var lift = 0.0, drop = 0.0, upFrames = 0
    var held = false
    var highest = 1.0
    var startY = 1.0, lastDown = -10.0
    var last = -1.0, began = -1.0, fired = -10.0
    var reason = "lift"
    mutating func clear() {
        lift = 0; drop = 0; upFrames = 0; held = false; highest = 1; reason = "lift"
    }
    mutating func step(_ delta: Double?, _ t: Double, y: Double) -> Bool {
        defer { last = t }
        guard let dy = delta, t > last, t-last < Tune.maxGap else {
            clear(); return false
        }
        if t-began > (lift >= Tune.kickLift ? Tune.kickHold : Tune.kickWindow) { clear() }
        // A paused descent must not add unrelated shoe jitter to a later tap.
        // A tiny twitch at the top of a clearly raised foot is still a hold.
        if drop > 0 && t-lastDown > Tune.kickPause &&
            (drop > Tune.kickJitter || lift < Tune.kickStrongDrop) { clear() }
        if dy < 0 {
            if drop > 0 {
                let brief = lift >= Tune.kickLift && t-lastDown < Tune.kickReverseTime
                if -dy <= (brief ? Tune.kickReverse : Tune.kickJitter) {
                    drop = max(0,drop+dy); highest = min(highest,y); return false
                }
                clear()
            }
            if upFrames == 0 { began = t; highest = y; startY = y-dy }
            lift -= dy; upFrames += 1
            highest = min(highest,y)
            if lift >= Tune.kickLift && upFrames >= Tune.kickFrames { reason = "pedalUp" }
            return false
        }
        // A weak image match can hide part of an ascent. Require measured motion
        // in both directions and a substantially larger excursion in the track.
        let rise = startY-highest
        let missed = lift > 0 && lift < Tune.kickLift && t-began <= Tune.kickWindow
            && rise >= Tune.kickStrongDrop && rise-lift >= Tune.kickDrop
        let pair = t-fired < Tune.kickPair
        let shallow = pair || drop > 0 || dy > Tune.kickJitter
        let minimum = shallow ? Tune.kickTravel : Tune.kickPartialLift
        if dy == 0 {
            if lift >= Tune.kickLift && drop == 0 { held = true; reason = "pedalUp" }
            if drop == 0 { highest = min(highest,y); return false }
        } else if !missed && (lift < minimum || (upFrames < Tune.kickFrames && !held)) {
            if dy <= Tune.kickJitter && lift > dy { lift -= dy; return false }
            clear(); return false
        }
        if dy > 0 { lastDown = t }
        drop += dy
        reason = "pedalDown"
        let full = lift >= Tune.kickLift && drop >= max(Tune.kickDrop,lift*Tune.kickFraction)
        let travel = y-highest
        let returned = lift >= Tune.kickLift && drop >= Tune.kickEvidence
            && travel >= Tune.kickDrop && travel-drop >= Tune.kickJitter
        let strong = lift >= Tune.kickTravel && lift < Tune.kickLift
            && drop >= Tune.kickStrongDrop
        let second = pair && lift >= Tune.kickTravel
            && lift < Tune.kickStrongDrop && min(drop,travel) >= Tune.kickTravel
            && drop >= lift*Tune.kickFraction
        let compact = t-began <= Tune.kickWindow && startY-highest >= Tune.kickStrongDrop
            && lift >= Tune.kickLift && drop >= Tune.kickEvidence && drop < Tune.kickDrop
            && travel >= Tune.kickTravel && travel-drop >= Tune.kickMissing
        let active = dy > 0 && (second || compact)
        let recovered = missed && drop >= Tune.kickStrongDrop && travel >= Tune.kickDrop
        guard full || recovered || (upFrames >= Tune.kickFrames && (returned || strong || active)) else { return false }
        clear()
        guard t-fired >= Tune.kickInterval else { return false }
        fired = t; reason = "kick"
        return true
    }
}

struct Kit {
    var kick = KickCycle()
    var pads: [Point] = []
    var strokes = Array(repeating: Stroke(), count: 3)
    var samples: [Point] = []
    var counts = [0,0,0]
    var index: Int { pads.count }
    var playing: Bool { index == 3 }
    var error = ""
    var selected = [-1,-1,-1]
    mutating func reset(_ back: Bool) {
        kick = KickCycle()
        if back && !pads.isEmpty { pads.removeLast() }
        samples = []; error = ""; counts = [0,0,0]
        strokes = Array(repeating: Stroke(), count: 3)
    }
    mutating func process(_ tracks: [Point?], _ t: Double, kickDelta: Double? = nil) -> [(Int,Drum)] {
        var hits: [(Int,Drum)] = []
        for i in 0..<3 {
            selected[i] = -1
            guard let p = tracks[i] else {
                if i == 2 { kick.clear() }
                strokes[i] = Stroke(); continue
            }
            let foot = i == 2
            if !playing && (foot != (index == 2)) { continue }
            let target: Int
            if !playing { target = index }
            else if foot { target = 2 }
            else {
                target = pads[0].distance(p) <= pads[1].distance(p) ? 0 : 1
                let reach = target == 1 && p.y < pads[1].y ? Tune.hatReach : 0.105
                if abs(pads[target].x-p.x) > 0.17 || abs(pads[target].y-p.y) > reach {
                    strokes[i] = Stroke(); continue
                }
            }
            selected[i] = target
            let rise = Tune.rise * [1.25,0.75,0.6][target] * (playing ? Tune.shortStroke : 1)
            let hit: Point
            if foot {
                let triggered = kick.step(kickDelta,t,y:p.y)
                strokes[i].reason = kick.reason
                guard triggered else { continue }
                hit = p
            } else {
                guard let point = strokes[i].step(p,t,playing ? pads[target] : nil,rise,
                                                  hat:target == 1) else { continue }
                hit = point
            }
            let drum = Drum.allCases[target]
            if playing { counts[target] += 1; hits.append((i,drum)); continue }
            if index == 1 && hit.distance(pads[0]) < Tune.hatSeparation {
                error = "スネアから離して"; continue
            }
            if let first = samples.first, first.distance(hit) > 0.115 {
                error = "同じ位置で叩いて"; continue
            }
            error = ""; samples.append(hit); hits.append((i,drum))
            if samples.count == Tune.targets[index] {
                let mid = samples.count/2
                pads.append(Point(x:samples.map { $0.x }.sorted()[mid],
                                  y:samples.map { $0.y }.sorted()[mid] - rise*0.3))
                // Keep the latch on the final pedal hit across the mode switch.
                let pedal = kick
                reset(false)
                if playing { kick = pedal; strokes[i].reason = pedal.reason }
                break
            }
        }
        return hits
    }
}
