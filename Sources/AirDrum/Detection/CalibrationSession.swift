import CoreGraphics
import Foundation
import QuartzCore
import Vision

struct AnkleDebugInfo {
    let currentLuma: CGFloat
    let restingLuma: CGFloat
    let deviation: CGFloat // how far current features are from resting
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
///   per-person speed threshold (adaptive calibration — see
///   PadCalibration).
/// - ANKLE pads: the user taps the pedal `samplesPerPad` times. A real
///   seated tap (heel down, toes up) barely moves the ANKLE JOINT's own
///   coordinates — confirmed on-device via screen recording — so this
///   does NOT track ankle position. Instead (approach "A", see
///   FootROIAnalyzer.swift) it samples the CAMERA IMAGE around the
///   ankle and tracks how much that region's own appearance (brightness
///   pattern) deviates from a calibrated resting baseline, since
///   lifting the toes swings the sole of the foot into view right there
///   — a real, large local image change independent of joint
///   coordinates.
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
    /// Live debug readout while recording an ANKLE pad: lets the
    /// calibration screen show whether foot-appearance change is being
    /// seen at all, instead of guessing blind when nothing triggers.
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
    /// Ankles get their own (lower) threshold below. Elbows are
    /// required alongside wrists because SwingTracker now tracks the
    /// wrist's position RELATIVE TO the elbow (see JointTracker.swift)
    /// — without the elbow visible, wrist swings can't be detected at all.
    private let requiredJoints: [VNHumanBodyPoseObservation.JointName] = [
        .leftWrist, .rightWrist, .leftElbow, .rightElbow, .leftAnkle, .rightAnkle,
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

    // Ankle (image-feature) sample accumulation: the resting feature
    // baseline observed just before each lift, and the peak deviation
    // reached during that lift.
    //
    // The resting baseline is an EMA (slow-moving average) of the
    // region's own features, NOT "whatever we last saw" — tracking the
    // raw last value would let ordinary per-frame noise (lighting
    // flicker, tiny posture shifts) constantly re-anchor the baseline
    // right as a real lift was starting. The EMA only drifts slowly, so
    // it stays put during a real (faster) lift and only re-settles once
    // the foot has actually been back down for a bit.
    private let footROIAnalyzer = FootROIAnalyzer()
    private var restingFeatures: FootROIAnalyzer.Features?
    private let restingEMAAlpha: CGFloat = 0.06
    private var currentPeakDeviation: CGFloat?
    private var isCurrentlyLifted = false
    private var ankleRestingLumaSamples: [CGFloat] = []
    private var ankleRestingEdgeSamples: [CGFloat] = []
    private var anklePeakDeviationSamples: [CGFloat] = []

    /// How different from resting (same units as
    /// FootLiftTracker.deviation) counts as a genuine lift, not noise.
    private let liftDeadband: CGFloat = 8
    /// How far back down from the peak (as a fraction of that tap's own
    /// peak deviation) counts as "landed".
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
    /// camera frames instead, via `ingestAnkleFrame` below.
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

    // MARK: - Recording: ankle pads (camera image features)

    /// Feed every live camera frame (+ pose, for the ankle's current
    /// location) in while recording an ANKLE pad (kick / hihat pedal).
    /// Tracks each lift-then-return as one "tap" sample: the
    /// (EMA-smoothed) resting image features just before the foot
    /// lifted, and the peak deviation reached during that lift.
    ///
    /// `orientation` must be the exact value PoseDetector used for this
    /// same `pixelBuffer` — see FootROIAnalyzer.extractFeatures.
    func ingestAnkleFrame(pose: BodyPoseFrame?, pixelBuffer: CVPixelBuffer?, orientation: CGImagePropertyOrientation) {
        guard case .recording(let pad, let collected, let needed) = phase else {
            ankleDebugInfo = nil
            return
        }
        guard let joint = ankleJoints.first(where: pad.eligibleJoints.contains) else {
            ankleDebugInfo = nil
            return
        }
        guard let pose, let point = pose.points[joint], let pixelBuffer else {
            // Joint/frame not available this tick; keep showing the
            // last known debug state rather than blanking it on a
            // single dropped frame.
            return
        }
        guard let features = footROIAnalyzer.extractFeatures(from: pixelBuffer, normalizedCenter: point.location, orientation: orientation) else {
            return
        }

        guard let reference = restingFeatures else {
            restingFeatures = features
            ankleDebugInfo = AnkleDebugInfo(currentLuma: features.meanLuma, restingLuma: features.meanLuma, deviation: 0, isLifted: false)
            return
        }

        let deviation = abs(features.meanLuma - reference.meanLuma) + abs(features.edgeEnergy - reference.edgeEnergy) * 2

        if !isCurrentlyLifted {
            if deviation >= liftDeadband {
                isCurrentlyLifted = true
                currentPeakDeviation = deviation
            } else {
                // Still resting (within noise band): let the baseline
                // slowly track the foot's actual resting appearance
                // (e.g. slow lighting drift).
                restingFeatures = FootROIAnalyzer.Features(
                    meanLuma: restingEMAAlpha * features.meanLuma + (1 - restingEMAAlpha) * reference.meanLuma,
                    edgeEnergy: restingEMAAlpha * features.edgeEnergy + (1 - restingEMAAlpha) * reference.edgeEnergy
                )
            }
        } else {
            let peak = max(currentPeakDeviation ?? deviation, deviation)
            currentPeakDeviation = peak

            // Landed once we've fallen back far enough from this tap's
            // own peak deviation.
            if deviation <= peak * (1 - landFraction) {
                ankleRestingLumaSamples.append(reference.meanLuma)
                ankleRestingEdgeSamples.append(reference.edgeEnergy)
                anklePeakDeviationSamples.append(peak)
                isCurrentlyLifted = false
                currentPeakDeviation = nil

                let newCollected = collected + 1
                if newCollected >= needed {
                    finalizeAnklePad(pad, joint: joint)
                } else {
                    phase = .recording(pad: pad, collected: newCollected, needed: needed)
                }
            }
        }

        ankleDebugInfo = AnkleDebugInfo(
            currentLuma: features.meanLuma,
            restingLuma: restingFeatures?.meanLuma ?? reference.meanLuma,
            deviation: deviation,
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
        ankleRestingLumaSamples.removeAll()
        ankleRestingEdgeSamples.removeAll()
        anklePeakDeviationSamples.removeAll()
        restingFeatures = nil
        currentPeakDeviation = nil
        isCurrentlyLifted = false
        ankleDebugInfo = nil
    }

    private func finalizeWristPad(_ pad: DrumPad) {
        let positions = wristSamples.map(\.position)
        let averagedPosition = averagePosition(positions)

        // Average direction: average the unit vectors, then re-normalize.
        // A consistent swing direction keeps this close to unit length;
        // an inconsistent one shrinks it, which also feeds directly into
        // the tolerance cone below (adaptive calibration — adapt to how
        // consistent the user actually was, not a fixed guess).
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
        let restingLuma = ankleRestingLumaSamples.reduce(0, +) / CGFloat(max(ankleRestingLumaSamples.count, 1))
        let restingEdge = ankleRestingEdgeSamples.reduce(0, +) / CGFloat(max(ankleRestingEdgeSamples.count, 1))
        // Per-person lift threshold: a fraction of the median observed
        // peak deviation, so someone whose resting/lifted appearance
        // contrast is naturally larger or smaller (lighting, sock
        // color) gets a threshold scaled to their own samples.
        let sortedPeaks = anklePeakDeviationSamples.sorted()
        let medianPeak = sortedPeaks.isEmpty ? 12 : sortedPeaks[sortedPeaks.count / 2]
        let liftThreshold = max(medianPeak * 0.4, 3)

        results[pad.rawValue] = PadCalibration(
            jointName: joint,
            location: CGPoint(x: 0.5, y: 0.5),
            radius: pad.defaultRadius,
            restingLuma: restingLuma,
            restingEdgeEnergy: restingEdge,
            liftDeviationThreshold: liftThreshold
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
