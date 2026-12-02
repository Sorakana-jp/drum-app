import CoreGraphics
import QuartzCore
import Vision

/// A confirmed "hit" instant for a single tracked joint: the moment its
/// DOWNWARD speed peaked and then sharply decelerated (the "impact").
struct HitCandidate {
    let joint: VNHumanBodyPoseObservation.JointName
    let position: CGPoint
    let time: CFTimeInterval
    let peakSpeed: CGFloat
}

/// Per-joint velocity-based hit detector.
///
/// Vision's normalized coordinate space has its origin at the BOTTOM-left,
/// with Y increasing upward. So raising a wrist/foot (the backswing /
/// "pick the stick up" motion) moves it toward +Y, and striking down
/// toward a pad moves it toward -Y. Only tracking speed magnitude (as an
/// earlier version of this file did) can't tell those apart, so the
/// backswing itself was frequently misfired as a hit before the swing
/// even came down. This tracker only looks at the DOWNWARD (-Y) velocity
/// component, which is exactly the motion a real drum/pedal strike makes:
/// an upswing contributes nothing, and only a downward swing that then
/// suddenly decelerates (hits the pad / floor) counts as a hit.
///
/// Pipeline: compute downward speed (`max(0, -dy/dt)`), smooth it → wait
/// for a rise above `strikeSpeedThreshold` → track the peak while still
/// rising → once it drops to `reversalRatio` of the peak, treat the peak
/// instant as the hit. Thresholds are normalized Vision-coordinate units
/// per second; they are a starting point and need tuning against real
/// device data (see README).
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
    private var smoothedDownwardSpeed: CGFloat = 0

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

        // Vision's Y axis increases upward, so a downward swing has
        // negative dy; flip the sign and clamp so only downward motion
        // contributes. Upward motion (the backswing) yields 0 here, so
        // it can never start/extend a `.rising` state below.
        let dy = position.y - previousPosition.y
        let instantDownwardSpeed = max(0, -dy / CGFloat(dt))
        smoothedDownwardSpeed = smoothingAlpha * instantDownwardSpeed + (1 - smoothingAlpha) * smoothedDownwardSpeed

        switch state {
        case .idle:
            if smoothedDownwardSpeed > strikeSpeedThreshold {
                state = .rising(peakSpeed: smoothedDownwardSpeed, peakPosition: position, peakTime: time, startedAt: time)
            }
            return nil

        case .rising(let peakSpeed, let peakPosition, let peakTime, let startedAt):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if smoothedDownwardSpeed >= peakSpeed {
                state = .rising(peakSpeed: smoothedDownwardSpeed, peakPosition: position, peakTime: time, startedAt: startedAt)
            } else {
                state = .falling(peakSpeed: peakSpeed, peakPosition: peakPosition, peakTime: peakTime, startedAt: startedAt)
            }
            return nil

        case .falling(let peakSpeed, let peakPosition, let peakTime, let startedAt):
            if time - startedAt > stateTimeout {
                state = .idle
                return nil
            }
            if smoothedDownwardSpeed > peakSpeed {
                state = .rising(peakSpeed: smoothedDownwardSpeed, peakPosition: position, peakTime: time, startedAt: startedAt)
                return nil
            }
            if smoothedDownwardSpeed <= peakSpeed * reversalRatio {
                state = .idle
                return HitCandidate(joint: joint, position: peakPosition, time: peakTime, peakSpeed: peakSpeed)
            }
            return nil
        }
    }
}
