import CoreGraphics
import QuartzCore
import Vision

/// A confirmed "hit" instant for a single tracked joint: the moment its
/// speed peaked and then sharply decelerated (the "impact").
struct HitCandidate {
    let joint: VNHumanBodyPoseObservation.JointName
    let position: CGPoint
    let time: CFTimeInterval
    let peakSpeed: CGFloat
}

/// Per-joint velocity-based hit detector.
///
/// Pipeline: track smoothed speed → wait for a rise above
/// `strikeSpeedThreshold` → track the peak while still rising → once speed
/// drops to `reversalRatio` of the peak, treat the peak instant as the hit
/// ("swing, then sudden stop" = an impact, as opposed to just drifting
/// through a point). Thresholds are normalized Vision-coordinate units per
/// second; they are a starting point and need tuning against real device
/// data (see README).
final class JointTracker {
    let joint: VNHumanBodyPoseObservation.JointName

    var strikeSpeedThreshold: CGFloat = 0.8
    var reversalRatio: CGFloat = 0.5
    var stateTimeout: CFTimeInterval = 0.4
    private let smoothingAlpha: CGFloat = 0.5

    private enum State {
        case idle
        case rising(peakSpeed: CGFloat, peakPosition: CGPoint, peakTime: CFTimeInterval, startedAt: CFTimeInterval)
        case falling(peakSpeed: CGFloat, peakPosition: CGPoint, peakTime: CFTimeInterval, startedAt: CFTimeInterval)
    }

    private var state: State = .idle
    private var lastPosition: CGPoint?
    private var lastTime: CFTimeInterval?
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

        let dx = position.x - previousPosition.x
        let dy = position.y - previousPosition.y
        let instantSpeed = sqrt(dx * dx + dy * dy) / CGFloat(dt)
        smoothedSpeed = smoothingAlpha * instantSpeed + (1 - smoothingAlpha) * smoothedSpeed

        switch state {
        case .idle:
            if smoothedSpeed > strikeSpeedThreshold {
                state = .rising(peakSpeed: smoothedSpeed, peakPosition: position, peakTime: time, startedAt: time)
            }
            return nil

        case .rising(let peakSpeed, let peakPosition, let peakTime, let startedAt):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if smoothedSpeed >= peakSpeed {
                state = .rising(peakSpeed: smoothedSpeed, peakPosition: position, peakTime: time, startedAt: startedAt)
            } else {
                state = .falling(peakSpeed: peakSpeed, peakPosition: peakPosition, peakTime: peakTime, startedAt: startedAt)
            }
            return nil

        case .falling(let peakSpeed, let peakPosition, let peakTime, let startedAt):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if smoothedSpeed > peakSpeed {
                state = .rising(peakSpeed: smoothedSpeed, peakPosition: position, peakTime: time, startedAt: startedAt)
                return nil
            }
            if smoothedSpeed <= peakSpeed * reversalRatio {
                state = .idle
                return HitCandidate(joint: joint, position: peakPosition, time: peakTime, peakSpeed: peakSpeed)
            }
            return nil
        }
    }
}
