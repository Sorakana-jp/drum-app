import CoreGraphics
import QuartzCore
import Vision

/// A confirmed "hit" instant for a single tracked joint. `direction` is
/// the normalized movement direction at the moment of peak speed, so
/// callers can compare it against a calibrated swing direction instead
/// of assuming "downward" is the only valid strike (a cross-body swing,
/// e.g. a left hand hitting a snare set up toward the body's center, can
/// have very little downward component while still being a clear hit).
struct HitCandidate {
    let joint: VNHumanBodyPoseObservation.JointName
    let position: CGPoint
    let time: CFTimeInterval
    let peakSpeed: CGFloat
    let direction: CGVector
}

/// Per-joint velocity-based swing/strike detector for WRIST joints.
///
/// Earlier versions of this tracker either used raw speed magnitude
/// (which fired on the backswing's own deceleration, before the downward
/// hit even happened) or downward-only speed (which under-detects swings
/// that travel mostly sideways/inward, like a left hand crossing in to
/// hit a snare near the body's center). This version tracks the full 2D
/// velocity, detects "rise then sharp reversal" on its MAGNITUDE (so any
/// direction of swing can trigger), and reports the swing's direction
/// alongside the candidate. `HitDetector` then checks that direction
/// against each pad's calibrated swing direction (see `PadCalibration`)
/// instead of assuming "down" — this is what actually tells a real
/// strike apart from an idle hand wobble, now that direction isn't
/// hardcoded here.
final class SwingTracker {
    let joint: VNHumanBodyPoseObservation.JointName

    var strikeSpeedThreshold: CGFloat = 0.3
    var reversalRatio: CGFloat = 0.6
    var stateTimeout: CFTimeInterval = 0.35
    private let smoothingAlpha: CGFloat = 0.5

    private enum State {
        case idle
        case rising(peakSpeed: CGFloat, peakPosition: CGPoint, peakVelocity: CGVector, peakTime: CFTimeInterval, startedAt: CFTimeInterval)
        case falling(peakSpeed: CGFloat, peakPosition: CGPoint, peakVelocity: CGVector, peakTime: CFTimeInterval, startedAt: CFTimeInterval)
    }

    private var state: State = .idle
    private var lastPosition: CGPoint?
    private var lastTime: CFTimeInterval?
    private var smoothedVelocity: CGVector = .zero
    private var smoothedSpeed: CGFloat = 0

    init(joint: VNHumanBodyPoseObservation.JointName) {
        self.joint = joint
    }

    func update(position: CGPoint, time: CFTimeInterval) -> HitCandidate? {
        defer {
            lastPosition = position
            lastTime = time
        }

        guard let previousPosition = lastPosition, let previousTime = lastTime else {
            return nil
        }

        let dt = time - previousTime
        guard dt > 0.001 else { return nil }

        let instantVelocity = CGVector(
            dx: (position.x - previousPosition.x) / CGFloat(dt),
            dy: (position.y - previousPosition.y) / CGFloat(dt)
        )
        smoothedVelocity = CGVector(
            dx: smoothingAlpha * instantVelocity.dx + (1 - smoothingAlpha) * smoothedVelocity.dx,
            dy: smoothingAlpha * instantVelocity.dy + (1 - smoothingAlpha) * smoothedVelocity.dy
        )
        smoothedSpeed = sqrt(smoothedVelocity.dx * smoothedVelocity.dx + smoothedVelocity.dy * smoothedVelocity.dy)

        switch state {
        case .idle:
            if smoothedSpeed > strikeSpeedThreshold {
                state = .rising(peakSpeed: smoothedSpeed, peakPosition: position, peakVelocity: smoothedVelocity, peakTime: time, startedAt: time)
            }
            return nil

        case .rising(let peakSpeed, let peakPosition, let peakVelocity, let peakTime, let startedAt):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if smoothedSpeed >= peakSpeed {
                state = .rising(peakSpeed: smoothedSpeed, peakPosition: position, peakVelocity: smoothedVelocity, peakTime: time, startedAt: startedAt)
            } else {
                state = .falling(peakSpeed: peakSpeed, peakPosition: peakPosition, peakVelocity: peakVelocity, peakTime: peakTime, startedAt: startedAt)
            }
            return nil

        case .falling(let peakSpeed, let peakPosition, let peakVelocity, let peakTime, let startedAt):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if smoothedSpeed > peakSpeed {
                state = .rising(peakSpeed: smoothedSpeed, peakPosition: position, peakVelocity: smoothedVelocity, peakTime: time, startedAt: startedAt)
                return nil
            }
            if smoothedSpeed <= peakSpeed * reversalRatio {
                state = .idle
                let direction = normalized(peakVelocity)
                return HitCandidate(joint: joint, position: peakPosition, time: peakTime, peakSpeed: peakSpeed, direction: direction)
            }
            return nil
        }
    }

    private func normalized(_ vector: CGVector) -> CGVector {
        let length = sqrt(vector.dx * vector.dx + vector.dy * vector.dy)
        guard length > 0.0001 else { return .zero }
        return CGVector(dx: vector.dx / length, dy: vector.dy / length)
    }
}

/// Position-based tap detector for ANKLE joints (kick / hihat pedal).
///
/// A seated pedal tap pivots mostly at the toe/forefoot, which Vision's
/// body-pose joint set doesn't expose directly — the ANKLE joint itself
/// moves only a little, too little for a velocity-peak detector to see
/// reliably (as seen on-device: kicks went almost entirely undetected).
/// Position range is much more robust here: the calibration step records
/// the ankle's RESTING (down) height and its RAISED height, and this
/// tracker just watches for the ankle traveling from "up" back to near
/// "resting" — i.e. it detects the TAP LANDING directly, from where the
/// foot actually is, rather than from how fast it's moving.
final class PedalTracker {
    let joint: VNHumanBodyPoseObservation.JointName

    /// Calibrated per pad in HitDetector before each profile is used.
    var restingY: CGFloat = 0
    var raisedY: CGFloat = 0
    /// Fraction of the raised->resting travel that counts as "lifted"
    /// before a return counts as a tap (avoids firing on tiny jitter
    /// around the resting position).
    var liftFraction: CGFloat = 0.35
    /// Fraction of the way back down (from the lifted point) that counts
    /// as "landed" — doesn't need to be 100% of the way to restingY,
    /// since real taps often don't return to the exact calibrated rest.
    var landFraction: CGFloat = 0.6

    private enum State {
        case resting
        case lifted(peakLift: CGFloat)
    }

    private var state: State = .resting

    init(joint: VNHumanBodyPoseObservation.JointName) {
        self.joint = joint
    }

    /// `travelRange` is `restingY - raisedY` (positive, since Vision's Y
    /// increases upward and raised > resting). Guards against a
    /// degenerate (near-zero) calibrated range.
    private var travelRange: CGFloat { max(restingY - raisedY, 0.01) }

    func update(position: CGPoint, time: CFTimeInterval) -> HitCandidate? {
        // How far UP from resting the foot currently is, as a fraction
        // of the calibrated travel range (0 = at rest, 1 = fully raised).
        let lift = (position.y - restingY) / travelRange

        switch state {
        case .resting:
            if lift >= liftFraction {
                state = .lifted(peakLift: lift)
            }
            return nil

        case .lifted(let peakLift):
            if lift > peakLift {
                state = .lifted(peakLift: lift)
                return nil
            }
            // Landed: fell back from the peak lift to near resting again.
            if lift <= peakLift * (1 - landFraction) {
                state = .resting
                return HitCandidate(joint: joint, position: position, time: time, peakSpeed: peakLift, direction: CGVector(dx: 0, dy: -1))
            }
            return nil
        }
    }
}

/// Image-feature-based tap detector for ANKLE joints — approach "A".
/// Complements (and is intended to supersede, once validated)
/// `PedalTracker` for motions like "heel down, toes up" that pivot at
/// the forefoot and barely move the ANKLE JOINT's own coordinates (see
/// FootROIAnalyzer.swift for why coordinate tracking misses this). This
/// tracker instead watches how much the CAMERA IMAGE around the ankle
/// changes from a calibrated resting appearance, since lifting the toes
/// swings the sole of the foot into view right there — a real, large
/// local image change regardless of whether the ankle's coordinates
/// moved.
final class FootLiftTracker {
    let joint: VNHumanBodyPoseObservation.JointName

    /// Calibrated resting-appearance baseline (set from averaged
    /// calibration samples, analogous to PedalTracker.restingY).
    var restingLuma: CGFloat = 0
    var restingEdgeEnergy: CGFloat = 0
    /// How different from resting (in the same units FootROIAnalyzer
    /// produces) counts as "lifted". Calibrated per-person from how much
    /// the user's own samples actually differed from their resting
    /// frame — see HitDetector.applyAdaptiveThresholds.
    var liftThreshold: CGFloat = 12
    /// Fraction of the peak deviation that counts as "returned" before
    /// counting a landed tap.
    var landFraction: CGFloat = 0.5

    private enum State {
        case resting
        case lifted(peakDeviation: CGFloat)
    }

    private var state: State = .resting

    init(joint: VNHumanBodyPoseObservation.JointName) {
        self.joint = joint
    }

    /// Combines luma and edge-energy deviation into one scalar "how
    /// different does this look from resting" score.
    func deviation(for features: FootROIAnalyzer.Features) -> CGFloat {
        abs(features.meanLuma - restingLuma) + abs(features.edgeEnergy - restingEdgeEnergy) * 2
    }

    func update(features: FootROIAnalyzer.Features, position: CGPoint, time: CFTimeInterval) -> HitCandidate? {
        let currentDeviation = deviation(for: features)

        switch state {
        case .resting:
            if currentDeviation >= liftThreshold {
                state = .lifted(peakDeviation: currentDeviation)
            }
            return nil

        case .lifted(let peakDeviation):
            if currentDeviation > peakDeviation {
                state = .lifted(peakDeviation: currentDeviation)
                return nil
            }
            if currentDeviation <= peakDeviation * (1 - landFraction) {
                state = .resting
                return HitCandidate(joint: joint, position: position, time: time, peakSpeed: peakDeviation, direction: CGVector(dx: 0, dy: -1))
            }
            return nil
        }
    }
}
