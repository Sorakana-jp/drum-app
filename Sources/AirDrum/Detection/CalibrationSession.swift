import CoreGraphics
import Foundation
import QuartzCore
import Vision

struct AnkleDebugInfo {
    let currentY: CGFloat
    let restingReferenceY: CGFloat
    let liftAmount: CGFloat // currentY - restingReferenceY, can be negative
    let isLifted: Bool
}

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
///
/// Recording differs by joint kind:
/// - WRIST pads: the user swings at the pad `samplesPerPad` times. Each
///   swing's HitCandidate (position + direction + speed, from
///   SwingTracker) is recorded, then averaged/analyzed into the pad's
///   calibrated position, swing direction, direction tolerance, and
///   per-person speed threshold (A + C — see PadCalibration).
/// - ANKLE pads: the user taps the pedal `samplesPerPad` times. Rather
///   than averaging a HitCandidate's position (an ankle's horizontal
///   position barely moves — only its height does, and that's what
///   PedalTracker's position-based detector actually needs), this
///   tracks the ankle's resting height going in and its peak RAISED
///   height during each tap, and calibrates PedalTracker's
///   resting/raised range directly (B1).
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
    /// Live debug readout while recording an ANKLE pad: the ankle's raw
    /// Y right now, the resting reference it's being compared against,
    /// and whether it currently counts as "lifted" — lets the
    /// calibration screen show whether foot movement is being seen at
    /// all, instead of guessing blind when nothing triggers.
    @Published private(set) var ankleDebugInfo: AnkleDebugInfo?

    /// Pads to calibrate, in guided order. Defaults to the M2 MVP scope.
    private let pads: [DrumPad]
    /// Hits/taps required per pad before moving on. Calibration quality
    /// (direction cone, adaptive thresholds) depends on having enough
    /// samples to see the user's natural variation, so this defaults
    /// higher than a bare-minimum "1-3" would.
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

    // Wrist sample accumulation (position + direction + speed per hit).
    private var wristSamples: [HitCandidate] = []

    // Ankle sample accumulation: resting height observed just before each
    // lift, and the peak height reached during that lift.
    //
    // The resting reference is an EMA (slow-moving average) of the
    // ankle's Y position, NOT "whatever Y we last saw" — tracking the
    // raw last value meant ordinary Vision jitter (a point blipping
    // down by a hundredth or two between frames, which is completely
    // normal) constantly stomped the reference right as a real lift was
    // starting, so a genuine foot-raise rarely accumulated enough rise
    // above "resting" to ever register. The EMA only drifts slowly, so
    // it stays put during a real (faster) lift and only re-settles once
    // the foot has actually been back down for a bit.
    private var restingReferenceY: CGFloat?
    private let restingEMAAlpha: CGFloat = 0.06
    private var currentAnklePeakY: CGFloat?
    private var isCurrentlyLifted = false
    private var ankleRestingSamples: [CGFloat] = []
    private var anklePeakLiftSamples: [CGFloat] = []

    /// How far above the resting reference (in normalized Vision
    /// coordinates) counts as a genuine lift, not jitter. Seated pedal
    /// taps are small, but on-device testing showed single-frame jitter
    /// alone frequently exceeded a 0.01 band — this is intentionally
    /// much larger.
    private let liftDeadband: CGFloat = 0.035
    /// How far back down from the peak (as a fraction of that tap's own
    /// peak-above-rest) counts as "landed". Doesn't require returning
    /// all the way to restingReferenceY, since a fast real tap often
    /// doesn't settle back to the exact previous resting height before
    /// the next one starts.
    private let landFraction: CGFloat = 0.5

    private var currentIndex = 0
    private var results: [String: PadCalibration] = [:]
    private var countdownTimer: Timer?
    private var consecutiveVisibleFrames = 0
    private var consecutiveMissingFrames = 0

    init(pads: [DrumPad] = DrumPad.mvpPads, samplesPerPad: Int = 5) {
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

    // MARK: - Recording: wrist pads (HitCandidate-driven)

    /// Feed newly detected HitCandidates in. Only candidates on the
    /// current pad's eligible joints are considered; others are ignored
    /// (lets calibration run safely even while other limbs move). Ankle
    /// candidates are ignored here — ankle pads are calibrated from raw
    /// pose frames instead, via `ingestAnklePose` below.
    func ingest(candidates: [HitCandidate]) {
        guard case .recording(let pad, let collected, let needed) = phase else { return }
        guard !ankleJoints.contains(where: pad.eligibleJoints.contains) else { return }
        guard let candidate = candidates.first(where: { pad.eligibleJoints.contains($0.joint) }) else { return }

        wristSamples.append(candidate)
        let newCollected = collected + 1

        if newCollected >= needed {
            finalizeWristPad(pad)
        } else {
            phase = .recording(pad: pad, collected: newCollected, needed: needed)
        }
    }

    // MARK: - Recording: ankle pads (raw pose, position-based)

    /// Feed every live pose frame in while recording an ANKLE pad (kick /
    /// hihat pedal). Tracks each lift-then-return as one "tap" sample:
    /// the (EMA-smoothed) resting Y just before the foot lifted, and the
    /// peak Y it reached during that lift.
    func ingestAnklePose(_ pose: BodyPoseFrame?) {
        guard case .recording(let pad, let collected, let needed) = phase else {
            ankleDebugInfo = nil
            return
        }
        guard let joint = ankleJoints.first(where: pad.eligibleJoints.contains) else {
            ankleDebugInfo = nil
            return
        }
        guard let pose, let point = pose.points[joint] else {
            // Joint not visible this frame; don't update the resting
            // reference from missing data, but keep showing the last
            // known debug state rather than blanking it out on a single
            // dropped frame.
            return
        }
        let y = point.location.y

        guard let reference = restingReferenceY else {
            restingReferenceY = y
            ankleDebugInfo = AnkleDebugInfo(currentY: y, restingReferenceY: y, liftAmount: 0, isLifted: false)
            return
        }

        let liftAmount = y - reference

        if !isCurrentlyLifted {
            if liftAmount >= liftDeadband {
                // Genuine lift started.
                isCurrentlyLifted = true
                currentAnklePeakY = y
            } else {
                // Still resting (within jitter band): let the reference
                // slowly track the foot's actual resting height.
                restingReferenceY = restingEMAAlpha * y + (1 - restingEMAAlpha) * reference
            }
        } else {
            let peakY = max(currentAnklePeakY ?? y, y)
            currentAnklePeakY = peakY
            let peakLift = peakY - reference

            // Landed once we've fallen back far enough from this tap's
            // own peak (relative drop), not necessarily all the way to
            // the old resting reference.
            if y <= reference + peakLift * (1 - landFraction) {
                ankleRestingSamples.append(reference)
                anklePeakLiftSamples.append(peakY)
                isCurrentlyLifted = false
                currentAnklePeakY = nil
                restingReferenceY = restingEMAAlpha * y + (1 - restingEMAAlpha) * reference

                let newCollected = collected + 1
                if newCollected >= needed {
                    finalizeAnklePad(pad, joint: joint)
                } else {
                    phase = .recording(pad: pad, collected: newCollected, needed: needed)
                }
            }
        }

        ankleDebugInfo = AnkleDebugInfo(
            currentY: y,
            restingReferenceY: restingReferenceY ?? reference,
            liftAmount: liftAmount,
            isLifted: isCurrentlyLifted
        )
    }

    /// Skip the current pad without recording a calibration for it
    /// (e.g. the user can't trigger that pad reliably right now).
    func skipCurrentPad() {
        guard case .recording(let pad, _, _) = phase else { return }
        clearInProgressSamples()
        results.removeValue(forKey: pad.rawValue)
        advance(after: pad)
    }

    /// Redo the current pad from scratch.
    func retryCurrentPad() {
        guard case .recording(let pad, _, let needed) = phase else { return }
        clearInProgressSamples()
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
        clearInProgressSamples()
        phase = .recording(pad: previousPad, collected: 0, needed: samplesPerPad)
    }

    private func clearInProgressSamples() {
        wristSamples.removeAll()
        ankleRestingSamples.removeAll()
        anklePeakLiftSamples.removeAll()
        restingReferenceY = nil
        currentAnklePeakY = nil
        isCurrentlyLifted = false
        ankleDebugInfo = nil
    }

    private func finalizeWristPad(_ pad: DrumPad) {
        let positions = wristSamples.map(\.position)
        let averagedPosition = averagePosition(positions)

        // Average direction: average the unit vectors, then re-normalize.
        // A consistent swing direction keeps this close to unit length;
        // an inconsistent one shrinks it, which also feeds directly into
        // the tolerance cone below (C: adapt to how consistent the user
        // actually was, not a fixed guess).
        let directionSum = wristSamples.reduce(CGVector.zero) { partial, sample in
            CGVector(dx: partial.dx + sample.direction.dx, dy: partial.dy + sample.direction.dy)
        }
        let n = CGFloat(max(wristSamples.count, 1))
        let meanDirection = CGVector(dx: directionSum.dx / n, dy: directionSum.dy / n)
        let meanLength = sqrt(meanDirection.dx * meanDirection.dx + meanDirection.dy * meanDirection.dy)
        let normalizedDirection = meanLength > 0.0001
            ? CGVector(dx: meanDirection.dx / meanLength, dy: meanDirection.dy / meanLength)
            : CGVector(dx: 0, dy: -1)

        // meanLength is close to 1 when every swing pointed almost the
        // same way, and closer to 0 when direction varied a lot. Map
        // that to a tolerance cone: very consistent -> tighter cone,
        // more natural variation -> looser cone, clamped to a sane range
        // so calibration noise can't make it unusably tight OR so loose
        // it stops discriminating from other pads.
        let consistency = min(max(meanLength, 0), 1)
        let directionTolerance: CGFloat = 65 - consistency * 35 // ranges 30...65

        // Per-person speed threshold: a fraction of this person's own
        // median swing speed, so a naturally fast/large swinger and a
        // naturally small/controlled one each get a threshold scaled to
        // how they actually hit, not one global guess.
        let speeds = wristSamples.map(\.peakSpeed).sorted()
        let medianSpeed = speeds[speeds.count / 2]
        let speedThreshold = max(medianSpeed * 0.4, 0.08)

        let joint = wristSamples.last?.joint ?? pad.eligibleJoints.first!
        results[pad.rawValue] = PadCalibration(
            jointName: joint,
            location: averagedPosition,
            radius: pad.defaultRadius,
            direction: normalizedDirection,
            directionToleranceDegrees: directionTolerance,
            speedThreshold: speedThreshold
        )
        clearInProgressSamples()
        completedPads.append(pad)
        advance(after: pad)
    }

    private func finalizeAnklePad(_ pad: DrumPad, joint: VNHumanBodyPoseObservation.JointName) {
        let restingY = ankleRestingSamples.reduce(0, +) / CGFloat(max(ankleRestingSamples.count, 1))
        let raisedY = anklePeakLiftSamples.reduce(0, +) / CGFloat(max(anklePeakLiftSamples.count, 1))

        results[pad.rawValue] = PadCalibration(
            jointName: joint,
            location: CGPoint(x: 0.5, y: restingY),
            radius: pad.defaultRadius,
            restingY: restingY,
            raisedY: raisedY
        )
        clearInProgressSamples()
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
        clearInProgressSamples()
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
