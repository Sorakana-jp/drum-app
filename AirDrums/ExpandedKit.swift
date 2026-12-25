// Extra kit only. All distances are fractions of the upright camera image.
import Foundation

struct Cymbals {
    let crash: Point, ride: Point
    let leftLimit: Double, rightLimit: Double

    init(snare: Point, hat: Point) {
        let left = min(snare.x,hat.x), right = max(snare.x,hat.x)
        crash = Point(x:max(0.105,left-0.19),y:max(0.16,hat.y-0.09))
        ride = Point(x:min(0.87,max(0.68,right+0.25)),y:min(hat.y+0.035,snare.y-0.05))
        // Reserve the middle for the existing two pads, including diagonal hat strokes.
        leftLimit = left - min(0.105,(left-crash.x)*0.55)
        rightLimit = right + min(0.14,(ride.x-right)*0.55)
    }

    func target(_ p: Point) -> Drum? {
        if p.x < leftLimit && abs(p.x-crash.x) <= 0.105
            && (-0.13...0.075).contains(p.y-crash.y) { return .crash }
        if p.x > rightLimit && abs(p.x-ride.x) <= 0.125
            && (-0.13...0.085).contains(p.y-ride.y) { return .ride }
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
