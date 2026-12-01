import AVFoundation
import SwiftUI

struct PerformanceHUDView: View {
    let capturedFps: Double
    let processedFps: Double
    let latencyMilliseconds: Double
    let cameraPosition: AVCaptureDevice.Position

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(cameraPosition == .front ? "Camera: Front" : "Camera: Back")
            Text(String(format: "Capture: %.1f fps", capturedFps))
            Text(String(format: "Pose: %.1f fps", processedFps))
            Text(String(format: "Latency: %.0f ms", latencyMilliseconds))
        }
        .font(.system(.footnote, design: .monospaced))
        .foregroundColor(.white)
        .padding(8)
        .background(Color.black.opacity(0.4))
        .cornerRadius(8)
    }
}
