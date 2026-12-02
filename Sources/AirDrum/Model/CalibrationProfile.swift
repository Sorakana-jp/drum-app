import CoreGraphics
import Foundation
import Vision

/// Calibration data for one pad. For a WRIST pad this stores the
/// averaged hit location, the averaged swing DIRECTION (for the
/// direction-similarity check — see HitDetector), and per-person
/// thresholds derived from the spread of the calibration samples (C:
/// adaptive calibration — a drummer with a fast/large swing and one
/// with a small/controlled one shouldn't need the same global
/// threshold). For an ANKLE pad it stores resting/raised Y instead,
/// used by PedalTracker's position-based tap detection.
struct PadCalibration: Codable {
    var jointName: String
    var x: CGFloat
    var y: CGFloat
    var radius: CGFloat

    /// Average normalized swing direction at the moment of impact,
    /// across all calibration samples for this pad. `.zero` for pads
    /// calibrated via PedalTracker (ankles), which don't use direction.
    var directionX: CGFloat
    var directionY: CGFloat
    /// How wide a cone (in degrees around `direction`) counts as "same
    /// direction" during play. Derived from how consistent the
    /// calibration swings were — a drummer who hit the same way every
    /// time gets a tighter cone; one with more natural variation gets a
    /// looser one. Always at least a sane minimum so a single very
    /// consistent sample doesn't make the cone unreasonably narrow.
    var directionToleranceDegrees: CGFloat
    /// Per-person speed threshold for SwingTracker, derived from the
    /// calibration samples' own peak speeds (a fraction of the median
    /// observed speed) rather than one fixed global constant.
    var speedThreshold: CGFloat

    /// Ankle-only: resting (foot down) and raised (foot lifted) Y
    /// positions, for PedalTracker. `0` for wrist pads.
    var restingY: CGFloat
    var raisedY: CGFloat

    /// Ankle-only (approach "A" — see FootROIAnalyzer/FootLiftTracker):
    /// this person's calibrated RESTING camera-image appearance around
    /// the ankle, and how much their own calibration taps deviated from
    /// it. `0` for wrist pads.
    var restingLuma: CGFloat
    var restingEdgeEnergy: CGFloat
    var liftDeviationThreshold: CGFloat

    var location: CGPoint { CGPoint(x: x, y: y) }
    var direction: CGVector { CGVector(dx: directionX, dy: directionY) }
    var joint: VNHumanBodyPoseObservation.JointName { VNHumanBodyPoseObservation.JointName(stringValue: jointName) }

    init(
        jointName: VNHumanBodyPoseObservation.JointName,
        location: CGPoint,
        radius: CGFloat,
        direction: CGVector = .zero,
        directionToleranceDegrees: CGFloat = 45,
        speedThreshold: CGFloat = 0.3,
        restingY: CGFloat = 0,
        raisedY: CGFloat = 0,
        restingLuma: CGFloat = 0,
        restingEdgeEnergy: CGFloat = 0,
        liftDeviationThreshold: CGFloat = 12
    ) {
        self.jointName = jointName.stringValue
        self.x = location.x
        self.y = location.y
        self.radius = radius
        self.directionX = direction.dx
        self.directionY = direction.dy
        self.directionToleranceDegrees = directionToleranceDegrees
        self.speedThreshold = speedThreshold
        self.restingY = restingY
        self.raisedY = raisedY
        self.restingLuma = restingLuma
        self.restingEdgeEnergy = restingEdgeEnergy
        self.liftDeviationThreshold = liftDeviationThreshold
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
