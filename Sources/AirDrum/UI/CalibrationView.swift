import SwiftUI
import Vision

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

    /// Applies the profile's per-pad adaptive thresholds (speed
    /// threshold for swings, resting/raised range for pedals — see
    /// HitDetector.applyAdaptiveThresholds) to the SAME HitDetector that
    /// will run during performance, then hands the profile off.
    private func activateProfile(_ profile: CalibrationProfile) {
        processor.hitDetector.applyAdaptiveThresholds(from: profile)
        onProfileReady(profile)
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
            session.ingestAnkleFrame(
                pose: pose,
                pixelBuffer: processor.latestPixelBuffer,
                orientation: processor.latestOrientation
            )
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
                            activateProfile(profile)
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
            Text("椅子に座り、画面に手首・肘・足首・肩・腰が入るようにiPhoneを正面に設置してください\n(目安: 距離1.2〜1.8m、やや高め・見下ろし気味の角度)")
                .foregroundColor(.white.opacity(0.85))
                .multilineTextAlignment(.center)

            if !session.missingJoints.isEmpty {
                Text("見えていません: \(missingJointsDescription)")
                    .font(.footnote)
                    .foregroundColor(.yellow)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var missingJointsDescription: String {
        session.missingJoints.map(jointDisplayName).joined(separator: "・")
    }

    private func jointDisplayName(_ joint: VNHumanBodyPoseObservation.JointName) -> String {
        switch joint {
        case .leftWrist: return "左手首"
        case .rightWrist: return "右手首"
        case .leftElbow: return "左肘"
        case .rightElbow: return "右肘"
        case .leftAnkle: return "左足首"
        case .rightAnkle: return "右足首"
        case .leftShoulder: return "左肩"
        case .rightShoulder: return "右肩"
        case .leftHip: return "左腰"
        case .rightHip: return "右腰"
        default: return joint.stringValue
        }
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
                Text(instructionText(for: pad))
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text("\(collected) / \(needed) 回")
                    .foregroundColor(.white.opacity(0.85))

                if isAnklePad(pad) {
                    ankleDebugView
                }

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

    private func isAnklePad(_ pad: DrumPad) -> Bool {
        pad.eligibleJoints.contains(.leftAnkle) || pad.eligibleJoints.contains(.rightAnkle)
    }

    /// Live numeric/visual readout of the ankle tracking state, so it's
    /// obvious whether the camera is seeing the foot's APPEARANCE change
    /// at all (approach "A" — see FootROIAnalyzer.swift) versus the
    /// threshold just being off. `deviation` is how different the
    /// current frame's foot-region brightness/texture looks from the
    /// calibrated resting baseline; CalibrationSession's liftDeadband
    /// (8) is the bar for counting as "lifted".
    private var ankleDebugView: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let info = session.ankleDebugInfo {
                Text(info.isLifted ? "検出中: 足を上げています" : "待機中: 足は下がっています")
                    .font(.caption.bold())
                    .foregroundColor(info.isLifted ? .yellow : .white.opacity(0.7))
                GeometryReader { geo in
                    ZStack(alignment: .bottom) {
                        Color.white.opacity(0.15)
                        Capsule()
                            .fill(info.isLifted ? Color.yellow : Color.green)
                            .frame(height: max(4, min(geo.size.height, geo.size.height * (info.deviation / 40))))
                    }
                }
                .frame(width: 40, height: 80)
                .cornerRadius(6)
                Text(String(format: "deviation: %.1f (resting luma: %.1f)", info.deviation, info.restingLuma))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.white.opacity(0.6))
            } else {
                Text("足が検出されていません")
                    .font(.caption)
                    .foregroundColor(.yellow)
            }
        }
        .padding(.vertical, 4)
    }

    private func instructionText(for pad: DrumPad) -> String {
        switch pad {
        case .kick, .hihatPedal: return "次は「\(pad.displayName)」を踏んでください(持ち上げてから踏み込む動作を繰り返してください)"
        default: return "次は「\(pad.displayName)」を叩いてください"
        }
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
                    activateProfile(profile)
                }
                .buttonStyle(.borderedProminent)

                Button("保存せず今回だけ使う") {
                    let profile = session.buildProfile(named: newProfileName)
                    activateProfile(profile)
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
