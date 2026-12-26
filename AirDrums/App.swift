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
    @State private var debug = false
    private let ink = Color(red:0.055,green:0.061,blue:0.078)
    private let accent = Color(red:1,green:0.40,blue:0.19)
    let colors: [Color] = [.cyan,.yellow,.orange,.pink,.mint]
    let labels = ["SN","HH","KD","CR","RD"]
    var body: some View {
        let d = model.view
        VStack(spacing:6) {
            if debug {
                Text(d.title).font(.system(size:54,weight:.black,design:.rounded))
                    .foregroundStyle(d.playing ? Color.mint : Color.white)
                Text(d.detail).font(.system(size:29,weight:.bold)).foregroundStyle(.yellow)
            } else {
                stageHeader(d)
            }
            // Keep the same preview layer and the same normalized coordinate space in both modes.
            GeometryReader { geo in
                let w = min(geo.size.width, geo.size.height*9/16)
                let h = w*16/9
                ZStack(alignment:.topLeading) {
                    CameraView(session:model.camera).frame(width:w,height:h)
                    ForEach(d.pads.indices,id:\.self) { i in
                        let p = d.pads[i]
                        if debug {
                            Capsule().fill(colors[i].opacity(d.flash.contains(i) ? 0.95 : 0.16))
                                .overlay(Capsule().stroke(colors[i],lineWidth:3))
                                .frame(width:w*(i >= 3 ? 0.21 : 0.29),height:30)
                                .position(x:w*p.x,y:h*p.y)
                            if i >= 3 {
                                Text(labels[i]).font(.system(size:18,weight:.black))
                                    .position(x:w*p.x,y:h*p.y)
                            }
                        } else {
                            marker(i,lit:d.flash.contains(i),width:w)
                                .position(x:w*p.x,y:h*p.y)
                        }
                    }
                    if debug || !d.playing {
                        ForEach(d.points.indices,id:\.self) { i in
                            if let p = d.points[i] {
                                Circle().fill(.white).overlay(Circle().stroke(.black,lineWidth:2))
                                    .frame(width:16,height:16).position(x:w*p.x,y:h*p.y)
                            }
                        }
                    }
                }.frame(width:w,height:h).position(x:geo.size.width/2,y:geo.size.height/2)
            }
            if debug { debugFooter(d) } else { stageFooter(d) }
        }
        .lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal,10)
        .foregroundStyle(.white).background((debug ? Color.black : ink).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var modeButton: some View {
        Button { debug.toggle() } label: {
            Label(debug ? "演奏画面" : "デバッグ",systemImage:debug ? "play.fill" : "slider.horizontal.3")
                .font(.system(size:14,weight:.semibold))
                .padding(.horizontal,13).frame(height:34)
                .background(.white.opacity(0.10),in:Capsule())
                .frame(height:44)
        }.buttonStyle(.plain)
    }

    private func stageHeader(_ d: Display) -> some View {
        VStack(spacing:4) {
            HStack(spacing:8) {
                HStack(spacing:3) {
                    ForEach(0..<5) { i in
                        Capsule().fill(accent).frame(width:4,height:CGFloat([10,21,30,16,8][i]))
                    }
                }
                Text("AirDrums").font(.system(size:24,weight:.black,design:.rounded)).italic()
                Spacer()
                modeButton
                if !d.failed {
                    Menu {
                        if d.playing || d.canChangeKit { Button("戻る") { model.action(.back) } }
                        if d.canChangeKit { Button("やり直す") { model.action(.retry) } }
                        Button("最初から",role:.destructive) { model.action(.all) }
                    } label: {
                        Image(systemName:"ellipsis").frame(width:36,height:36)
                            .background(.white.opacity(0.10),in:Circle())
                            .frame(width:44,height:44)
                            .accessibilityLabel("登録の操作")
                    }.tint(.white)
                }
            }
            if d.playing {
                HStack(spacing:8) {
                    Circle().fill(.mint).frame(width:9,height:9)
                    Text(d.title).font(.system(size:20,weight:.bold))
                    Spacer()
                    Text(d.detail).font(.system(size:21,weight:.bold,design:.rounded))
                        .foregroundStyle(d.expanded ? Color.yellow : Color.white)
                }.padding(.vertical,6)
            } else {
                Text(d.title).font(.system(size:46,weight:.black,design:.rounded)).monospacedDigit()
                Text(d.detail).font(.system(size:26,weight:.bold)).foregroundStyle(accent)
            }
        }.padding(.horizontal,8).padding(.bottom,6)
    }

    private func marker(_ i: Int, lit: Bool, width: CGFloat) -> some View {
        let color = colors[i]
        return ZStack {
            Capsule().fill(color).frame(height:lit ? 6 : 3)
            Text(labels[i]).font(.system(size:15,weight:.black,design:.rounded))
                .foregroundStyle(lit ? ink : color)
                .frame(width:40,height:24)
                .background(lit ? color : ink.opacity(0.86),in:Capsule())
                .overlay(Capsule().stroke(color,lineWidth:1.5))
        }.frame(width:width*(i >= 3 ? 0.21 : 0.29))
    }

    @ViewBuilder private func stageFooter(_ d: Display) -> some View {
        if d.failed {
            Button("再起動") { model.start() }.buttonStyle(.borderedProminent).tint(accent)
        } else if d.playing {
            HStack(spacing:6) {
                ForEach(d.expanded ? [3,1,0,2,4] : [1,0,2],id:\.self) { i in
                    let lit = d.flash.contains(i)
                    VStack(spacing:7) {
                        Capsule().fill(colors[i].opacity(lit ? 1 : 0.48)).frame(height:4)
                        Text(Drum.allCases[i].name).font(.system(size:16,weight:.bold))
                            .foregroundStyle(lit ? colors[i] : Color.white.opacity(0.82))
                    }.frame(maxWidth:.infinity)
                }
            }.padding(.vertical,12)
        } else {
            HStack(spacing:10) {
                if d.canChangeKit {
                    Button(d.expanded ? "基本3音に戻す" : "拡張5音を試す") { model.action(.changeKit) }
                    if let title = d.rateButton { Button(title) { model.action(.rate) } }
                } else {
                    Button { model.action(.back) } label: {
                        Label("戻る",systemImage:"chevron.left")
                    }
                    Button { model.action(.retry) } label: {
                        Label("やり直す",systemImage:"arrow.counterclockwise")
                    }
                }
            }.font(.system(size:16,weight:.semibold)).buttonStyle(.bordered)
                .buttonBorderShape(.capsule).controlSize(.large).tint(.white)
                .padding(.vertical,4)
        }
    }

    @ViewBuilder private func debugFooter(_ d: Display) -> some View {
        HStack {
            ForEach(d.expanded ? [3,1,0,2,4] : [1,0,2],id:\.self) { i in
                Text("\(labels[i]) \(d.counts[i])")
                    .font(.system(size:d.expanded ? 22 : 28,weight:.black,design:.rounded)).monospacedDigit()
                    .foregroundStyle(colors[i]).frame(maxWidth:.infinity)
            }
        }
        HStack {
            Text(d.stats).font(.caption.monospacedDigit())
            Spacer(minLength:2)
            modeButton
        }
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
}
