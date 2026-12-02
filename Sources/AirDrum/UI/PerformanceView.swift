import SwiftUI

/// Live performance screen, per development_plan.md §4.2:
/// camera feed stays visible (faint) behind the UI, each pad shows a
/// subtle flash when hit, and the display stays minimal during normal
/// play (debug skeleton overlay is opt-in, not shown here).
struct PerformanceView: View {
    @ObservedObject var processor: PoseFrameProcessor
    let profile: CalibrationProfile
    let onRecalibrate: () -> Void

    // DrumAudioEngine is a plain class (not ObservableObject) since its
    // internal AVAudioEngine/buffer state never needs to drive SwiftUI
    // view updates; a class-backed @State keeps one instance per view.
    @State private var audioEngine = DrumAudioEngine()
    @State private var flashingPads: Set<DrumPad> = []
    @State private var showDebugOverlay = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            CameraPreviewView(cameraController: processor.cameraController)
                .ignoresSafeArea()
                .opacity(0.5)

            if showDebugOverlay {
                PoseOverlayView(pose: processor.latestPose)
                    .ignoresSafeArea()
            }

            hitFlashOverlay
                .ignoresSafeArea()

            PerformanceHUDView(
                capturedFps: processor.capturedFramesPerSecond,
                processedFps: processor.processedFramesPerSecond,
                latencyMilliseconds: processor.endToEndLatencyMilliseconds,
                cameraPosition: processor.cameraPosition
            )
            .onTapGesture { showDebugOverlay.toggle() }
            .padding()

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button("再キャリブレーション", action: onRecalibrate)
                        .buttonStyle(.bordered)
                        .tint(.white)
                        .padding()
                }
            }
        }
        .background(Color.black)
        .onAppear { processor.start() }
        .onReceive(processor.$latestCandidates) { candidates in
            let events = processor.hitDetector.matchEvents(candidates: candidates, profile: profile)
            for event in events {
                audioEngine.play(pad: event.pad)
                flash(event.pad)
            }
        }
        .statusBarHidden(true)
    }

    private var hitFlashOverlay: some View {
        VStack {
            Spacer()
            HStack(spacing: 12) {
                ForEach(DrumPad.allCases.filter { profile.calibration(for: $0) != nil }, id: \.self) { pad in
                    Text(pad.displayName)
                        .font(.caption.bold())
                        .padding(8)
                        .background(flashingPads.contains(pad) ? Color.yellow.opacity(0.9) : Color.white.opacity(0.15))
                        .foregroundColor(flashingPads.contains(pad) ? .black : .white)
                        .cornerRadius(8)
                }
            }
            .padding(.bottom, 40)
        }
    }

    private func flash(_ pad: DrumPad) {
        flashingPads.insert(pad)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            flashingPads.remove(pad)
        }
    }
}
