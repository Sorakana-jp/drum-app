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
            let tracker = JointTracker(joint: joint)
            switch joint {
            case .rightAnkle, .leftAnkle:
                // Seated pedal motion (kick / hihat pedal) pivots mostly
                // at the toe, so the ANKLE joint itself travels less than
                // a standing kick would move it — it needs a notably
                // lower threshold than the wrist to register the same
                // "tap" at all. reversalRatio is relaxed too: a small
                // motion decelerates less sharply in absolute terms, so
                // demanding a big relative drop from the peak would miss it.
                tracker.strikeSpeedThreshold = 0.18
                tracker.reversalRatio = 0.65
                tracker.stateTimeout = 0.3
            case .rightWrist, .leftWrist:
                // A real drummer's swing when seated close to the pads is
                // much smaller than an exaggerated full arm swing. Also
                // slightly lower than before now that only the downward
                // (-Y) velocity component counts (an angled swing's
                // downward component is smaller than its total speed
                // used to be).
                tracker.strikeSpeedThreshold = 0.3
                tracker.reversalRatio = 0.6
                tracker.stateTimeout = 0.35
            default:
                break
            }
            trackers[joint] = tracker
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
