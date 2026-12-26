// AirDrums: normalized, mirrored coordinates keep gesture tests independent of camera resolution.
import Foundation

enum Tune {
    static let standardFPS: Int32 = 60, fastFPS: Int32 = 120
    static let hold = 3.0, poseLife = 0.55, maxGap = 0.12
    static let confidence: Float = 0.28
    static let posePeriod = 0.09, uiPeriod = 0.045
    static let hitSpeed = 0.095, rise = 0.011, debounce = 0.075
    static let lead = 0.016, nearPad = 0.032, rebound = 0.60
    static let predictionFrame = 0.025, predictionStride = 0.012
    static let hatRepeat = 0.45, hatLead = 0.032, hatTravel = 0.014, hatAhead = 0.016
    static let hatPriorSpeed = 0.18, hatSpeed = 0.25
    static let snareRepeat = 0.85, snareLead = 0.026, snareAhead = 0.021
    static let snarePriorSpeed = 0.40, snareSpeed = 0.60, snareLeadTravel = 0.028
    // Vertical speed in image heights per second, time in seconds.
    static let strongSnareSpeed = 0.55, snareSettleSpeed = 0.26, snareSettleTime = 0.70
    static let shortStroke = 0.78, peakAge = 0.10
    static let playingPeakAge = 0.14, hatBrakeFactor = 0.70
    static let correctionBand = 0.020...0.055, snareTravel = 0.0035, snareReach = 0.060
    static let liftSpeed = 0.19, liftAge = 0.26, recoveryGap = 0.24
    static let sampleRate = 48000.0, voices = 24, buffer = 0.002, fallbackBuffer = 0.003
    // Leave room for all voices in a batch to receive the same host time.
    static func audioLead(_ io: Double) -> Double {
        io > 0 && io <= buffer ? 0.0015 : max(0.002,io*0.5)
    }
    static let targets = [4, 6, 4, 3, 3]
    static let snareSwing = 0.014, wristDrop = 0.015...0.090, wristGap = 0.16
    static let wristShift = 0.008, wristReach = 0.075
    static let hatSideRatio = 2.5, hatRebound = 0.010
    static let kickVotes = 3, kickFrames = 2
    static let kickLift = 0.004, kickDrop = 0.0034, kickFraction = 0.55
    static let kickWindow = 0.32, kickHold = 0.70, kickInterval = 0.085
    static let kickPair = 0.36, kickPause = 0.12, kickJitter = 0.0016
    static let kickPairLift = 0.0032, kickHeldLift = 0.0075
    static let handSlack = 0.014, handGain = 0.65, handHistory = 0.25
    static let hatSlope = 0.17, hatRange = 0.060, hatSeparation = 0.065
    static let hatSwing = 0.018, hatReach = 0.145
    static let rideRepeat = 0.65, rideRebound = 0.50
    static let rideInterval = 0.15, rideSpeed = 0.18, rideTravel = 0.80
    static let rideCenter = 0.10, rideReach = 0.060, rideSlope = 0.20
}

// A single short interval may hide subpixel toe travel. Wait for another
// exposure, without treating the intervening frame as a stationary pedal.
enum PedalInterval {
    case reset, wait, measure

    static func action(_ elapsed: Double, fast: Bool) -> Self {
        guard elapsed > 0 && elapsed < Tune.maxGap else { return .reset }
        let midpoint = (1/Double(Tune.standardFPS) + 1/Double(Tune.fastFPS))/2
        return fast && elapsed < midpoint ? .wait : .measure
    }
}

enum Drum: Int, CaseIterable {
    case snare, hat, kick, crash, ride, openHat
    var name: String { ["スネア","ハイハット","キック","クラッシュ","ライド","開ハット"][rawValue] }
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

// The wrist patch can stop above the plane while the fingers keep descending.
// Require a new lift, a measured return and braking, even with wrist confirmation.
struct HatTap {
    static let repeatWindow = 0.16...0.72, liftWindow = 0.05...0.27
    static let liftSpeed = 0.12, liftDistance = 0.011, above = 0.005...0.030
    static let tapDistance = 0.00215, tapSpeed = 0.085
    static let highDistance = 0.010, highReach = 0.040
    static let wristDelta = 0.010...0.050, correction = 0.003
    static let confirmedDistance = 0.00145, wristReach = 0.026
    var lifted = -10.0
    var wristY: Double?

    func diagonal(_ pad: Point, tip: Point, time: Double, sinceHit: Double,
                  lift: Double, lateral: Double, stride: Double) -> Bool {
        // The fingers curl down and left while the wrist stops above the pad.
        Self.repeatWindow.contains(sinceHit) && Self.liftWindow.contains(time-lifted)
            && lift >= Self.liftDistance && pad.y-tip.y > Tune.nearPad && pad.y-tip.y < 0.05
            && abs(tip.x-pad.x) < Tune.hatRange && lateral < -0.009 && abs(stride) < 0.003
    }

    func matches(_ pad: Point, tip: Point, time: Double, sinceHit: Double,
                 lift: Double, drop: Double, speed: Double) -> Bool {
        let gap = pad.y-tip.y
        guard Self.repeatWindow.contains(sinceHit), Self.liftWindow.contains(time-lifted),
              lift >= Self.liftDistance, gap >= Self.above.lowerBound else { return false }
        if gap <= Self.highReach && drop >= Self.highDistance && speed >= Tune.liftSpeed { return true }
        guard Self.above.contains(gap) else { return false }
        if drop >= Self.tapDistance && speed >= Self.tapSpeed { return true }
        guard let wristY else { return false }
        return drop >= Self.confirmedDistance && abs(wristY-pad.y) < Self.wristReach
    }
}

// A track must rebound before it can trigger again. No global or per-pad lockout.
struct Stroke {
    var last: Point?
    var time = 0.0, fired = -10.0
    var top = 1.0, bottom = 0.0, fastest = 0.0
    var armed = true
    var lastHitWasHat: Bool?, priorWasHat: Bool?
    var lastHitWasRide = false
    var strongSnare = false
    var priorSpeed = 0.0, tap = HatTap()
    var origin = 0.0, peakTime = -10.0, lifted = -10.0
    var correctedWrist: Point?
    var priorWrist: Point?, priorExposure = -1.0
    var wristReturn = false
    var snareLift = SnareLift()
    var reason = "init"
    // A change of tracking coordinates is not a stroke or a rebound.
    mutating func translate(_ correction: Point, wrist: Point? = nil, exposure: Double? = nil,
                            expanded: Bool = false) {
        snareLift.candidate = nil
        wristReturn = false
        tap.wristY = nil
        // Compare distinct camera exposures, never repeated copies of one pose.
        if let wrist, let exposure, exposure > priorExposure {
            if expanded, let priorWrist, exposure-priorExposure < Tune.wristGap,
               correction.y < -Tune.wristShift,
               (SnareLift.minimumRise...Tune.wristReach).contains(priorWrist.y-wrist.y),
               abs(wrist.x-priorWrist.x) < SnareLift.maxSide {
                snareLift.candidate = wrist
            }
            if let priorWrist, exposure-priorExposure < Tune.wristGap,
               correction.y > Tune.wristShift && Tune.wristDrop.contains(wrist.y-priorWrist.y) {
                wristReturn = true
            }
            if let priorWrist, exposure-priorExposure < Tune.wristGap,
               correction.y > HatTap.correction, HatTap.wristDelta.contains(wrist.y-priorWrist.y) {
                tap.wristY = wrist.y
            }
            priorWrist = wrist; priorExposure = exposure
        }
        correctedWrist = (wristReturn || Tune.correctionBand.contains(correction.y)) ? wrist : nil
        guard let old = last else { return }
        last = old.shifted(correction)
        top += correction.y; bottom += correction.y; origin += correction.x
    }
    mutating func step(_ p: Point, _ t: Double, _ pad: Point?, _ rise: Double,
                       hat: Bool = false, expanded: Bool = false, cymbal: Bool = false,
                       overhead: Bool = false, ride: Bool = false) -> Point? {
        defer {
            last = p; time = t; correctedWrist = nil; wristReturn = false; tap.wristY = nil
            snareLift.candidate = nil
        }
        reason = "init"
        let dt = t - time
        guard let old = last, dt > 0, dt < Tune.maxGap, old.distance(p) < 0.13 else {
            lastHitWasRide = false
            priorSpeed = 0; lastHitWasHat = nil; strongSnare = false; tap = HatTap(); snareLift = SnareLift()
            top = p.y; bottom = p.y; origin = p.x; fastest = 0; armed = true; lifted = -10
            return nil
        }
        let v = (p.y - old.y) / dt
        defer {
            priorWasHat = hat
            priorSpeed = dt <= Tune.predictionFrame ? v : 0
            if hat && v < -HatTap.liftSpeed { tap.lifted = t }
        }
        if v < -Tune.liftSpeed { lifted = t }
        bottom = max(bottom,p.y)
        let snare = !hat && !cymbal
        let repeatingRide = ride && lastHitWasRide && t-fired < Tune.rideRepeat
        if !armed {
            reason = "rebound"
            if bottom - p.y < rise * (repeatingRide ? Tune.rideRebound : Tune.rebound) {
                if expanded && snare && lastHitWasHat == false && t-fired > Tune.recoveryGap,
                   let pad, snareLift.confirm(p,from:old,pad:pad,time:t,wristTime:priorExposure,rise:rise,speed:v) {
                    strongSnare = snareLift.peak >= Tune.strongSnareSpeed
                    snareLift = SnareLift(); fired = t; reason = "liftReturn"
                    return p
                }
                if hat || cymbal { snareLift = SnareLift() }
                return nil
            }
            // A sideways patch jump during a downswing is not a new hat lift.
            if hat && v < 0 && bottom-p.y < Tune.hatRebound
                && abs(p.x-old.x) > Tune.hatSideRatio*(old.y-p.y) { return nil }
            armed = true; top = p.y; origin = p.x; fastest = 0; snareLift = SnareLift()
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
        // A hat rebound entering the lower edge of an overhead crash is not a strike.
        if overhead, let pad, top >= pad.y { return nil }
        // A wrist correction can confirm an observed lift and partial descent, never fire alone.
        if snare, let pad, let wrist = correctedWrist, t-fired > Tune.recoveryGap,
           t-lifted < Tune.liftAge {
            let partial = v >= 0 && drop >= Tune.snareTravel
                && abs(wrist.y-pad.y) < Tune.nearPad && abs(p.y-pad.y) < Tune.snareReach
            let returned = wristReturn && abs(wrist.y-pad.y) < Tune.snareReach
                && abs(p.y-pad.y) < Tune.wristReach
            if partial || returned {
                lastHitWasHat = false; strongSnare = false
                fired = t; armed = false; bottom = p.y; reason = returned ? "return" : "wrist"
                return p
            }
        }
        reason = "motion"
        // The right hand commonly moves diagonally across the body to the hat.
        let slope = hat ? Tune.hatSlope : 0.30
        let slowing = v < fastest * 0.38
        let closeHat = hat && slowing && (pad.map { abs(tip.y-$0.y) <= Tune.nearPad } ?? false)
        // Only a returning ride stroke can brake short of the usual band.
        let rideReturn = repeatingRide && t-fired >= Tune.rideInterval && slowing
            && fastest > Tune.rideSpeed && drop >= rise*Tune.rideTravel
            && drop > abs(tip.x-origin)*Tune.rideSlope && (pad.map {
                abs(tip.x-$0.x) < Tune.rideCenter && tip.y < $0.y && $0.y-tip.y <= Tune.rideReach
            } ?? false)
        let aligned = drop > abs(tip.x-origin)*slope
        guard aligned || rideReturn else { return nil }
        let full = aligned && drop >= (closeHat ? rise*Tune.hatBrakeFactor : rise) && fastest > Tune.hitSpeed
        let small = hat && lastHitWasHat == true && slowing && (pad.map {
            tap.matches($0,tip:tip,time:t,sinceHit:t-fired,lift:bottom-top,drop:drop,speed:fastest)
        } ?? false)
        // At registration a wrist patch can stop while the fist still descends.
        // Require a recent upswing and a distinct, braking downstroke.
        let shortRegistration = snare && pad == nil && slowing && t-lifted < Tune.liftAge
            && fastest >= Tune.snareSettleSpeed && drop >= 0.009
        guard full || small || shortRegistration || rideReturn else { return nil }
        // A hand settling onto the knee can cross the snare twice. Keep the
        // stroke armed so an accelerating follow-up can still fire immediately.
        if snare && pad != nil && strongSnare && t-fired < Tune.snareSettleTime
            && fastest < Tune.snareSettleSpeed {
            reason = "settle"; return nil
        }
        reason = "debounce"
        guard t-fired >= Tune.debounce else { return nil }
        reason = "approach"
        if let pad {
            // Extend prediction only on repeated hits with two clear downward samples.
            let lead = min(rise, max(0,v)*Tune.lead)
            let crossing = old.y < pad.y && p.y+lead >= pad.y && v > Tune.hitSpeed
            let early = !cymbal && lastHitWasHat == hat && priorWasHat == hat
                && t-fired < (hat ? Tune.hatRepeat : Tune.snareRepeat)
                && t-lifted < Tune.liftAge && dt <= Tune.predictionFrame
                && priorSpeed > (hat ? Tune.hatPriorSpeed : Tune.snarePriorSpeed)
                && v > (hat ? Tune.hatSpeed : Tune.snareSpeed)
                && drop >= (hat ? Tune.hatTravel : Tune.snareLeadTravel)
                && abs(p.x-old.x) <= Tune.predictionStride && p.y < pad.y
                && pad.y-p.y <= min(hat ? Tune.hatAhead : Tune.snareAhead,
                                    v*(hat ? Tune.hatLead : Tune.snareLead))
            // Keep the narrow band for small movements.
            let tolerance = hat && drop >= Tune.hatSwing ? Tune.hatRange : Tune.nearPad
            let shortSnare = snare && tip.y < pad.y && t-lifted < Tune.liftAge && drop >= Tune.snareSwing
            let near = abs(tip.y-pad.y) <= (shortSnare ? Tune.snareReach : tolerance)
            if full && crossing { reason = "plane" }
            else if full && slowing && near { reason = "brake" }
            else if rideReturn { reason = "rideReturn" }
            else if small { reason = "tap" }
            else if early { reason = "lead" }
            else if expanded && hat && full && !near && lastHitWasHat == true
                && v <= 0 && fastest > HatTap.liftSpeed
                && tap.diagonal(pad,tip:tip,time:t,sinceHit:t-fired,lift:bottom-top,
                                lateral:tip.x-origin,stride:p.x-old.x) { reason = "diagonal" }
            else { return nil }
        } else {
            guard slowing else { return nil }
            reason = "register"
        }
        // A supplemental hit must not widen prediction for the next stroke.
        lastHitWasHat = reason == "diagonal" ? nil : (hat && pad != nil)
        lastHitWasRide = ride
        strongSnare = snare && pad != nil && fastest >= Tune.strongSnareSpeed
        fired = t; armed = false; bottom = max(old.y,p.y)
        return v < 0 ? old : p
    }
}

// Only use the median of columns agreeing on direction. A single drifting
// patch or a Vision correction cannot arm the pedal.
enum PedalFlow {
    static func consensus(_ shifts: [Int]) -> (pixels: Double, votes: Int) {
        let up = shifts.filter { $0 < 0 }, down = shifts.filter { $0 > 0 }
        let side = up.count > down.count ? up : down
        let n = side.count
        guard n >= Tune.kickVotes, 3*n >= 2*(up.count+down.count) else { return (0,n) }
        let ordered = side.sorted()
        return (Double(ordered[(n-1)/2]+ordered[n/2])/2,n)
    }
}

struct KickCycle {
    var lift = 0.0, drop = 0.0, upFrames = 0
    var held = false, lastDown = -10.0
    var last = -1.0, began = -1.0, fired = -10.0
    var reason = "lift"
    mutating func clear() {
        lift = 0; drop = 0; upFrames = 0; held = false; reason = "lift"
    }
    mutating func step(_ delta: Double?, _ t: Double) -> Bool {
        defer { last = t }
        guard let dy = delta, t > last, t-last < Tune.maxGap else { clear(); return false }
        let window = lift >= Tune.kickHeldLift ? Tune.kickHold : Tune.kickWindow
        if t-began > window || (drop > 0 && t-lastDown > Tune.kickPause) { clear() }
        if dy == 0 {
            if upFrames > 0 && drop == 0 { held = true }
            return false
        }
        if dy < 0 {
            if drop > 0 {
                if -dy <= Tune.kickJitter { drop = max(0,drop+dy); return false }
                clear()
            }
            if upFrames == 0 { began = t }
            lift -= dy; upFrames += 1; reason = "pedalUp"
            return false
        }
        let minimum = t-fired < Tune.kickPair ? Tune.kickPairLift : Tune.kickLift
        guard lift >= minimum, upFrames >= Tune.kickFrames || held else { clear(); return false }
        lastDown = t; drop += dy; reason = "pedalDown"
        guard drop >= max(Tune.kickDrop,lift*Tune.kickFraction) else { return false }
        clear()
        guard t-fired >= Tune.kickInterval else { return false }
        fired = t; reason = "kick"
        return true
    }
}

struct Kit {
    let expanded: Bool
    var hatPedal = HatPedal()
    var toe = ToeCalibration()
    var toeCenter: Point?
    private(set) var toeMatch: Bool?
    var kick = KickCycle()
    var pads: [Point] = []
    var strokes = Array(repeating: Stroke(), count: 3)
    var samples: [Point] = []
    var counts: [Int]
    init(expanded: Bool = false) {
        self.expanded = expanded
        counts = Array(repeating:0,count:expanded ? 5 : 3)
    }
    var index: Int { pads.count }
    var playing: Bool { expanded ? index == 5 && toe.phase == .ready : index == 3 }
    var registeringToe: Bool { expanded && index == 5 && !playing }
    var stage: Int { playing ? 3 : (index >= 3 ? index+1 : index) }
    var cymbals: Cymbals? {
        expanded && playing ? Cymbals(snare:pads[0],hat:pads[1],crash:pads[3],ride:pads[4]) : nil
    }
    var visiblePads: [Point] { pads }
    var error = ""
    var selected = [-1,-1,-1]
    mutating func reset(_ back: Bool) {
        kick = KickCycle(); hatPedal = HatPedal()
        if back && !pads.isEmpty && !(expanded && playing) { pads.removeLast() }
        if back || !playing { toe = ToeCalibration(); toeCenter = nil }
        samples = []; error = ""; counts = Array(repeating:0,count:expanded ? 5 : 3)
        strokes = Array(repeating: Stroke(), count: 3)
    }
    mutating func process(_ tracks: [Point?], _ t: Double, kickDelta: Double? = nil,
                          pedalWaiting: Bool = false, hatDelta: Double? = nil,
                          hatWaiting: Bool = false, toeImage: [Int] = []) -> [(Int,Drum)] {
        toeMatch = nil
        if registeringToe {
            selected = [-1,-1,-1]
            toe.register(toeImage,delta:hatDelta,time:t)
            if playing {
                kick = KickCycle(); hatPedal = HatPedal()
                strokes = Array(repeating:Stroke(),count:3)
            }
            return []
        }
        // The pedal is sampled before either hand, even when all four limbs move.
        if expanded && playing {
            if !hatWaiting { hatPedal.step(hatDelta,t) }
            toeMatch = toe.position(toeImage)
            if let raised = toeMatch { hatPedal.align(raised,at:t) }
        }
        let extra = cymbals
        var hits: [(Int,Drum)] = []
        for i in 0..<3 {
            let previous = selected[i]
            selected[i] = -1
            guard let p = tracks[i] else {
                if i == 2 { kick.clear() }
                strokes[i] = Stroke(); continue
            }
            let foot = i == 2
            if !playing && (foot != (index == 2)) { continue }
            let target: Int
            let finishingCrash = previous == 3 && (strokes[i].last.map { p.y >= $0.y } ?? false)
            if !playing { target = index }
            else if foot { target = 2 }
            else if let cymbal = extra?.target(p,continuingCrash:finishingCrash) { target = cymbal.rawValue }
            else {
                target = pads[0].distance(p) <= pads[1].distance(p) ? 0 : 1
                let reach = target == 1 && p.y < pads[1].y ? Tune.hatReach : 0.105
                if abs(pads[target].x-p.x) > 0.17 || abs(pads[target].y-p.y) > reach {
                    strokes[i] = Stroke(); continue
                }
            }
            // A single downward sweep through the overhead crash cannot also hit the hat.
            let followThrough = previous == 3 && target == 1 && extra?.upperLimit != nil && !strokes[i].armed
            if previous != target && (previous >= 3 || target >= 3) && !followThrough {
                // Do not carry a swing between a cymbal and a different pad.
                let fired = strokes[i].fired
                strokes[i] = Stroke(); strokes[i].fired = fired
            }
            selected[i] = target
            // The rise also caps prediction. Use the same cap on both cymbals.
            let rise = Tune.rise * [1.25,0.75,0.6,1.25,1.25][target] * (playing ? Tune.shortStroke : 1)
            let hit: Point
            if foot {
                if pedalWaiting { strokes[i].reason = "wait"; continue }
                let triggered = kick.step(kickDelta,t)
                strokes[i].reason = kick.reason
                guard triggered else { continue }
                hit = p
            } else {
                let pad: Point?
                if target == Drum.crash.rawValue { pad = extra?.crash }
                else if target == Drum.ride.rawValue { pad = extra?.ride }
                else { pad = playing ? pads[target] : nil }
                guard let point = strokes[i].step(p,t,pad,rise,hat:target == 1,
                                                  expanded:expanded,cymbal:target >= 3,
                                                  overhead:target == 3 && extra?.upperLimit != nil,
                                                  ride:target == 4 && playing) else { continue }
                hit = point
            }
            let drum = Drum.allCases[target]
            if playing { counts[target] += 1; hits.append((i,drum)); continue }
            if index == 3 {
                let above = Cymbals.above(hit,pads[0],pads[1])
                guard above || hit.x <= min(pads[0].x,pads[1].x)-0.10 else {
                    error = "ハットより上か左へ"; continue
                }
                if let first = samples.first, above != Cymbals.above(first,pads[0],pads[1]) {
                    error = "同じ位置で叩いて"; continue
                }
            }
            if index == 4 && hit.x < max(pads[0].x,pads[1].x)+0.10 {
                error = "スネアとハットより右へ"; continue
            }
            if expanded && index < 2 && !(0.21...0.72).contains(hit.x) {
                error = "左右にシンバルの空間を残して"; continue
            }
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
