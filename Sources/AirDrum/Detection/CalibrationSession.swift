import CoreGraphics
import Foundation
import QuartzCore
import Vision

/// Drives the "hit/step each pad to record its position" flow described
/// in development_plan.md §5. For each pad in `pads`, waits for a chosen
/// number of HitCandidates on one of that pad's `eligibleJoints`, averages
/// their positions, and stores the result as a `PadCalibration`. Advances
/// to the next pad automatically once enough samples are collected.
final class CalibrationSession: ObservableObject {
    enum Phase: Equatable {
        case recording(pad: DrumPad, collected: Int, needed: Int)
        case finished
    }

    @Published private(set) var phase: Phase
    @Published private(set) var completedPads: [DrumPad] = []

    /// Pads to calibrate, in guided order. Defaults to the M2 MVP scope.
    private let pads: [DrumPad]
    /// Hits required per pad before moving on. development_plan.md §5
    /// suggests 1-3 repetitions.
    private let samplesPerPad: Int

    private var samples: [CGPoint] = []
    private var currentIndex = 0
    private var results: [String: PadCalibration] = [:]

    init(pads: [DrumPad] = DrumPad.mvpPads, samplesPerPad: Int = 2) {
        self.pads = pads
        self.samplesPerPad = samplesPerPad
        self.phase = pads.isEmpty
            ? .finished
            : .recording(pad: pads[0], collected: 0, needed: samplesPerPad)
    }

    var currentPad: DrumPad? {
        guard case .recording(let pad, _, _) = phase else { return nil }
        return pad
    }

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
        advance(after: pad)
    }

    /// Redo the current pad from scratch.
    func retryCurrentPad() {
        guard case .recording(let pad, _, let needed) = phase else { return }
        samples.removeAll()
        phase = .recording(pad: pad, collected: 0, needed: needed)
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

    /// Builds the finished profile. Call only once `phase == .finished`.
    func buildProfile(named name: String) -> CalibrationProfile {
        CalibrationProfile(id: name, createdAt: Date(), pads: results)
    }
}
