import CoreGraphics
import QuartzCore
import Vision

struct HitEvent {
    let pad: DrumPad
    let time: CFTimeInterval
    let peakSpeed: CGFloat
    let position: CGPoint
}

/// Owns one JointTracker per tracked joint, turns raw pose frames into
/// HitCandidates, and (during play) matches those candidates against a
/// calibration profile's pad zones, honoring a short per-pad cooldown so a
/// single swing cannot double-trigger.
final class HitDetector {
    private var trackers: [VNHumanBodyPoseObservation.JointName: JointTracker] = [:]
    private var lastFireTime: [DrumPad: CFTimeInterval] = [:]
    private let cooldown: CFTimeInterval = 0.12

    private let trackedJoints: [VNHumanBodyPoseObservation.JointName] = [
        .rightWrist, .leftWrist, .rightAnkle, .leftAnkle
    ]

    init() {
        for joint in trackedJoints {
            trackers[joint] = JointTracker(joint: joint)
        }
    }

    @discardableResult
    func ingest(pose: BodyPoseFrame, time: CFTimeInterval) -> [HitCandidate] {
        var candidates: [HitCandidate] = []
        for joint in trackedJoints {
            guard let point = pose.points[joint] else { continue }
            if let candidate = trackers[joint]?.update(position: point.location, time: time) {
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
}
