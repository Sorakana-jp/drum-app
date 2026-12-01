import Vision
import CoreVideo
import CoreGraphics
import QuartzCore

struct BodyPoseFrame {
    let points: [VNHumanBodyPoseObservation.JointName: (location: CGPoint, confidence: Float)]
    let inferenceMilliseconds: Double
}

final class PoseDetector {
    private let sequenceHandler = VNSequenceRequestHandler()
    private let minimumConfidence: VNConfidence = 0.2

    func detectBody(in pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> BodyPoseFrame? {
        let request = VNDetectHumanBodyPoseRequest()
        let start = CACurrentMediaTime()

        do {
            try sequenceHandler.perform([request], on: pixelBuffer, orientation: orientation)
        } catch {
            return nil
        }

        let elapsedMilliseconds = (CACurrentMediaTime() - start) * 1000

        guard let observation = request.results?.first as? VNHumanBodyPoseObservation,
              let allPoints = try? observation.recognizedPoints(.all) else {
            return BodyPoseFrame(points: [:], inferenceMilliseconds: elapsedMilliseconds)
        }

        var points: [VNHumanBodyPoseObservation.JointName: (location: CGPoint, confidence: Float)] = [:]
        for (name, point) in allPoints where point.confidence >= minimumConfidence {
            points[name] = (point.location, point.confidence)
        }

        return BodyPoseFrame(points: points, inferenceMilliseconds: elapsedMilliseconds)
    }
}
