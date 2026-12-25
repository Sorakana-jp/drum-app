// AirDrums: large, high-contrast cues above a full, uncropped portrait preview.
import SwiftUI
import AVFoundation

final class Mirror: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    override func layoutSubviews() {
        super.layoutSubviews()
        if let c = preview.connection {
            c.videoOrientation = .portrait
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
    }
}
struct CameraView: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> Mirror {
        let v = Mirror()
        v.preview.videoGravity = .resizeAspect
        v.preview.session = session
        return v
    }
    func updateUIView(_ uiView: Mirror,context: Context) {}
}

@main struct AirDrumsApp: App {
    @StateObject private var model = Session()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Screen(model:model)
                .onChange(of:phase,initial:true) { _,state in
                    if state == .active { model.start() }
                    if state == .background { model.stop() }
                    UIApplication.shared.isIdleTimerDisabled = state == .active
                }
                .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { note in
                    guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
                    if raw == AVAudioSession.InterruptionType.began.rawValue { model.stop() }
                    else if phase == .active { model.start() }
                }
        }
    }
}

struct Screen: View {
    @ObservedObject var model: Session
    let colors: [Color] = [.cyan,.yellow,.orange,.pink,.mint]
    let labels = ["SN","HH","KD","CR","RD"]
    var body: some View {
        let d = model.view
        VStack(spacing:6) {
            Text(d.title).font(.system(size:54,weight:.black,design:.rounded))
                .foregroundStyle(d.playing ? Color.mint : Color.white)
            Text(d.detail).font(.system(size:29,weight:.bold)).foregroundStyle(.yellow)
            GeometryReader { geo in
                let w = min(geo.size.width, geo.size.height*9/16)
                let h = w*16/9
                ZStack(alignment:.topLeading) {
                    CameraView(session:model.camera).frame(width:w,height:h)
                    ForEach(d.pads.indices,id:\.self) { i in
                        let p = d.pads[i]
                        Capsule().fill(colors[i].opacity(d.flash.contains(i) ? 0.95 : 0.16))
                            .overlay(Capsule().stroke(colors[i],lineWidth:3))
                            .frame(width:w*(i >= 3 ? 0.21 : 0.29),height:30)
                            .position(x:w*p.x,y:h*p.y)
                        if i >= 3 {
                            Text(labels[i]).font(.system(size:18,weight:.black))
                                .position(x:w*p.x,y:h*p.y)
                        }
                    }
                    ForEach(d.points.indices,id:\.self) { i in
                        if let p = d.points[i] {
                            Circle().fill(.white).overlay(Circle().stroke(.black,lineWidth:2))
                                .frame(width:16,height:16).position(x:w*p.x,y:h*p.y)
                        }
                    }
                }.frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2)
            }
            HStack {
                ForEach(d.expanded ? [3,1,0,2,4] : [1,0,2],id:\.self) { i in
                    Text("\(labels[i]) \(d.counts[i])")
                        .font(.system(size:d.expanded ? 22 : 28,weight:.black,design:.rounded)).monospacedDigit()
                        .foregroundStyle(colors[i]).frame(maxWidth:.infinity)
                }
            }
            Text(d.stats).font(.caption.monospacedDigit())
            HStack {
                if d.failed { Button("再起動") { model.start() } }
                else {
                    Button("戻る") { model.action(.back) }
                    Button(d.playing ? "再計測" : "やり直す") { model.action(d.playing ? .clear : .retry) }
                    Button("最初から") { model.action(.all) }
                }
            }.buttonStyle(.borderedProminent).controlSize(.large)
            HStack {
                if d.canChangeKit {
                    Button(d.expanded ? "基本3音に戻す" : "拡張5音を試す") { model.action(.changeKit) }
                }
                if let title = d.rateButton { Button(title) { model.action(.rate) } }
                Button("ログ作成") { model.action(.save) }
                if let log = d.log { ShareLink(item:log) { Text("CSVを共有") } }
            }.font(.footnote).padding(.vertical,4)
        }
        .lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal,10)
        .foregroundStyle(.white).background(Color.black.ignoresSafeArea()).preferredColorScheme(.dark)
    }
}
