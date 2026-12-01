import SwiftUI
import Vision

struct PoseOverlayView: View {
    let pose: BodyPoseFrame?

    private static let connections: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
        (.leftShoulder, .rightShoulder),
        (.leftShoulder, .leftElbow),
        (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow),
        (.rightElbow, .rightWrist),
        (.leftShoulder, .leftHip),
        (.rightShoulder, .rightHip),
        (.leftHip, .rightHip),
        (.leftHip, .leftKnee),
        (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee),
        (.rightKnee, .rightAnkle),
        (.neck, .leftShoulder),
        (.neck, .rightShoulder),
        (.neck, .nose)
    ]

    var body: some View {
        Canvas { context, size in
            guard let pose else { return }

            for (startJoint, endJoint) in Self.connections {
                guard let start = pose.points[startJoint], let end = pose.points[endJoint] else { continue }
                var path = Path()
                path.move(to: convert(start.location, in: size))
                path.addLine(to: convert(end.location, in: size))
                context.stroke(path, with: .color(.green), lineWidth: 3)
            }

            for (_, point) in pose.points {
                let position = convert(point.location, in: size)
                let radius: CGFloat = 5
                let rect = CGRect(x: position.x - radius, y: position.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(.yellow))
            }
        }
        .allowsHitTesting(false)
    }

    private func convert(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: (1 - point.y) * size.height)
    }
}
