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
        checkHatTiming()
        checkShortHat()
        checkSnareTiming()
        checkSnareSettling()
        precondition(Tune.audioLead(0.002) == 0.0015)
        precondition(Tune.audioLead(0) == 0.002)
        precondition(Tune.audioLead(0.003) == 0.002)
        precondition(Tune.audioLead(0.010) == 0.005)
        checkFastKick()
        checkPedalPair()
        checkShallowKick()
        checkCaptureIntervals(kit)
        checkExpandedKit()
        checkRideReturn()
        checkHandRecovery()
        checkLateBrake()
        checkWristReturn()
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
    static func checkCaptureIntervals(_ original: Kit) {
        let short = 1.0/120, normal = 1.0/60
        precondition(PedalInterval.action(short,fast:true) == .wait)
        precondition(PedalInterval.action(short,fast:false) == .measure)
        precondition(PedalInterval.action(normal,fast:true) == .measure)
        precondition(PedalInterval.action(3*short,fast:true) == .measure)
        precondition(PedalInterval.action(Tune.maxGap,fast:true) == .reset)
        precondition(PedalInterval.action(0,fast:true) == .reset)
        for fast in [false,true] {
            var kit = original
            kit.reset(false)
            let foot = kit.pads[2]
            let up = kit.pads.prefix(2).map { Point(x:$0.x,y:$0.y-0.025) }
            let tick = fast ? short : normal
            let strideCount = fast ? 2 : 1
            for base in [20.0,20.15] {
                let travel = [0.0,-0.003,-0.003,0.002,0.003]
                var anchor = base
                for j in 0...(4*strideCount) {
                    let t = base+Double(j)*tick
                    let wait = j > 0 && PedalInterval.action(t-anchor,fast:fast) == .wait
                    if !wait { anchor = t }
                    let delta: Double? = wait ? nil : travel[j/strideCount]
                    let final = j == 4*strideCount
                    let tracks = final ? kit.pads : [up[0],up[1],foot]
                    let hits = kit.process(tracks,t,kickDelta:delta,pedalWaiting:wait)
                    precondition(hits.count == (final ? 3 : 0))
                    if wait { precondition(!kit.kick.held && kit.kick.last == anchor) }
                }
            }
            precondition(kit.counts == [2,2,2])
        }
        // Both hands still fire on an intervening frame, independently of the pedal.
        var kit = original
        kit.reset(false)
        let handsUp = kit.pads.map { Point(x:$0.x,y:$0.y-0.025) }
        precondition(kit.process(handsUp,30).isEmpty)
        precondition(kit.process(kit.pads,30+short,pedalWaiting:true).count == 2)
        precondition(kit.counts == [1,1,0])
    }
    static func checkRideReturn() {
        let pad = Point(x:0.70,y:0.55)
        let rise = Tune.rise * 1.25 * Tune.shortStroke
        func returns(_ x: Double, ride: Bool = true, initial: Bool = true, wait: Int = 0) -> Bool {
            var stroke = Stroke()
            func sample(_ x: Double, _ y: Double, _ t: Double) -> Bool {
                stroke.step(Point(x:x,y:y),t,pad,rise,cymbal:true,ride:ride) != nil
            }
            precondition(!sample(x,0.515,0))
            if initial { precondition(sample(x,0.55,0.02)) }
            precondition(!sample(x,0.51,0.08))
            for j in 0...wait { precondition(!sample(x,0.495,0.14+Double(j)*0.08)) }
            let t = 0.14+Double(wait)*0.08
            precondition(!sample(x+0.03,0.5045,t+0.03))
            let hit = sample(x+0.03,0.5045,t+0.06)
            precondition(!sample(x+0.03,0.5045,t+0.08))
            return hit
        }
        precondition(returns(0.70))
        precondition(!returns(0.78) && !returns(0.70,ride:false))
        precondition(!returns(0.70,initial:false) && !returns(0.70,wait:8))
    }

    static func checkExpandedKit() {
        let sn = Point(x:0.40,y:0.58), hh = Point(x:0.38,y:0.44), kd = Point(x:0.62,y:0.86)
        func up(_ p: Point) -> Point { Point(x:p.x,y:p.y-0.04) }
        var kit = Kit(expanded:true)
        kit.pads = [sn,hh,kd]
        let crash = Point(x:0.38,y:0.35), ride = Point(x:0.68,y:0.475)
        let side = Point(x:0.18,y:0.44)
        let original = Cymbals(snare:sn,hat:hh,crash:side,ride:ride)
        precondition(original.target(side) == .crash && original.target(hh) == nil)
        precondition(!kit.playing && kit.stage == 4)
        var t = 0.0
        for point in [crash,ride] {
            for _ in 0..<3 {
                _ = kit.process([up(point),nil,kd],t)
                _ = kit.process([point,nil,kd],t+0.02)
                precondition(kit.process([point,nil,kd],t+0.04).count == 1)
                t += 0.10
            }
        }
        precondition(kit.registeringToe && kit.stage == 6 && kit.visiblePads.count == 5)
        let floor = Array(repeating:30,count:30), lifted = Array(repeating:100,count:30)
        for (step,image) in [floor,lifted,floor,lifted,floor].enumerated() {
            for j in 0..<32 {
                let motion: Double = j < 2 && step > 0 ? (image == lifted ? -0.003 : 0.003) : 0
                precondition(kit.process([nil,nil,kd],t,hatDelta:motion,toeImage:image).isEmpty)
                t += 0.02
            }
            if step < 4 { precondition(!kit.playing) }
            if step == 0 || step == 2 {
                for _ in 0..<40 {
                    _ = kit.process([nil,nil,kd],t,hatDelta:0,toeImage:floor)
                    t += 0.02
                }
                precondition(kit.toe.phase == .lift)
            }
        }
        precondition(kit.playing && kit.stage == 3)
        kit.reset(false)
        var sweep = kit
        let edge = Point(x:0.49,y:crash.y)
        precondition(sweep.cymbals?.target(edge) == nil)
        precondition(sweep.cymbals?.target(edge,continuingCrash:true) == .crash)
        let tight = Cymbals(snare:sn,hat:hh,crash:crash,ride:Point(x:0.51,y:0.40))
        precondition(tight.target(edge,continuingCrash:true) == .ride)
        var diagonal = kit
        precondition(diagonal.process([Point(x:0.46,y:0.31),nil,kd],1).isEmpty)
        precondition(diagonal.process([edge,nil,kd],1.03).map { $0.1 } == [.crash])
        precondition(sweep.process([up(crash),nil,kd],1).isEmpty)
        precondition(sweep.process([crash,nil,kd],1.02).map { $0.1 } == [.crash])
        precondition(sweep.process([up(hh),up(hh),kd],1.08).isEmpty)
        // The other hand remains free to hit the hat during the follow-through.
        let single = sweep.process([hh,hh,kd],1.12)
        precondition(single.count == 1 && single[0].0 == 1 && single[0].1 == .hat)
        precondition(sweep.process([up(hh),nil,kd],1.16).isEmpty)
        precondition(sweep.process([hh,nil,kd],1.20).map { $0.1 } == [.hat])
        var four = kit
        let raised = [up(sn),up(hh),kd]
        _ = four.process(raised,5,kickDelta:0,toeImage:lifted)
        _ = four.process(raised,5.02,kickDelta:-0.003,toeImage:lifted)
        _ = four.process(raised,5.04,kickDelta:-0.003,toeImage:lifted)
        precondition(four.hatPedal.open)
        let chord = four.process([sn,hh,kd],5.06,kickDelta:0.004,hatWaiting:true,toeImage:floor)
        precondition(chord.map { $0.1 } == [.snare,.hat,.kick] && !four.hatPedal.open)
        precondition(kit.cymbals?.target(crash) == .crash && kit.cymbals?.target(ride) == .ride)
        precondition(kit.cymbals?.target(sn) == nil && kit.cymbals?.target(up(hh)) == nil)
        precondition(kit.cymbals?.target(hh) == nil)
        var skim = Stroke()
        for y in [0.355,0.37,0.37] {
            let time = skim.time+0.02
            precondition(skim.step(Point(x:0.38,y:y),time,crash,0.011,cymbal:true,overhead:true) == nil)
        }
        let high = [up(crash),up(ride),kd]
        precondition(kit.process(high,1,kickDelta:0,hatDelta:0).isEmpty)
        precondition(kit.process(high,1.02,kickDelta:-0.003,hatDelta:-0.003).isEmpty)
        precondition(kit.process(high,1.04,kickDelta:-0.003,hatDelta:-0.003).isEmpty)
        precondition(kit.hatPedal.open)
        let hit = kit.process([crash,ride,kd],1.06,kickDelta:0.004,hatWaiting:true)
        precondition(hit.map { $0.1 } == [.crash,.ride,.kick] && kit.hatPedal.open)
        precondition(kit.counts == [0,0,1,1,1])
        precondition(kit.process([up(sn),up(hh),kd],1.11,kickDelta:0,hatDelta:0).isEmpty)
        let closed = kit.process([sn,hh,kd],1.16,kickDelta:0,hatDelta:0.004)
        precondition(!kit.hatPedal.open && closed.map { $0.1 } == [.snare,.hat])
        precondition(kit.counts == [1,1,1,1,1])
        for fps in [60.0,120.0] {
            kit.reset(false)
            precondition(kit.process(high,1).isEmpty)
            let near = [Point(x:crash.x,y:crash.y-0.01),Point(x:ride.x,y:ride.y-0.01),kd]
            let together = kit.process(near,1+1/fps)
            precondition(together.map { $0.1 } == [.crash,.ride])
            precondition(kit.process([crash,ride,kd],1+2/fps).isEmpty)
        }
        kit.reset(true)
        precondition(kit.registeringToe)
        kit.reset(true)
        precondition(!kit.playing && kit.index == 4 && kit.visiblePads.count == 4)
        precondition(kit.expanded && kit.counts == [0,0,0,0,0])

        var pedal = HatPedal()
        pedal.step(0,2)
        pedal.step(-0.008,2.02)
        pedal.step(0.008,2.04)
        precondition(!pedal.open)
        pedal.step(-0.003,2.06); pedal.step(-0.003,2.08)
        for i in 1...120 { pedal.step(0,2.08+Double(i)/60) }
        precondition(pedal.open)
        pedal.step(nil,4.1)
        precondition(!pedal.open)
        pedal.step(-0.0025,4.12); pedal.step(-0.0025,4.14)
        precondition(pedal.open)
        pedal.step(1.0/1280,4.16); pedal.step(1.0/1280,4.18); pedal.step(2.0/1280,4.20)
        precondition(!pedal.open)
    }
    static func checkHandRecovery() {
        for lift in [false,true] {
            var registration = Stroke()
            let trace = [lift ? 0.55 : 0.52,0.52,0.524,0.530,0.530]
            for (i,y) in trace.enumerated() {
                let hit = registration.step(Point(x:0.4,y:y),Double(i)/120,nil,Tune.rise*1.25)
                precondition((hit != nil) == (lift && i == 4))
            }
        }
        let pad = Point(x:0.4,y:0.58)
        for expanded in [false,true] {
            var sn = Stroke()
            func sample(_ y: Double, _ t: Double) -> Bool {
                sn.step(Point(x:0.4,y:y),t,pad,0.011,expanded:expanded) != nil
            }
            precondition(!sample(0.53,1) && sample(0.58,1.02))
            for j in 1...6 {
                let t = 1.02+Double(j)*0.05
                sn.translate(Point(x:0,y:0),wrist:pad,exposure:t-0.03,expanded:expanded)
                precondition(!sample(0.58,t))
            }
            sn.translate(Point(x:0,y:-0.012),wrist:Point(x:0.4,y:0.555),exposure:1.32,expanded:expanded)
            precondition(!sample(0.568,1.35) && !sample(0.573,1.36))
            precondition(sample(0.578,1.37) == expanded)
            precondition(!sample(0.582,1.38))
            var hh = Stroke()
            func hat(_ x: Double, _ y: Double, _ t: Double) -> Bool {
                hh.step(Point(x:x,y:y),t,Point(x:0.40,y:0.44),0.0065,hat:true,expanded:expanded) != nil
            }
            precondition(!hat(0.4,0.41,2) && hat(0.4,0.44,2.02))
            precondition(!hat(0.4,0.389,2.11) && !hat(0.4,0.389,2.17))
            precondition(!hat(0.394,0.393,2.19) && !hat(0.387,0.398,2.21))
            precondition(hat(0.387,0.398,2.23) == expanded)
            precondition(!hat(0.387,0.398,2.25))
        }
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
        var pedal = KickCycle()
        let lift = Tune.kickLift*1.2
        let motion: [Double] = [0,-lift/2,-lift/2,lift,0,0,0,0,0,-lift,0,lift]
        for (i,dy) in motion.enumerated() {
            let hit = pedal.step(dy,Double(i)/60)
            precondition(hit == (i == 3 || i == 11))
        }
        // A change of the displayed foot coordinate no longer supplies missing travel.
        var normal = KickCycle()
        let half = 0.014
        _ = normal.step(nil,0)
        _ = normal.step(-half,0.02)
        _ = normal.step(-half,0.04)
        precondition(!normal.step(half,0.06), "Kick fired at half travel")
        precondition(normal.step(half,0.08), "Kick missed full return")
    }
    static func checkPedalPair() {
        var pedal = KickCycle()
        let small = Tune.kickPairLift*1.1
        let first = Tune.kickLift*1.4
        let steps: [Double] = [0,-first/2,-first/2,first,0,0,0,-small/2,-small/2,small,0,0]
        var hits = [Int]()
        for (i,dy) in steps.enumerated() {
            if pedal.step(dy,Double(i)/60) { hits.append(i) }
        }
        precondition(hits == [3,9], "Expected one kick per lift in a quick pair")
        var noise = KickCycle()
        let trace = [0.0,-0.004,-0.005,0.001,0,0,0,0,0.004]
        for (i,dy) in trace.enumerated() {
            precondition(!noise.step(dy,Double(i)*0.04), "Stale foot movement")
        }
    }
    static func checkShallowKick() {
        precondition(PedalFlow.consensus([-12,0,0]).pixels == 0)
        precondition(PedalFlow.consensus([-5,-5,-6,4,4]).pixels == 0)
        precondition(PedalFlow.consensus([3,4,20,-1]).pixels == 4)
        precondition(PedalFlow.consensus([-7,-4,-3,-2]).pixels == -3.5)
        // One noisy column moving through a full stroke must not sound.
        for moving in [false,true] {
            var pedal = KickCycle()
            let pixels = [0,-3,-3,0,2,3,2,0,0,-3,-3,0,5]
            for (i,dy) in pixels.enumerated() {
                let columns = moving ? [dy,dy,dy,0] : [dy,0,0,0]
                let hit = pedal.step(PedalFlow.consensus(columns).pixels/1280,Double(i)/60)
                precondition(hit == (moving && (i == 5 || i == 12)))
            }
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
    static func checkWristReturn() {
        let pad = Point(x:0.32,y:0.627)
        let high = Point(x:pad.x,y:0.54)
        let wrist = Point(x:pad.x,y:0.58)
        let shift = Point(x:0,y:0.023)
        for fresh in [false,true] {
            var s = Stroke()
            _ = s.step(pad,1,pad,Tune.rise)
            s.translate(Point(x:0,y:0),wrist:high,exposure:1.01)
            _ = s.step(high,1.04,pad,Tune.rise)
            s.translate(shift,wrist:wrist,exposure:fresh ? 1.11 : 1.01)
            let tip = high.shifted(shift)
            precondition((s.step(tip,1.14,pad,Tune.rise) != nil) == fresh)
            precondition(s.step(tip,1.16,pad,Tune.rise) == nil)
        }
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
    static func checkShortHat() {
        let pad = Point(x:0.32,y:0.46)
        let rise = Tune.rise*0.75*Tune.shortStroke
        for mode in ["tap","wrist","shiftOnly","stale","noLift","wrongPad"] {
            var s = Stroke()
            func sample(_ y: Double, _ t: Double) -> Bool {
                s.step(Point(x:pad.x,y:y),t,pad,rise,hat:true) != nil
            }
            precondition(!sample(0.43,1))
            let first = s.step(pad,1.02,pad,rise,hat:mode != "wrongPad")
            precondition(first != nil)
            let high = mode == "noLift" ? 0.451 : 0.438
            precondition(!sample(high,1.10))
            s.translate(Point(x:0,y:0),wrist:Point(x:pad.x,y:high),exposure:1.12)
            precondition(!sample(high,1.16))
            let dy = mode == "shiftOnly" ? 0.0 : (mode == "tap" ? 0.003 : 0.0016)
            precondition(!sample(high+dy,1.18))
            let shift = mode == "tap" ? 0.0 : 0.004
            s.translate(Point(x:0,y:shift),wrist:Point(x:pad.x,y:high+0.014),
                        exposure:mode == "stale" ? 1.12 : 1.19)
            let end = high+dy+shift
            precondition(sample(end,1.20) == (mode == "tap" || mode == "wrist"))
            precondition(!sample(end,1.22))
        }
    }
    static func checkSnareSettling() {
        let pad = Point(x:0.32,y:0.59)
        let rise = Tune.rise*1.25*Tune.shortStroke
        var hand = Stroke()
        func hit(_ y: Double, _ t: Double) -> Bool {
            hand.step(Point(x:pad.x,y:y),t,pad,rise) != nil
        }
        precondition(!hit(0.54,1))
        precondition(hit(0.59,1.02))
        precondition(!hit(0.55,1.10))
        // The same gentle descent is legitimate on the other hand.
        var other = Stroke()
        _ = other.step(Point(x:pad.x,y:0.55),1.10,pad,rise)
        let drift = [0.554,0.558,0.562,0.566,0.566]
        for (i,y) in drift.enumerated() {
            let t = 1.12+Double(i)*0.02
            precondition(!hit(y,t), "Resting hand retriggered the snare")
            let second = other.step(Point(x:pad.x,y:y),t,pad,rise)
            precondition((second != nil) == (i == drift.count-1))
        }
        precondition(hand.reason == "settle")
        precondition(hit(0.59,1.22), "Fast follow-up was blocked")
        precondition(!hit(0.56,1.30))
        for i in 1...14 { precondition(!hit(0.56,1.30+Double(i)*0.05)) }
        precondition(!hit(0.564,2.02))
        precondition(!hit(0.568,2.04))
        precondition(!hit(0.572,2.06))
        precondition(hit(0.572,2.08), "Soft playing did not resume")
    }
    static func checkSnareTiming() {
        let pad = Point(x:0.32,y:0.58)
        for fast in [true,false] {
            var s = Stroke()
            func sample(_ y: Double, _ t: Double) -> Bool {
                s.step(Point(x:pad.x,y:y),t,pad,Tune.rise) != nil
            }
            precondition(!sample(0.53,1))
            precondition(sample(0.58,1.02))
            precondition(!sample(0.53,1.10))
            precondition(!sample(fast ? 0.546 : 0.534,1.12))
            precondition(sample(0.562,1.14) == fast)
            precondition(sample(0.58,1.16) != fast)
        }
    }
    static func checkHatTiming() {
        let pad = Point(x:0.4,y:0.5)
        let rise = Tune.rise*0.75*Tune.shortStroke
        // The same approach must wait for the plane on a first hit, after
        // a gap, or when the previous frame showed no downward motion.
        for mode in ["repeat","first","pause","stationary","sideways","gap"] {
            var stroke = Stroke()
            func sample(_ y: Double, _ t: Double, x: Double = 0.4) -> Bool {
                stroke.step(Point(x:x,y:y),t,pad,rise,hat:true) != nil
            }
            if mode != "first" {
                precondition(!sample(0.47,1))
                precondition(sample(0.50,1.02))
            }
            let start = mode == "pause" ? 1.6 : 1.10
            precondition(!sample(0.468,start))
            precondition(!sample(mode == "stationary" ? 0.468 : 0.475,start+0.02))
            let at = start + (mode == "gap" ? 0.055 : 0.04)
            let predicted = sample(0.489,at,x:mode == "sideways" ? 0.43 : 0.4)
            precondition(predicted == (mode == "repeat"))
            precondition(sample(0.50,at+0.02) != predicted, "One hit per descent")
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
        // A brief sideways jump should not rearm the same hand mid-swing.
        var swing = Stroke()
        let trace = [(0.40,0.47),(0.40,0.50),(0.40,0.52),(0.375,0.513),
                     (0.375,0.529),(0.375,0.538),(0.375,0.538)]
        for (i,p) in trace.enumerated() {
            let hit = swing.step(Point(x:p.0,y:p.1),15+Double(i)/60,pad,Tune.rise*0.75,hat:true)
            precondition((hit != nil) == (i == 1))
        }
        var across = Stroke()
        _ = across.step(Point(x:start.x,y:end.y),14,pad,Tune.rise,hat:true)
        precondition(across.step(end,14.02,pad,Tune.rise,hat:true) == nil)
        precondition(across.step(end,14.04,pad,Tune.rise,hat:true) == nil)
    }
}
