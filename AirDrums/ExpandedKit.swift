// Extra kit only. All distances are fractions of the upright camera image.
import Foundation

struct Cymbals {
    let crash: Point, ride: Point
    let leftLimit: Double, rightLimit: Double
    let upperLimit: Double?
    static let clearance = 0.075
    static func above(_ p: Point, _ snare: Point, _ hat: Point) -> Bool {
        p.y <= min(snare.y,hat.y)-clearance && p.x <= max(snare.x,hat.x)+0.07
    }

    init(snare: Point, hat: Point, crash: Point, ride: Point) {
        let left = min(snare.x,hat.x), right = max(snare.x,hat.x)
        self.crash = crash; self.ride = ride
        upperLimit = Self.above(crash,snare,hat) ? crash.y+0.024 : nil
        // Reserve the middle for the existing two pads, including diagonal hat strokes.
        leftLimit = left - min(0.105,(left-crash.x)*0.55)
        rightLimit = right + min(0.14,(ride.x-right)*0.55)
    }

    func target(_ p: Point, continuingCrash: Bool = false) -> Drum? {
        let inCrashLane = upperLimit.map { p.y <= $0 } ?? (p.x < leftLimit)
        let inCrashBand = inCrashLane && (-0.13...0.075).contains(p.y-crash.y)
        if inCrashBand && abs(p.x-crash.x) <= 0.105 { return .crash }
        if p.x > rightLimit && abs(p.x-ride.x) <= 0.125
            && (-0.13...0.085).contains(p.y-ride.y) { return .ride }
        // Finish a diagonal overhead stroke only in otherwise unclaimed space.
        if continuingCrash && upperLimit != nil && inCrashBand && abs(p.x-crash.x) <= 0.130 {
            return .crash
        }
        return nil
    }
}

// A wrist moving up between two exposures can reveal a lift lost by the
// local patch. Never count the anchor shift as downward travel.
struct SnareLift {
    static let minimumRise = 0.012, maxSide = 0.035, maxAge = 0.10
    static let downSpeed = 0.30, travelFraction = 0.75
    private var exposure = -10.0
    private var travel = 0.0, lateral = 0.0
    private var quickFrames = 0
    private(set) var peak = 0.0
    var candidate: Point?

    mutating func confirm(_ p: Point, from old: Point, pad: Point, time: Double,
                          wristTime: Double, rise: Double, speed: Double) -> Bool {
        if let wrist = candidate, time-wristTime < Self.maxAge,
           abs(wrist.x-pad.x) < Tune.snareReach, abs(wrist.y-pad.y) < Tune.snareReach {
            self = SnareLift()
            exposure = wristTime
        }
        guard time-exposure <= Tune.wristGap else { return false }
        lateral += p.x-old.x
        if abs(lateral) > Tune.predictionStride { self = SnareLift(); return false }
        if speed < 0 {
            travel = 0; quickFrames = 0; peak = 0
            return false
        }
        travel += p.y-old.y; peak = max(peak,speed)
        if speed >= Self.downSpeed { quickFrames += 1 }
        return quickFrames >= 2 && speed > Tune.hitSpeed && travel >= rise*Self.travelFraction
            && abs(p.y-pad.y) <= Tune.nearPad && abs(p.x-pad.x) < Tune.snareReach
    }
}

// Only the left toe's measured travel changes the hat sound. Holding a foot
// open should not require continuing to move it, even across many beats.
struct HatPedal {
    private(set) var open = false
    private var lift = 0.0, down = 0.0, last = -1.0, began = -1.0, lastDown = -1.0
    private var rising = 0
    // Four pixels at 720p can be the entire measured return of a light lift.
    static let maxLift = 0.022, closeTravel = 0.003, closeFraction = 0.45

    mutating func align(_ raised: Bool, at time: Double) {
        guard open != raised else { return }
        self = HatPedal()
        open = raised; last = time
    }

    mutating func step(_ delta: Double?, _ t: Double) {
        let dt = t-last
        defer { last = t }
        guard let dy = delta, dt > 0, dt < Tune.maxGap else { self = HatPedal(); return }
        if !open {
            if t-began > Tune.kickWindow || dy > Tune.kickJitter {
                lift = 0; rising = 0
            }
            if dy < 0 {
                if rising == 0 { began = t }
                lift = min(Self.maxLift,lift-dy); rising += 1
            } else { lift = max(0,lift-dy) }
            if rising >= Tune.kickFrames && lift >= Tune.kickLift { open = true }
        } else {
            // Separated downward jitters while holding the pedal must not add up.
            if t-lastDown > Tune.kickPause { down = 0 }
            if dy > 0 { lastDown = t }
            if dy < 0 && down == 0 && t-began <= Tune.kickWindow {
                lift = min(Self.maxLift,lift-dy)
            }
            down = max(0,down+dy)
            if down >= max(Self.closeTravel,lift*Self.closeFraction) { self = HatPedal() }
        }
    }
}

// Compare the same image locations at rest and raised. The two references
// let us recover a sustained position even if the motion itself was missed.
struct ToeCalibration {
    enum Phase { case floor, lift, lower, ready }
    private(set) var phase = Phase.floor
    private(set) var cycles = 0
    private var movingFrames = 0, lastMotion = -1.0
    private var floor: [Int] = [], lifted: [Int] = [], previous: [Int] = []
    private var stableSince = -1.0, last = -1.0, travel = 0.0
    private static let hold = 0.4, contrast = 16, minimumSamples = 12
    var hint = ""
    var instruction: String {
        switch phase {
        case .floor: return "左足を床につけて静止"
        case .lift: return "左つま先を上げて静止"
        case .lower: return "左つま先を下ろして静止"
        case .ready: return ""
        }
    }
    func position(_ image: [Int]) -> Bool? {
        guard image.count == floor.count, lifted.count == floor.count else { return nil }
        var difference = 0, total = 0, count = 0
        for i in floor.indices {
            let span = abs(lifted[i]-floor[i])
            guard span >= Self.contrast else { continue }
            difference += abs(image[i]-floor[i])-abs(image[i]-lifted[i])
            total += span; count += 1
        }
        guard count >= Self.minimumSamples, abs(difference)*4 > total else { return nil }
        return difference > 0
    }
    mutating func register(_ image: [Int], delta: Double?, time: Double) {
        guard !image.isEmpty, phase != .ready else {
            stableSince = -1; hint = "左足を画面内へ"; return
        }
        if time-last >= Tune.maxGap { travel = 0; movingFrames = 0 }
        if phase != .floor, let delta, delta != 0 {
            let motion = phase == .lift ? -delta : delta
            if time-lastMotion > Tune.kickWindow && travel < Tune.kickLift {
                travel = 0; movingFrames = 0
            }
            lastMotion = time
            travel = max(0,travel+motion)
            if motion > 0 { movingFrames += 1 }
            if travel == 0 { movingFrames = 0 }
        }
        defer { previous = image; last = time }
        if previous.count != image.count || time-last >= Tune.maxGap || abs(delta ?? 0) > 0.001 {
            stableSince = time; hint = ""; return
        }
        var change = 0
        for i in image.indices { change += abs(image[i]-previous[i]) }
        if stableSince < 0 || change > image.count*4 { stableSince = time; return }
        guard time-stableSince >= Self.hold else { return }
        stableSince = time; hint = ""
        switch phase {
        case .floor:
            floor = image; phase = .lift
        case .lift:
            guard travel >= Tune.kickLift && movingFrames >= 2 else {
                if travel > 0 { hint = "もう一度ゆっくり上げて" }
                return
            }
            if cycles == 0 { lifted = image }
            guard position(image) == true else { hint = "足と床の明暗差を確認"; return }
            travel = 0; movingFrames = 0
            phase = .lower
        case .lower:
            guard travel >= HatPedal.closeTravel && movingFrames >= 2 else { return }
            guard position(image) == false else { hint = "左足を元の位置に戻して"; return }
            travel = 0; movingFrames = 0; cycles += 1
            phase = cycles == 2 ? .ready : .lift
        case .ready: break
        }
    }
}
