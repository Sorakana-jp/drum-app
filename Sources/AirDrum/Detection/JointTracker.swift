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
/// Earlier versions of this tracker tried, in turn: raw speed magnitude
/// (fired on the backswing's own deceleration, before the downward hit
/// even happened); downward-Y-only speed (under-detects swings that
/// travel mostly sideways/inward, e.g. a left hand crossing in to hit a
/// snare near the body's center); and full-2D-speed magnitude with a
/// separate direction check in HitDetector (fixed the backswing miss
/// but a real small up/down wrist bounce — confirmed on-device via
/// screen recording — turned out to fire on BOTH the up stroke and the
/// down stroke, since magnitude alone can't tell a rise-then-reversal
/// on the way up from one on the way down, so 2-3 real taps registered
/// as 4-5 hits).
///
/// A projection-onto-reference-direction fix (tracking straight down)
/// solved that for a motion with real screen-space displacement, but a
/// snare struck by swinging the FOREARM straight out from the body
/// (elbow planted near the torso, barely moving; only the forearm
/// swings) moves the wrist only a small amount in absolute screen
/// coordinates — confirmed on-device via screen recording — which
/// wasn't reliably crossing `strikeSpeedThreshold` at all. See
/// `update(wrist:elbow:time:)` below: when an elbow position is
/// available, this tracks the wrist's motion RELATIVE TO THE ELBOW
/// (the forearm vector) instead of its raw screen position, so a small
/// on-screen wrist displacement from a real forearm swing still reads
/// as a full-scale motion once the (near-stationary) elbow is
/// subtracted out.
///
/// This version instead tracks the full 2D velocity but detects
/// "rise then sharp reversal" on the PROJECTION of velocity onto
/// `referenceDirection` (how fast the joint is moving in that one
/// direction specifically) — not on raw magnitude. Motion opposite to
/// `referenceDirection` projects negative and can never cross the
/// positive `strikeSpeedThreshold`, so an upstroke/backswing is
/// invisible to this tracker by construction, while a swing that's
/// merely at an angle to `referenceDirection` (not exactly opposite)
/// still projects positively and can still trigger. Defaults to
/// straight down; HitDetector.applyAdaptiveThresholds sets it to each
/// pad's own calibrated swing direction once calibration has run.
final class SwingTracker {
    let joint: VNHumanBodyPoseObservation.JointName

    var strikeSpeedThreshold: CGFloat = 0.3
    var stateTimeout: CFTimeInterval = 0.35
    /// How many consecutive frames of DECLINING projected speed after
    /// the peak confirm the hit, instead of waiting for speed to fall
    /// all the way to some fraction of the peak (the older
    /// `reversalRatio` design). That wait was the main source of
    /// perceptible audio latency on snare/hihat — confirmed by the user
    /// on-device, feeling fine on the kick (a slower, longer motion
    /// where the same wait is a smaller fraction of the swing) but
    /// clearly late on fast wrist swings. 2 frames at the camera's
    /// ~30fps is ~60ms of confirmation instead of however long it took
    /// speed to decay to `reversalRatio` of its peak — a real swing's
    /// deceleration after impact is sharp, so 2 straight declining
    /// frames already reliably means "that was the peak", without
    /// waiting out the old debounce window. Keep at least 1 — a single
    /// lower reading can be noise.
    var confirmationFrames: Int = 2
    /// Unit vector; motion is only tracked as a potential strike while
    /// its projection onto this direction is positive. Defaults to
    /// straight down (Vision Y increases upward, so "down" is -Y) per
    /// development_plan.md's "it's fundamentally a downward strike"
    /// framing — set to a calibrated per-pad direction once available.
    var referenceDirection = CGVector(dx: 0, dy: -1)
    private let smoothingAlpha: CGFloat = 0.5

    private enum State {
        case idle
        case rising(peakProjection: CGFloat, peakPosition: CGPoint, peakVelocity: CGVector, peakTime: CFTimeInterval, startedAt: CFTimeInterval)
        case falling(peakProjection: CGFloat, peakPosition: CGPoint, peakVelocity: CGVector, peakTime: CFTimeInterval, startedAt: CFTimeInterval, declineStreak: Int)
    }

    private var state: State = .idle
    private var lastPosition: CGPoint?
    private var lastTime: CFTimeInterval?
    private var smoothedVelocity: CGVector = .zero

    init(joint: VNHumanBodyPoseObservation.JointName) {
        self.joint = joint
    }

    /// Preferred entry point: tracks the wrist's position RELATIVE TO
    /// `elbow` (the forearm vector, elbow subtracted out) rather than
    /// its raw screen position. Falls back to `update(position:time:)`
    /// behavior when `elbow` is nil (joint not visible this frame) by
    /// using the wrist's last-seen relative-to-elbow position as-is —
    /// callers should simply skip frames where the elbow isn't visible
    /// rather than falling back to absolute coordinates, since mixing
    /// the two spaces mid-swing would corrupt the velocity calculation.
    func update(wrist: CGPoint, elbow: CGPoint, time: CFTimeInterval) -> HitCandidate? {
        let relative = CGPoint(x: wrist.x - elbow.x, y: wrist.y - elbow.y)
        guard let candidate = update(position: relative, time: time) else { return nil }
        // Report the hit at the wrist's actual screen position (for
        // on-screen position matching against calibrated pad zones in
        // HitDetector) even though the forearm-relative position drove
        // detection.
        return HitCandidate(joint: candidate.joint, position: wrist, time: candidate.time, peakSpeed: candidate.peakSpeed, direction: candidate.direction)
    }

    /// Lower-level entry point operating directly on whatever 2D point
    /// is passed in (absolute screen position, or elbow-relative — see
    /// `update(wrist:elbow:time:)` above, which is what calibration and
    /// performance actually call). Kept internal-ish but not private so
    /// it can still be unit-tested/reasoned about on its own.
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
        // Signed speed IN the reference direction only — motion against
        // or across that direction yields <= 0 and can't start/extend a
        // `.rising` state below, which is what keeps an upstroke/return
        // from ever registering as its own hit.
        let projectedSpeed = smoothedVelocity.dx * referenceDirection.dx + smoothedVelocity.dy * referenceDirection.dy

        switch state {
        case .idle:
            if projectedSpeed > strikeSpeedThreshold {
                state = .rising(peakProjection: projectedSpeed, peakPosition: position, peakVelocity: smoothedVelocity, peakTime: time, startedAt: time)
            }
            return nil

        case .rising(let peakProjection, let peakPosition, let peakVelocity, let peakTime, let startedAt):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if projectedSpeed >= peakProjection {
                state = .rising(peakProjection: projectedSpeed, peakPosition: position, peakVelocity: smoothedVelocity, peakTime: time, startedAt: startedAt)
            } else {
                state = .falling(peakProjection: peakProjection, peakPosition: peakPosition, peakVelocity: peakVelocity, peakTime: peakTime, startedAt: startedAt, declineStreak: 1)
            }
            return nil

        case .falling(let peakProjection, let peakPosition, let peakVelocity, let peakTime, let startedAt, let declineStreak):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if projectedSpeed > peakProjection {
                state = .rising(peakProjection: projectedSpeed, peakPosition: position, peakVelocity: smoothedVelocity, peakTime: time, startedAt: startedAt)
                return nil
            }
            if declineStreak + 1 >= confirmationFrames {
                state = .idle
                let direction = normalized(peakVelocity)
                return HitCandidate(joint: joint, position: peakPosition, time: peakTime, peakSpeed: peakProjection, direction: direction)
            }
            state = .falling(peakProjection: peakProjection, peakPosition: peakPosition, peakVelocity: peakVelocity, peakTime: peakTime, startedAt: startedAt, declineStreak: declineStreak + 1)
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
