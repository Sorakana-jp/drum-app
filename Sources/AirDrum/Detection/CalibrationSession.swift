import CoreGraphics
import Foundation
import QuartzCore
import Vision

/// Drives the full calibration flow:
/// 1. `waitingForFullBody` — wait until the user's whole body (the joints
///    calibration actually needs) is visible in frame.
/// 2. `countdown` — a short "get ready" countdown once the body is seen.
/// 3. `recording` — guide the user through hitting/stepping each pad in
///    turn (development_plan.md §5), with the ability to go back to the
///    previous pad.
/// 4. `finished` — all pads done (or skipped); caller names/saves the
///    resulting profile, or calls `restart()` to redo everything.
///
/// Calibration is done SEATED (development_plan.md §1/§4): the thighs and
/// knees sit between the camera and the pedal feet, so ankle confidence is
/// typically lower and noisier than when standing. Visibility checks below
/// use a lower threshold for ankles than for wrists/shoulders/hips, and
/// require that to hold for several consecutive frames (not just one) so
/// normal per-frame Vision jitter doesn't keep resetting the countdown.
final class CalibrationSession: ObservableObject {
    enum Phase: Equatable {
        case waitingForFullBody
        case countdown(secondsLeft: Int)
        case recording(pad: DrumPad, collected: Int, needed: Int)
        case finished
    }

    @Published private(set) var phase: Phase
    @Published private(set) var completedPads: [DrumPad] = []
    /// Joints currently failing the visibility check, for on-screen
    /// feedback (e.g. "手首が見えていません") while waiting.
    @Published private(set) var missingJoints: [VNHumanBodyPoseObservation.JointName] = []

    /// Pads to calibrate, in guided order. Defaults to the M2 MVP scope.
    private let pads: [DrumPad]
    /// Hits required per pad before moving on. development_plan.md §5
    /// suggests 1-3 repetitions.
    private let samplesPerPad: Int

    /// Joints that must all be visible before recording starts — the
    /// ones calibration can actually use, per DrumPad.eligibleJoints.
    /// Ankles get their own (lower) threshold below.
    private let requiredJoints: [VNHumanBodyPoseObservation.JointName] = [
        .leftWrist, .rightWrist, .leftAnkle, .rightAnkle,
        .leftShoulder, .rightShoulder, .leftHip, .rightHip
    ]
    private let ankleJoints: Set<VNHumanBodyPoseObservation.JointName> = [.leftAnkle, .rightAnkle]
    /// Seated ankles are frequently partially occluded by the thighs/pedal
    /// foot even when "fully in frame", so they need a lower bar than the
    /// upper body. PoseDetector itself already discards points below 0.2.
    private let ankleConfidence: Float = 0.25
    private let otherJointConfidence: Float = 0.35
    /// How many consecutive good/bad frames before flipping state — absorbs
    /// normal single-frame Vision jitter instead of resetting on it.
    private let stabilityFrameCount = 5
    private let countdownSeconds = 3

    private var samples: [CGPoint] = []
    private var currentIndex = 0
    private var results: [String: PadCalibration] = [:]
    private var countdownTimer: Timer?
    private var consecutiveVisibleFrames = 0
    private var consecutiveMissingFrames = 0

    init(pads: [DrumPad] = DrumPad.mvpPads, samplesPerPad: Int = 2) {
        self.pads = pads
        self.samplesPerPad = samplesPerPad
        self.phase = .waitingForFullBody
    }

    deinit {
        countdownTimer?.invalidate()
    }

    var currentPad: DrumPad? {
        guard case .recording(let pad, _, _) = phase else { return nil }
        return pad
    }

    var canGoToPreviousPad: Bool {
        guard case .recording = phase else { return false }
        return currentIndex > 0
    }

    // MARK: - Pre-recording: full body check + countdown

    /// Feed each live pose frame in while `phase == .waitingForFullBody`
    /// or `.countdown`. Starts the countdown once the body has been fully
    /// visible for `stabilityFrameCount` frames in a row, and only cancels
    /// back to waiting once it's been missing for that many frames in a
    /// row too — a single dropped/low-confidence frame doesn't reset it.
    func updateBodyVisibility(pose: BodyPoseFrame?) {
        let missing = missingJointNames(pose)
        let isFullyVisible = missing.isEmpty

        if isFullyVisible {
            consecutiveVisibleFrames += 1
            consecutiveMissingFrames = 0
        } else {
            consecutiveMissingFrames += 1
            consecutiveVisibleFrames = 0
        }
        missingJoints = missing

        switch phase {
        case .waitingForFullBody:
            if consecutiveVisibleFrames >= stabilityFrameCount {
                startCountdown()
            }
        case .countdown:
            if consecutiveMissingFrames >= stabilityFrameCount {
                countdownTimer?.invalidate()
                phase = .waitingForFullBody
            }
        default:
            break
        }
    }

    private func missingJointNames(_ pose: BodyPoseFrame?) -> [VNHumanBodyPoseObservation.JointName] {
        guard let pose else { return requiredJoints }
        return requiredJoints.filter { joint in
            let threshold = ankleJoints.contains(joint) ? ankleConfidence : otherJointConfidence
            guard let point = pose.points[joint] else { return true }
            return point.confidence < threshold
        }
    }

    private func startCountdown() {
        countdownTimer?.invalidate()
        phase = .countdown(secondsLeft: countdownSeconds)
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard case .countdown(let secondsLeft) = self.phase else {
                timer.invalidate()
                return
            }
            if secondsLeft <= 1 {
                timer.invalidate()
                self.beginRecording()
            } else {
                self.phase = .countdown(secondsLeft: secondsLeft - 1)
            }
        }
    }

    private func beginRecording() {
        currentIndex = 0
        guard !pads.isEmpty else {
            phase = .finished
            return
        }
        phase = .recording(pad: pads[0], collected: 0, needed: samplesPerPad)
    }

    // MARK: - Recording

    /// Feed newly detected HitCandidates in. Only candidates on the
    /// current pad's eligible joints are considered; others are ignored
    /// (lets calibration run safely even while other limbs move).
    func ingest(candidates: [HitCandidate]) {
        guard case .recording(let pad, let collected, let needed) = phase else { return }
        guard let candidate = candidates.first(where: { pad.eligibleJoints.contains($0.joint) }) else { return }

        samples.append(candidate.position)
        let newCollected = collected + 1

        if newCollected >= needed {
            finalizePad(pad, using: candidate.joint)
        } else {
            phase = .recording(pad: pad, collected: newCollected, needed: needed)
        }
    }

    /// Skip the current pad without recording a calibration for it
    /// (e.g. the user can't trigger that pad reliably right now).
    func skipCurrentPad() {
        guard case .recording(let pad, _, _) = phase else { return }
        samples.removeAll()
        results.removeValue(forKey: pad.rawValue)
        advance(after: pad)
    }

    /// Redo the current pad from scratch.
    func retryCurrentPad() {
        guard case .recording(let pad, _, let needed) = phase else { return }
        samples.removeAll()
        results.removeValue(forKey: pad.rawValue)
        phase = .recording(pad: pad, collected: 0, needed: needed)
    }

    /// Go back to the previous pad (if any) and redo it, discarding
    /// whatever was already recorded for it. The pad being left (still
    /// in-progress, not yet in `completedPads`) needs no cleanup.
    func goToPreviousPad() {
        guard canGoToPreviousPad else { return }
        currentIndex -= 1
        let previousPad = pads[currentIndex]
        completedPads.removeAll { $0 == previousPad }
        results.removeValue(forKey: previousPad.rawValue)
        samples.removeAll()
        phase = .recording(pad: previousPad, collected: 0, needed: samplesPerPad)
    }

    private func finalizePad(_ pad: DrumPad, using joint: VNHumanBodyPoseObservation.JointName) {
        let averaged = averagePosition(samples)
        results[pad.rawValue] = PadCalibration(jointName: joint, location: averaged, radius: pad.defaultRadius)
        samples.removeAll()
        completedPads.append(pad)
        advance(after: pad)
    }

    private func advance(after pad: DrumPad) {
        currentIndex += 1
        if currentIndex < pads.count {
            phase = .recording(pad: pads[currentIndex], collected: 0, needed: samplesPerPad)
        } else {
            phase = .finished
        }
    }

    private func averagePosition(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    /// Resets everything and goes back to waiting for the body to be
    /// visible, so the whole calibration can be redone from scratch.
    func restart() {
        countdownTimer?.invalidate()
        samples.removeAll()
        results.removeAll()
        completedPads.removeAll()
        currentIndex = 0
        consecutiveVisibleFrames = 0
        consecutiveMissingFrames = 0
        phase = .waitingForFullBody
    }

    /// Builds the finished profile. Call only once `phase == .finished`.
    func buildProfile(named name: String) -> CalibrationProfile {
        CalibrationProfile(id: name, createdAt: Date(), pads: results)
    }
}
