import CoreGraphics
import Vision

enum DrumPad: String, CaseIterable, Codable {
    case kick
    case snare
    case hihatOpen
    case hihatClosed
    case hihatPedal
    case tomHigh
    case tomLow
    case tomFloor
    case crashLeft
    case crashRight
    case ride

    var displayName: String {
        switch self {
        case .kick: return "キック"
        case .snare: return "スネア"
        case .hihatOpen: return "ハイハット(オープン)"
        case .hihatClosed: return "ハイハット(クローズ)"
        case .hihatPedal: return "ハイハットペダル"
        case .tomHigh: return "ハイタム"
        case .tomLow: return "ロータム"
        case .tomFloor: return "フロアタム"
        case .crashLeft: return "クラッシュ(左)"
        case .crashRight: return "クラッシュ(右)"
        case .ride: return "ライド"
        }
    }

    /// Joints that can plausibly trigger this pad. Calibration records
    /// whichever eligible joint produces the clearest hit during capture.
    var eligibleJoints: [VNHumanBodyPoseObservation.JointName] {
        switch self {
        case .kick, .hihatPedal:
            return [.rightAnkle, .leftAnkle]
        case .snare, .hihatOpen, .hihatClosed, .tomHigh, .tomLow, .tomFloor, .ride:
            return [.rightWrist, .leftWrist]
        case .crashLeft:
            return [.leftWrist]
        case .crashRight:
            return [.rightWrist]
        }
    }

    var defaultRadius: CGFloat { 0.12 }

    /// M2 MVP scope, per the development plan. Extend this list for M4
    /// (hihatClosed/hihatPedal, toms, crashLeft/crashRight, ride).
    static let mvpPads: [DrumPad] = [.kick, .snare, .hihatOpen]
}
