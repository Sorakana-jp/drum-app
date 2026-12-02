import CoreGraphics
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
/// `PedalTracker` for ankles (position-based tap landing) — turns raw
/// pose frames into `HitCandidate`s, and (during play) matches those
/// candidates against a calibration profile's pad zones AND swing
/// direction, honoring a short per-pad cooldown so a single swing cannot
/// double-trigger.
final class HitDetector {
    private var swingTrackers: [VNHumanBodyPoseObservation.JointName: SwingTracker] = [:]
    private var pedalTrackers: [VNHumanBodyPoseObservation.JointName: PedalTracker] = [:]
    private var lastFireTime: [DrumPad: CFTimeInterval] = [:]
    private let cooldown: CFTimeInterval = 0.12

    private let wristJoints: [VNHumanBodyPoseObservation.JointName] = [.rightWrist, .leftWrist]
    private let ankleJoints: [VNHumanBodyPoseObservation.JointName] = [.rightAnkle, .leftAnkle]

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
            pedalTrackers[joint] = PedalTracker(joint: joint)
        }
    }

    /// Call once a CalibrationProfile is active (loaded or just
    /// recorded) so each pad's wrist/ankle tracker uses that person's
    /// own calibrated speed and pedal range instead of the generic
    /// defaults — adaptive calibration (C): a fast/large swing and a
    /// small/controlled one shouldn't need identical global thresholds.
    func applyAdaptiveThresholds(from profile: CalibrationProfile) {
        for pad in DrumPad.allCases {
            guard let calibration = profile.calibration(for: pad) else { continue }
            let joint = calibration.joint
            if let tracker = swingTrackers[joint] {
                tracker.strikeSpeedThreshold = calibration.speedThreshold
            }
            if let tracker = pedalTrackers[joint] {
                tracker.restingY = calibration.restingY
                tracker.raisedY = calibration.raisedY
            }
        }
    }

    @discardableResult
    func ingest(pose: BodyPoseFrame, time: CFTimeInterval) -> [HitCandidate] {
        var candidates: [HitCandidate] = []
        for joint in wristJoints {
            guard let point = pose.points[joint] else { continue }
            if let candidate = swingTrackers[joint]?.update(position: point.location, time: time) {
                candidates.append(candidate)
            }
        }
        for joint in ankleJoints {
            guard let point = pose.points[joint] else { continue }
            if let candidate = pedalTrackers[joint]?.update(position: point.location, time: time) {
                candidates.append(candidate)
            }
        }
        return candidates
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

            // Ankle (PedalTracker) candidates have no meaningful swing
            // direction to compare — position proximity alone decides.
            // Wrist (SwingTracker) candidates DO carry a real swing
            // direction: require it to be within the pad's calibrated
            // cone (A) instead of assuming every hit swings downward.
            // This is what lets a cross-body/inward swing (e.g. a left
            // hand hitting a snare toward the body's center) register,
            // as long as it swings roughly the same way it did during
            // calibration — not just "down".
            if ankleJoints.contains(candidate.joint) == false {
                guard withinDirectionCone(candidate.direction, of: calibration) else { continue }
            }

            let dx = calibration.location.x - candidate.position.x
            let dy = calibration.location.y - candidate.position.y
            let distance = sqrt(dx * dx + dy * dy)
            guard distance <= calibration.radius else { continue }
            if best == nil || distance < best!.distance {
                best = (pad, calibration, distance)
            }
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
