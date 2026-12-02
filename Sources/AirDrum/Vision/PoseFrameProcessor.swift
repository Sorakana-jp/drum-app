import AVFoundation
import Combine
import CoreGraphics
import CoreVideo
import QuartzCore

/// Captures camera frames, runs Vision pose detection, and (via
/// `HitDetector`) turns joint motion into `HitCandidate`s that callers
/// (calibration or performance views) can consume. This class owns the
/// single `HitDetector` instance so joint velocity state is continuous
/// across the whole capture session.
final class PoseFrameProcessor: ObservableObject {
    @Published private(set) var latestPose: BodyPoseFrame?
    @Published private(set) var capturedFramesPerSecond: Double = 0
    @Published private(set) var processedFramesPerSecond: Double = 0
    @Published private(set) var endToEndLatencyMilliseconds: Double = 0
    @Published private(set) var cameraPosition: AVCaptureDevice.Position = .front
    @Published private(set) var latestCandidates: [HitCandidate] = []

    /// Most recent raw camera buffer and the Vision orientation used
    /// with it, kept for calibration-time ankle image-feature debug
    /// readouts (see CalibrationView/HitDetector.footFeatures).
    private(set) var latestPixelBuffer: CVPixelBuffer?
    private(set) var latestOrientation: CGImagePropertyOrientation = .leftMirrored
    let cameraController = CameraController()
    let hitDetector = HitDetector()
    private let poseDetector = PoseDetector()
    private let detectionQueue = DispatchQueue(label: "airdrum.pose.detection", qos: .userInteractive)

    private var isDetecting = false
    private var captureTimestamps: [CFTimeInterval] = []
    private var processedTimestamps: [CFTimeInterval] = []

    init() {
        cameraController.delegate = self
    }

    func start() {
        cameraController.requestAccessAndStart(position: cameraPosition)
    }

    func toggleCameraPosition() {
        cameraPosition = cameraPosition == .front ? .back : .front
        cameraController.switchCamera()
    }

    private func recordCaptureRate(at timestamp: CFTimeInterval) {
        captureTimestamps.append(timestamp)
        captureTimestamps = captureTimestamps.filter { timestamp - $0 <= 1.0 }
        capturedFramesPerSecond = Double(captureTimestamps.count)
    }

    private func recordProcessedRate(at timestamp: CFTimeInterval) {
        processedTimestamps.append(timestamp)
        processedTimestamps = processedTimestamps.filter { timestamp - $0 <= 1.0 }
        processedFramesPerSecond = Double(processedTimestamps.count)
    }
}

extension PoseFrameProcessor: CameraControllerDelegate {
    func cameraController(_ controller: CameraController, didCapture pixelBuffer: CVPixelBuffer, timestamp: CFTimeInterval) {
        DispatchQueue.main.async { [weak self] in
            self?.recordCaptureRate(at: timestamp)
        }

        let currentPosition = cameraPosition

        detectionQueue.async { [weak self] in
            guard let self else { return }
            guard !self.isDetecting else { return }
            self.isDetecting = true

            let orientation: CGImagePropertyOrientation = currentPosition == .front ? .leftMirrored : .right
            let pose = self.poseDetector.detectBody(in: pixelBuffer, orientation: orientation)
            let finishedAt = CACurrentMediaTime()
            let candidates = pose.map { self.hitDetector.ingest(pose: $0, pixelBuffer: pixelBuffer, orientation: orientation, time: finishedAt) } ?? []
            self.isDetecting = false

            DispatchQueue.main.async {
                self.latestPose = pose
                self.recordProcessedRate(at: finishedAt)
                self.endToEndLatencyMilliseconds = (finishedAt - timestamp) * 1000
            }
            DispatchQueue.main.async {
                self.latestCandidates = candidates
                self.latestPixelBuffer = pixelBuffer
                self.latestOrientation = orientation
            }
        }
    }
}
