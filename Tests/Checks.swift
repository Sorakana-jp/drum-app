// macOS build check: exercise real gesture logic without a camera or sound output.
import Foundation
@main struct Checks {
    static func main() {
        var gate = Gate()
        let seat = Point(x:0.5,y:0.6)
        for i in 0...25 { precondition(gate.update(seat,Double(i)/10) > 0) }
        precondition(gate.update(nil,2.6) == 3)
        for i in 30...59 { precondition(gate.update(seat,Double(i)/10) > 0) }
        precondition(gate.update(seat,6) == 0)
        var kit = Kit()
        kit.pads = [seat,Point(x:0.25,y:0.5),Point(x:0.7,y:0.9)]
        let up = kit.pads.map { Point(x:$0.x,y:$0.y-0.025) }
        let foot = kit.pads[2]
        let half = Point(x:foot.x,y:(foot.y+up[2].y)/2)
        let travel = foot.y-half.y
        // Establish a resting foot, then align the second down frame with both hands.
        precondition(kit.process([nil,nil,foot],6.94).isEmpty)
        for start in [6.96,7.08] {
            precondition(kit.process([up[0],up[1],half],start,kickDelta:-travel).isEmpty)
            precondition(kit.process(up,start+0.02,kickDelta:-travel).isEmpty)
            precondition(kit.process([up[0],up[1],half],start+0.04,kickDelta:travel).isEmpty)
            precondition(kit.process(kit.pads,start+0.06,kickDelta:travel).count == 3)
            precondition(kit.process(kit.pads,start+0.08,kickDelta:0).isEmpty)
        }
        checkStillFoot(kit,foot)
        checkHat(kit)
        checkFastKick()
        checkPedalPair()
        checkShallowKick()
        checkLateBrake()
        checkHands(kit)
        kit.reset(true)
        precondition(kit.index == 2 && kit.counts == [0,0,0])
        // A fast rebound just above the calibrated plane used to erase the peak.
        var short = Stroke()
        let rise = Tune.rise
        let high = Point(x:seat.x,y:seat.y-0.045)
        let low = Point(x:seat.x,y:seat.y-0.025)
        precondition(short.step(high,8,seat,rise) == nil)
        precondition(short.step(low,8.02,seat,rise) == nil)
        precondition(short.step(high,8.04,seat,rise) != nil)
        precondition(short.step(high,8.06,seat,rise) == nil)
        var early = Stroke()
        precondition(early.step(low,9,seat,rise) == nil)
        precondition(early.step(Point(x:seat.x,y:seat.y-0.005),9.02,seat,rise) != nil)
        precondition(early.step(seat,9.04,seat,rise) == nil)
        checkStillFoot(kit,foot)
        kit.samples = Array(repeating:foot,count:Tune.targets[2]-1)
        precondition(kit.process([nil,nil,foot],9.96).isEmpty)
        precondition(kit.process([nil,nil,half],9.98,kickDelta:-travel).isEmpty)
        precondition(kit.process([nil,nil,up[2]],10,kickDelta:-travel).isEmpty)
        precondition(kit.process([nil,nil,half],10.02,kickDelta:travel).isEmpty)
        precondition(kit.process([nil,nil,foot],10.04,kickDelta:travel).count == 1)
        precondition(kit.playing && kit.kick.lift == 0)
        precondition(kit.process([nil,nil,foot],10.08,kickDelta:0).isEmpty)
        // Independent hands may alternate on the same pad inside one debounce interval.
        precondition(kit.process([up[0],up[0],nil],11).isEmpty)
        precondition(kit.process([seat,up[0],nil],11.02).count == 1)
        precondition(kit.process([seat,seat,nil],11.05).count == 1)
        precondition(kit.counts == [2,0,0])
        print("AirDrums checks passed")
    }
    static func checkStillFoot(_ original: Kit,_ foot: Point) {
        var kit = original
        // Anchor oscillation alone could repeatedly satisfy the old generic Stroke.
        for i in 0..<600 {
            let offset = i%12 < 6 ? Tune.kickLift : 0
            let p = Point(x:foot.x,y:foot.y-offset)
            precondition(kit.process([nil,nil,p],20+Double(i)/60,kickDelta:0).isEmpty)
        }
        let d = Tune.kickLift
        // Single-frame spikes, small jitter and a lost track during the lift.
        let noise: [Double?] = [-d,d,-d/4,-d/4,d/4,d/4,-d,-d,nil,d,d]
        for (i,dy) in noise.enumerated() {
            precondition(kit.process([nil,nil,foot],30+Double(i)/60,kickDelta:dy).isEmpty)
        }
        precondition(kit.samples.count == original.samples.count && kit.counts == original.counts)
    }
    static func checkFastKick() {
        var k = KickCycle()
        let lift = Tune.kickLift*1.2
        let motion: [Double] = [0,-lift/2,-lift/2,lift,0,0,0,0,0,-lift,0,lift]
        var fired = [Int]()
        var y = 0.9
        for (i,dy) in motion.enumerated() {
            y += dy
            if k.step(dy,Double(i)/60,y:y) { fired.append(i) }
        }
        precondition(fired == [3,11])
        // A fully observed stroke must not take either missing-motion fallback.
        var normal = KickCycle()
        let half = Tune.kickStrongDrop + Tune.kickJitter
        let rest = 0.9
        _ = normal.step(nil,0,y:rest)
        _ = normal.step(-half,0.02,y:rest-half)
        _ = normal.step(-half,0.04,y:rest-2*half)
        precondition(!normal.step(half,0.06,y:rest-half), "Kick fired at half travel")
        precondition(normal.step(half,0.08,y:rest), "Kick missed full return")
        var weakLift = KickCycle()
        let small = Tune.kickPartialLift*0.6
        _ = weakLift.step(nil,0,y:rest)
        _ = weakLift.step(-small,0.02,y:rest-small)
        _ = weakLift.step(-small,0.04,y:rest-2*small)
        precondition(weakLift.step(half,0.06,y:rest), "Partial lift fallback missed")
        // Low-confidence portions of the return are missing from filtered flow.
        var partial = KickCycle()
        let frames = [(0.0,0.90),(-0.01,0.89),(-0.01,0.88),(0.004,0.889)]
        for (i,f) in frames.enumerated() {
            let hit = partial.step(f.0,Double(i)/60,y:f.1)
            precondition(hit == (i == frames.count-1))
        }
    }
    static func checkPedalPair() {
        var pedal = KickCycle()
        let small = Tune.kickPartialLift*1.1
        let first = Tune.kickLift*1.4
        let steps: [Double] = [0,-first/2,-first/2,first,0,0,0,-small/2,-small/2,small,0,0]
        var y = 0.9
        var hits = [Int]()
        for (i,dy) in steps.enumerated() {
            y += dy
            if pedal.step(dy,Double(i)/60,y:y) { hits.append(i) }
        }
        precondition(hits == [3,9], "Expected one kick per lift in a quick pair")
        // Separated small movements must not accumulate into a pedal stroke.
        var noise = KickCycle()
        let trace = [0.0,-0.004,-0.005,0.001,0,0,0,0,0.004]
        for (i,dy) in trace.enumerated() {
            let position = i == 8 ? 0.90 : 0.89
            precondition(!noise.step(dy,Double(i)*0.04,y:position), "Stale foot movement")
        }
    }
    static func checkShallowKick() {
        // Two short lifts, the second with most of its upward flow filtered out.
        let trace: [(Double, Double)] = [
            (0,0.920),(-0.00235,0.91765),(-0.00235,0.9153),
            (0.003,0.9183),(0.005,0.9233),(0.006,0.9293),
            (-0.0016,0.9277),(0,0.915),(0,0.908),(0,0.908),
            (0.005,0.913),(0.004,0.917),(0.005,0.922)
        ]
        for measured in [true,false] {
            var pedal = KickCycle()
            var hits = [Int]()
            for (i,sample) in trace.enumerated() {
                let dy = !measured && i == 6 ? 0.0 : sample.0
                if pedal.step(dy,Double(i)/60,y:sample.1) { hits.append(i) }
            }
            precondition(hits == (measured ? [5,12] : [5]), "Unconfirmed foot lift")
        }
        var pedal = KickCycle()
        var y = 0.9
        let pair = [0.0,-0.006,-0.006,0.012,0,0,0,-0.00235,-0.00235,0.0047]
        for (i,dy) in pair.enumerated() {
            y += dy
            let hit = pedal.step(dy,Double(i)/60,y:y)
            precondition(hit == (i == 3 || i == 9), "Shallow second kick")
        }
    }
    static func checkLateBrake() {
        var stroke = Stroke()
        let pad = Point(x:0.4,y:0.6)
        let path = [0.530,0.550,0.560,0.565,0.567,0.5685]
        for (i,y) in path.enumerated() {
            let hit = stroke.step(Point(x:pad.x,y:y),Double(i)*0.03,pad,Tune.rise)
            precondition((hit != nil) == (i == path.count-1), "Late snare deceleration")
        }
        var hat = Stroke()
        let rise = Tune.rise*0.75*Tune.shortStroke
        let low = Point(x:pad.x,y:pad.y-0.015)
        let high = Point(x:pad.x,y:low.y-rise*0.75)
        _ = hat.step(high,1,pad,rise,hat:true)
        precondition(hat.step(low,1.02,pad,rise,hat:true) == nil)
        precondition(hat.step(low,1.04,pad,rise,hat:true) != nil)
    }
    static func checkHands(_ original: Kit) {
        var kit = original
        let pad = kit.pads[0]
        let raised = Point(x:pad.x,y:pad.y-0.03)
        precondition(kit.process([raised,raised,nil],20).isEmpty)
        let both = kit.process([pad,pad,nil],20.02)
        precondition(both.count == 2 && both.allSatisfy { $0.1 == .snare })
        var history = HandHistory()
        let stray = Point(x:pad.x,y:pad.y-0.16)
        _ = history.align(stray,at:21,anchor:pad,exposure:20.9,updated:false)
        let next = Point(x:pad.x,y:stray.y-0.04)
        let shift = history.align(next,at:21.03,anchor:pad,exposure:21,updated:true)
        precondition(shift.y > 0.08 && shift.y < 0.10)
        // Moving the reference frame across a pad cannot itself produce a note.
        var hand = Stroke()
        let start = Point(x:pad.x,y:pad.y-shift.y)
        _ = hand.step(start,22,pad,Tune.rise)
        hand.translate(shift)
        precondition(hand.step(pad,22.02,pad,Tune.rise) == nil)
        // A small downward patch movement following a lift can be confirmed by Vision.
        let delta = Point(x:0,y:0.025)
        let high = Point(x:pad.x,y:pad.y-0.08)
        for lifted in [false,true] {
            var s = Stroke()
            _ = s.step(lifted ? pad : high,23,pad,Tune.rise)
            _ = s.step(high,23.04,pad,Tune.rise)
            s.translate(delta,wrist:pad)
            let tip = Point(x:pad.x,y:high.y+delta.y+0.005)
            let hit = s.step(tip,23.06,pad,Tune.rise)
            precondition((hit != nil) == lifted, "Wrist confirmation requires a lift")
            precondition(s.step(tip,23.08,pad,Tune.rise) == nil)
        }
    }
    static func checkHat(_ original: Kit) {
        var kit = original
        let pad = kit.pads[1]
        let near = (Tune.nearPad+Tune.hatRange)/2
        let end = Point(x:pad.x,y:pad.y-near)
        let start = Point(x:end.x+0.10,y:end.y-0.025)
        let mid = Point(x:end.x+0.05,y:end.y-0.0125)
        // Same diagonal stroke when registering and playing, with a rapid reversal.
        for registering in [false,true] {
            if registering { kit.reset(true); kit.reset(true) }
            precondition(kit.process([nil,start,nil],12).isEmpty)
            precondition(kit.process([nil,mid,nil],12.02).isEmpty)
            precondition(kit.process([nil,end,nil],12.04).isEmpty)
            let hits = kit.process([nil,mid,nil],12.06)
            precondition(hits.count == 1 && hits[0].1 == .hat)
        }
        // The same tolerance must not leak into snare or horizontal motion.
        var snare = Stroke()
        _ = snare.step(Point(x:end.x,y:start.y),13,pad,Tune.rise)
        precondition(snare.step(end,13.02,pad,Tune.rise) == nil)
        precondition(snare.step(end,13.04,pad,Tune.rise) == nil)
        var across = Stroke()
        _ = across.step(Point(x:start.x,y:end.y),14,pad,Tune.rise,hat:true)
        precondition(across.step(end,14.02,pad,Tune.rise,hat:true) == nil)
        precondition(across.step(end,14.04,pad,Tune.rise,hat:true) == nil)
    }
}
