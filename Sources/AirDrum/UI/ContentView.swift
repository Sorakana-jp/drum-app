import SwiftUI

struct ContentView: View {
    @StateObject private var processor = PoseFrameProcessor()

    var body: some View {
        ZStack(alignment: .topLeading) {
            CameraPreviewView(cameraController: processor.cameraController)
                .ignoresSafeArea()

            PoseOverlayView(pose: processor.latestPose)
                .ignoresSafeArea()

            PerformanceHUDView(
                capturedFps: processor.capturedFramesPerSecond,
                processedFps: processor.processedFramesPerSecond,
                latencyMilliseconds: processor.endToEndLatencyMilliseconds,
                cameraPosition: processor.cameraPosition
            )
            .padding()

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button(action: processor.toggleCameraPosition) {
                        Image(systemName: "camera.rotate.fill")
                            .font(.system(size: 28))
                            .padding()
                            .background(Color.black.opacity(0.5))
                            .foregroundColor(.white)
                            .clipShape(Circle())
                    }
                    .padding()
                }
            }
        }
        .background(Color.black)
        .onAppear { processor.start() }
        .statusBarHidden(true)
    }
}
