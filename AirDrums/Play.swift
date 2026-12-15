// AirDrums: normalized, mirrored coordinates keep gesture tests independent of camera resolution.
import Foundation

enum Tune {
    static let hold = 3.0, poseLife = 0.55, maxGap = 0.12
    static let confidence: Float = 0.28
    static let posePeriod = 0.09, uiPeriod = 0.045
    static let hitSpeed = 0.095, rise = 0.011, debounce = 0.075
    static let sampleRate = 48000.0, voices = 24, buffer = 0.003
    static let targets = [4, 6, 4]
}

enum Drum: Int, CaseIterable {
    case snare, hat, kick
    var name: String { ["スネア","ハイハット","キック"][rawValue] }
}
struct Point {
    var x: Double
    var y: Double
    func distance(_ b: Point) -> Double { hypot(x-b.x, y-b.y) }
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
    var origin = 0.0
    mutating func step(_ p: Point, _ t: Double, _ pad: Point?, _ rise: Double) -> Point? {
        defer { last = p; time = t }
        let dt = t - time
        guard let old = last, dt > 0, dt < Tune.maxGap, old.distance(p) < 0.13 else {
            top = p.y; bottom = p.y; origin = p.x; fastest = 0; armed = true
            return nil
        }
        let v = (p.y - old.y) / dt
        bottom = max(bottom,p.y)
        if !armed {
            guard bottom - p.y >= rise * 0.65 else { return nil }
            armed = true; top = p.y; origin = p.x; fastest = 0
        }
        if p.y <= top || v < -Tune.hitSpeed {
            top = p.y; origin = p.x; fastest = 0
        }
        fastest = max(fastest,v)
        let drop = p.y - top
        guard drop >= rise, fastest > Tune.hitSpeed, t-fired >= Tune.debounce,
              drop > abs(p.x-origin)*0.24 else { return nil }
        let slowing = v < fastest * 0.38 && v >= -0.04
        if let pad {
            let crossing = old.y < pad.y && p.y >= pad.y && v > Tune.hitSpeed
            guard crossing || (slowing && abs(p.y-pad.y) < rise*1.5) else { return nil }
        } else if !slowing && v >= 0 { return nil }
        fired = t; armed = false; bottom = max(old.y,p.y)
        return v < 0 ? old : p
    }
}

struct Kit {
    var pads: [Point] = []
    var strokes = Array(repeating: Stroke(), count: 3)
    var samples: [Point] = []
    var counts = [0,0,0]
    var index: Int { pads.count }
    var playing: Bool { index == 3 }
    var error = ""
    mutating func reset(_ back: Bool) {
        if back && !pads.isEmpty { pads.removeLast() }
        samples = []; error = ""; counts = [0,0,0]
        strokes = Array(repeating: Stroke(), count: 3)
    }
    mutating func process(_ tracks: [Point?], _ t: Double) -> [(Int,Drum)] {
        var hits: [(Int,Drum)] = []
        for i in 0..<3 {
            guard let p = tracks[i] else { strokes[i] = Stroke(); continue }
            let foot = i == 2
            if !playing && (foot != (index == 2)) { continue }
            let target: Int
            if !playing { target = index }
            else if foot { target = 2 }
            else {
                target = pads[0].distance(p) <= pads[1].distance(p) ? 0 : 1
                if abs(pads[target].x-p.x) > 0.17 || abs(pads[target].y-p.y) > 0.105 {
                    strokes[i] = Stroke(); continue
                }
            }
            let rise = Tune.rise * [1.25,0.75,0.6][target]
            guard let hit = strokes[i].step(p,t,playing ? pads[target] : nil,rise) else { continue }
            let drum = Drum.allCases[target]
            if playing { counts[target] += 1; hits.append((i,drum)); continue }
            if index == 1 && hit.distance(pads[0]) < 0.085 {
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
                reset(false)
                break
            }
        }
        return hits
    }
}
