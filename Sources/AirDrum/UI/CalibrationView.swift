import SwiftUI

/// Entry screen for calibration, per development_plan.md §5:
/// 1. Choose "use a saved profile" or "calibrate now".
/// 2. Wait until the whole body is visible, then a short countdown.
/// 3. Guide the user through hitting/stepping each pad (can step back
///    to redo the previous one).
/// 4. On completion, save the profile and hand off to performance mode,
///    or restart the whole thing from scratch.
struct CalibrationView: View {
    @ObservedObject var processor: PoseFrameProcessor
    let onProfileReady: (CalibrationProfile) -> Void

    @State private var mode: Mode = .choosing
    @StateObject private var session = CalibrationSession()
    @State private var savedProfileNames: [String] = []
    @State private var newProfileName: String = ""

    private enum Mode {
        case choosing
        case calibrating // covers waitingForFullBody / countdown / recording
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
            case .calibrating:
                calibratingOverlay
            case .naming:
                namingOverlay
            }
        }
        .onAppear {
            processor.start()
            savedProfileNames = CalibrationStore.shared.listProfileNames()
        }
        .onReceive(processor.$latestPose) { pose in
            guard mode == .calibrating else { return }
            session.updateBodyVisibility(pose: pose)
        }
        .onReceive(processor.$latestCandidates) { candidates in
            guard mode == .calibrating else { return }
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
                mode = .calibrating
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
        .padding()
    }

    @ViewBuilder
    private var calibratingOverlay: some View {
        switch session.phase {
        case .waitingForFullBody:
            waitingForFullBodyOverlay
        case .countdown(let secondsLeft):
            countdownOverlay(secondsLeft: secondsLeft)
        case .recording:
            recordingOverlay
        case .finished:
            // Transition to naming happens via onReceive above; avoid a
            // flash of empty content in the meantime.
            Color.clear
        }
    }

    private var waitingForFullBodyOverlay: some View {
        VStack(spacing: 16) {
            Text("全身を映してください")
                .font(.title.bold())
                .foregroundColor(.white)
            Text("手首・足首・肩・腰が画面に入るように座ってください")
                .foregroundColor(.white.opacity(0.85))
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func countdownOverlay(secondsLeft: Int) -> some View {
        VStack(spacing: 12) {
            Text("準備してください")
                .font(.title2.bold())
                .foregroundColor(.white)
            Text("\(secondsLeft)")
                .font(.system(size: 80, weight: .bold, design: .rounded))
                .foregroundColor(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    if session.canGoToPreviousPad {
                        Button("前のパートに戻る") { session.goToPreviousPad() }
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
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

            Button("やり直す") {
                newProfileName = ""
                session.restart()
                mode = .calibrating
            }
            .buttonStyle(.bordered)
            .tint(.white)
        }
        .padding()
    }
}
