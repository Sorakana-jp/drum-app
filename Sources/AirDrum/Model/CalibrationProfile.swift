import CoreGraphics
import Foundation
import Vision

struct PadCalibration: Codable {
    var jointName: String
    var x: CGFloat
    var y: CGFloat
    var radius: CGFloat

    var location: CGPoint { CGPoint(x: x, y: y) }
    var joint: VNHumanBodyPoseObservation.JointName { VNHumanBodyPoseObservation.JointName(stringValue: jointName) }

    init(jointName: VNHumanBodyPoseObservation.JointName, location: CGPoint, radius: CGFloat) {
        self.jointName = jointName.stringValue
        self.x = location.x
        self.y = location.y
        self.radius = radius
    }
}

struct CalibrationProfile: Codable, Identifiable {
    var id: String
    var createdAt: Date
    var pads: [String: PadCalibration]

    func calibration(for pad: DrumPad) -> PadCalibration? {
        pads[pad.rawValue]
    }
}
