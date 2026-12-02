import SwiftUI

/// App entry flow: calibration (choose saved profile or record a new one)
/// -> performance. Owns the single PoseFrameProcessor/HitDetector instance
/// for the whole session so joint tracking state carries over from
/// calibration into play without a restart.
struct AppRootView: View {
    @StateObject private var processor = PoseFrameProcessor()
    @State private var activeProfile: CalibrationProfile?

    var body: some View {
        if let profile = activeProfile {
            PerformanceView(processor: processor, profile: profile) {
                activeProfile = nil
            }
        } else {
            CalibrationView(processor: processor) { profile in
                activeProfile = profile
            }
        }
    }
}
