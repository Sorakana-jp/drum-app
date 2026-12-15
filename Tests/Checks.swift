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
        precondition(kit.process(up,7).isEmpty)
        precondition(kit.process(kit.pads,7.03).count == 3)
        precondition(kit.process(kit.pads,7.05).isEmpty)
        precondition(kit.process(up,7.08).isEmpty)
        precondition(kit.process(kit.pads,7.14).count == 3)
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
        let foot = Point(x:0.7,y:0.9)
        kit.samples = Array(repeating:foot,count:Tune.targets[2]-1)
        precondition(kit.process([nil,nil,up[2]],10).isEmpty)
        precondition(kit.process([nil,nil,foot],10.02).isEmpty)
        precondition(kit.process([nil,nil,foot],10.04).count == 1)
        precondition(kit.playing && !kit.strokes[2].armed)
        precondition(kit.process([nil,nil,foot],10.08).isEmpty)
        // Independent hands may alternate on the same pad inside one debounce interval.
        precondition(kit.process([up[0],up[0],nil],11).isEmpty)
        precondition(kit.process([seat,up[0],nil],11.02).count == 1)
        precondition(kit.process([seat,seat,nil],11.05).count == 1)
        precondition(kit.counts == [2,0,0])
        print("AirDrums checks passed")
    }
}
