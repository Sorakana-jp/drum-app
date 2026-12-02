import SwiftUI

/// Entry screen for calibration, per development_plan.md §5:
/// 1. Choose "use a saved profile" or "calibrate now".
/// 2. If calibrating, guide the user through hitting/stepping each pad.
/// 3. On completion, save the profile and hand off to performance mode.
struct CalibrationView: View {
    @ObservedObject var processor: PoseFrameProcessor
    let onProfileReady: (CalibrationProfile) -> Void

    @State private var mode: Mode = .choosing
    @StateObject private var session = CalibrationSession()
    @State private var savedProfileNames: [String] = []
    @State private var newProfileName: String = ""

    private enum Mode {
        case choosing
        case recording
        case naming
    }

    var body: some View {
        ZStack {
            CameraPreviewView(cameraController: processor.cameraController)
                .ignoresSafeArea()

            Color.black.opacity(mode == .choosing ? 0.55 : 0.25)
                .ignoresSafeArea()

            switch mode {
            case .choosing:
                choosingOverlay
            case .recording:
                recordingOverlay
            case .naming:
                namingOverlay
            }
        }
        .onAppear {
            processor.start()
            savedProfileNames = CalibrationStore.shared.listProfileNames()
        }
        .onReceive(processor.$latestCandidates) { candidates in
            guard mode == .recording else { return }
            session.ingest(candidates: candidates)
            if session.phase == .finished {
                mode = .naming
            }
        }
        .statusBarHidden(true)
    }

    private var choosingOverlay: some View {
        VStack(spacing: 20) {
            Text("AirDrum")
                .font(.largeTitle.bold())
                .foregroundColor(.white)

            if savedProfileNames.isEmpty {
                Text("保存済みのキャリブレーションはありません")
                    .foregroundColor(.white.opacity(0.8))
            } else {
                Text("保存済みのキャリブレーションを使う")
                    .foregroundColor(.white.opacity(0.8))
                ForEach(savedProfileNames, id: \.self) { name in
                    Button(name) {
                        if let profile = CalibrationStore.shared.load(name: name) {
                            onProfileReady(profile)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Button("新しくキャリブレーションする") {
                mode = .recording
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
        .padding()
    }

    private var recordingOverlay: some View {
        VStack(spacing: 16) {
            if let pad = session.currentPad, case .recording(_, let collected, let needed) = session.phase {
                Text("次は「\(pad.displayName)」を叩いてください")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text("\(collected) / \(needed) 回")
                    .foregroundColor(.white.opacity(0.85))

                HStack(spacing: 16) {
                    Button("スキップ") { session.skipCurrentPad() }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    Button("やり直す") { session.retryCurrentPad() }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
            }

            Spacer().frame(height: 8)

            Text("完了したパッド: \(session.completedPads.map { $0.displayName }.joined(separator: ", "))")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.7))
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 80)
    }

    private var namingOverlay: some View {
        VStack(spacing: 20) {
            Text("キャリブレーション完了！")
                .font(.title.bold())
                .foregroundColor(.white)

            TextField("プロファイル名", text: $newProfileName)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 40)
                .onAppear {
                    if newProfileName.isEmpty {
                        newProfileName = "profile-\(Int(Date().timeIntervalSince1970))"
                    }
                }

            HStack(spacing: 16) {
                Button("保存して使う") {
                    let profile = session.buildProfile(named: newProfileName)
                    CalibrationStore.shared.save(profile)
                    onProfileReady(profile)
                }
                .buttonStyle(.borderedProminent)

                Button("保存せず今回だけ使う") {
                    let profile = session.buildProfile(named: newProfileName)
                    onProfileReady(profile)
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
        }
        .padding()
    }
}
