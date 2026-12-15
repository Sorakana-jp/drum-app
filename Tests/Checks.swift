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
        print("AirDrums checks passed")
    }
}
