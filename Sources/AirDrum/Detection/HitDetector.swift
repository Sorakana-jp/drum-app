import CoreGraphics
import CoreVideo
import QuartzCore
import Vision

struct HitEvent {
    let pad: DrumPad
    let time: CFTimeInterval
    let peakSpeed: CGFloat
    let position: CGPoint
}

/// Owns one tracker per tracked joint — a `SwingTracker` for wrists
/// (velocity-peak + direction, see JointTracker.swift) and a
/// `FootLiftTracker` for ankles (image-feature-based tap detection,
/// approach "A" — see FootROIAnalyzer.swift) — turns raw pose frames
/// into `HitCandidate`s, and (during play) matches those candidates
/// against a calibration profile's pad zones AND swing direction,
/// honoring a short per-pad cooldown so a single swing cannot
/// double-trigger.
///
/// Ankles use image features rather than joint coordinates because a
/// real seated pedal tap (heel down, toes up) pivots at the forefoot —
/// confirmed on-device that the ANKLE joint's own 2D position barely
/// moves during this motion, so a coordinate-based tracker
/// (the earlier PedalTracker) couldn't see it at all. Lifting the toes
/// swings the sole of the foot into view right around the ankle, which
/// IS a large local image change, so FootROIAnalyzer samples that
/// region of the camera frame directly instead of relying on the
/// joint's coordinates.
final class HitDetector {
    private var swingTrackers: [VNHumanBodyPoseObservation.JointName: SwingTracker] = [:]
    private var footLiftTrackers: [VNHumanBodyPoseObservation.JointName: FootLiftTracker] = [:]
    private let footROIAnalyzer = FootROIAnalyzer()
    private var lastFireTime: [DrumPad: CFTimeInterval] = [:]
    private let cooldown: CFTimeInterval = 0.12

    private let wristJoints: [VNHumanBodyPoseObservation.JointName] = [.rightWrist, .leftWrist]
    private let ankleJoints: [VNHumanBodyPoseObservation.JointName] = [.rightAnkle, .leftAnkle]

    /// Which elbow each wrist's swing is tracked relative to — see
    /// SwingTracker.update(wrist:elbow:time:). The elbow stays much
    /// closer to the torso than the wrist does for a forearm-only
    /// swing, which is exactly the motion that needed this.
    private let elbowForWrist: [VNHumanBodyPoseObservation.JointName: VNHumanBodyPoseObservation.JointName] =
        [.rightWrist: .rightElbow, .leftWrist: .leftElbow]

    init() {
        for joint in wristJoints {
            // Defaults here only matter during CALIBRATION itself, before
            // any profile exists to supply a per-person threshold (see
            // applyAdaptiveThresholds below) — a real drummer's seated
            // swing is much smaller than an exaggerated full arm swing.
            let tracker = SwingTracker(joint: joint)
            tracker.strikeSpeedThreshold = 0.3
            tracker.reversalRatio = 0.6
            tracker.stateTimeout = 0.35
            swingTrackers[joint] = tracker
        }
        for joint in ankleJoints {
            footLiftTrackers[joint] = FootLiftTracker(joint: joint)
        }
    }

    /// Call once a CalibrationProfile is active (loaded or just
    /// recorded) so each pad's wrist/ankle tracker uses that person's
    /// own calibrated speed and foot-lift appearance instead of the
    /// generic defaults — adaptive calibration: a fast/large swing and
    /// a small/controlled one shouldn't need identical global
    /// thresholds, and everyone's resting foot appearance differs
    /// (lighting, socks, floor).
    func applyAdaptiveThresholds(from profile: CalibrationProfile) {
        for pad in DrumPad.allCases {
            guard let calibration = profile.calibration(for: pad) else { continue }
            let joint = calibration.joint
            if let tracker = swingTrackers[joint] {
                tracker.strikeSpeedThreshold = calibration.speedThreshold
                // Only trust a calibrated direction if it's a real unit
                // vector (zero means no wrist samples were ever
                // recorded for this pad, e.g. an ankle-only profile) —
                // otherwise keep SwingTracker's straight-down default.
                if calibration.direction != .zero {
                    tracker.referenceDirection = calibration.direction
                }
            }
            if let tracker = footLiftTrackers[joint] {
                tracker.restingLuma = calibration.restingLuma
                tracker.restingEdgeEnergy = calibration.restingEdgeEnergy
                tracker.liftThreshold = calibration.liftDeviationThreshold
            }
        }
    }

    /// `pixelBuffer` is required to analyze ankle image features (see
    /// FootROIAnalyzer); wrist detection doesn't need it. `orientation`
    /// MUST be the exact same value passed to PoseDetector.detectBody
    /// for this same buffer/pose, so the ROI maps to the right pixels.
    @discardableResult
    func ingest(pose: BodyPoseFrame, pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, time: CFTimeInterval) -> [HitCandidate] {
        var candidates: [HitCandidate] = []
        for joint in wristJoints {
            guard let wristPoint = pose.points[joint] else { continue }
            // Require the elbow too (see SwingTracker's doc comment on
            // why absolute wrist position alone misses a forearm-only
            // swing) — skip this frame for this joint if it's missing,
            // rather than silently falling back to absolute coordinates
            // mid-swing and corrupting the velocity calculation.
            guard let elbowJoint = elbowForWrist[joint], let elbowPoint = pose.points[elbowJoint] else { continue }
            if let candidate = swingTrackers[joint]?.update(wrist: wristPoint.location, elbow: elbowPoint.location, time: time) {
                candidates.append(candidate)
            }
        }
        for joint in ankleJoints {
            guard let point = pose.points[joint] else { continue }
            guard let features = footROIAnalyzer.extractFeatures(from: pixelBuffer, normalizedCenter: point.location, orientation: orientation) else { continue }
            if let candidate = footLiftTrackers[joint]?.update(features: features, position: point.location, time: time) {
                candidates.append(candidate)
            }
        }
        return candidates
    }

    /// Image features for an ankle this frame, for live calibration
    /// debug UI (how far the current frame deviates from the
    /// calibrated/default resting baseline).
    func footFeatures(in pixelBuffer: CVPixelBuffer, at location: CGPoint, orientation: CGImagePropertyOrientation) -> FootROIAnalyzer.Features? {
        footROIAnalyzer.extractFeatures(from: pixelBuffer, normalizedCenter: location, orientation: orientation)
    }

    func matchEvents(candidates: [HitCandidate], profile: CalibrationProfile) -> [HitEvent] {
        var events: [HitEvent] = []
        for candidate in candidates {
            guard let match = bestMatch(for: candidate, in: profile) else { continue }
            let last = lastFireTime[match.pad] ?? -.infinity
            guard candidate.time - last >= cooldown else { continue }
            lastFireTime[match.pad] = candidate.time
            events.append(HitEvent(pad: match.pad, time: candidate.time, peakSpeed: candidate.peakSpeed, position: match.calibration.location))
        }
        return events
    }

    private func bestMatch(for candidate: HitCandidate, in profile: CalibrationProfile) -> (pad: DrumPad, calibration: PadCalibration)? {
        var best: (pad: DrumPad, calibration: PadCalibration, distance: CGFloat)?
        for pad in DrumPad.allCases {
            guard let calibration = profile.calibration(for: pad) else { continue }
            guard calibration.joint.stringValue == candidate.joint.stringValue else { continue }

            // Ankle (FootLiftTracker) candidates: the joint match above
            // already identifies which foot/pad this is (left ankle vs.
            // right ankle), and the image-feature deviation IS the hit
            // signal — there's no separate on-screen position or swing
            // direction to compare, so skip both checks below. Wrist
            // (SwingTracker) candidates DO carry both: position
            // proximity to the calibrated pad location, and a real
            // swing direction checked against the pad's calibrated cone
            // instead of assuming every hit swings downward (this is
            // what lets a cross-body/inward swing — e.g. a left hand
            // hitting a snare toward the body's center — register, as
            // long as it swings roughly the same way it did during
            // calibration, not just "down").
            if ankleJoints.contains(candidate.joint) == false {
                guard withinDirectionCone(candidate.direction, of: calibration) else { continue }
                let dx = calibration.location.x - candidate.position.x
                let dy = calibration.location.y - candidate.position.y
                let distance = sqrt(dx * dx + dy * dy)
                guard distance <= calibration.radius else { continue }
                if best == nil || distance < best!.distance {
                    best = (pad, calibration, distance)
                }
                continue
            }

            // Ankle: joint already matched the pad uniquely (kick vs.
            // hihat pedal would need per-joint disambiguation if both
            // used the same foot, but current DrumPad.eligibleJoints
            // maps kick/hihatPedal to BOTH ankles without distinguishing
            // — see note in DrumPad.swift. For the current MVP scope
            // (kick only), this is unambiguous.
            best = (pad, calibration, 0)
        }
        guard let best else { return nil }
        return (best.pad, best.calibration)
    }

    private func withinDirectionCone(_ direction: CGVector, of calibration: PadCalibration) -> Bool {
        let reference = calibration.direction
        guard reference != .zero, direction != .zero else { return true }

        let dot = direction.dx * reference.dx + direction.dy * reference.dy
        let clampedDot = max(-1, min(1, dot))
        let angleDegrees = acos(clampedDot) * 180 / .pi
        return angleDegrees <= calibration.directionToleranceDegrees
    }
}
