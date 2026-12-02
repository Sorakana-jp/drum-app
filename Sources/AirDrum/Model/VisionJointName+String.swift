import Vision

/// JointName wraps a VNRecognizedPointKey, which itself wraps a String.
/// These helpers make it easy to persist/compare joint identity as a
/// plain String (e.g. for JSON calibration profiles).
extension VNHumanBodyPoseObservation.JointName {
    var stringValue: String { rawValue.rawValue }

    init(stringValue: String) {
        self = VNHumanBodyPoseObservation.JointName(rawValue: VNRecognizedPointKey(rawValue: stringValue))
    }
}
