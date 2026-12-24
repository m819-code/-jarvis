import SwiftUI
import AppKit

private let cyan = Color(red: 0.35, green: 0.89, blue: 1)
private let dim = Color(red: 0.47, green: 0.64, blue: 0.73)
private let navy = Color(red: 0.025, green: 0.07, blue: 0.11)
private let line = Color(red: 0.12, green: 0.26, blue: 0.33)

@main
@MainActor
struct JarvisApp: App {
    @StateObject private var core = Core()
    var body: some Scene {
        WindowGroup("JARVIS • Mac Core") {
            Dashboard(core: core)
                .frame(minWidth: 860, minHeight: 600)
                .preferredColorScheme(.dark)
                .onAppear { core.checkAI() }
                .onDisappear { core.stop() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("JARVIS") {
                Button("音声システム起動") { core.start() }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("マイク停止") { core.stop() }.keyboardShortcut("m", modifiers: [.command, .option])
                Button("ログ消去") { core.clear() }
            }
        }
    }
}

@MainActor
struct Dashboard: View {
    @ObservedObject var core: Core
    @State private var command = ""
    @State private var settings = false
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 20) {
                VStack(spacing: 15) {
                    Spacer(minLength: 12)
                    CoreGraphic(state: core.state)
                        .frame(maxWidth: 440, maxHeight: 440)
                        .aspectRatio(1, contentMode: .fit)
                    Text(core.state).font(.system(size: 12, weight: .semibold, design: .monospaced)).tracking(3).foregroundStyle(cyan)
                    Text(core.detail)
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400, minHeight: 36)
                    if !core.transcript.isEmpty {
                        Text(core.transcript).font(.system(size: 15)).foregroundStyle(cyan).multilineTextAlignment(.center).lineLimit(3)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 10) {
                        Button(action: { core.start() }) {
                            Label("音声システム起動", systemImage: "mic.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CoreButton(primary: true))
                        .disabled(core.running || core.state == "AUTHORIZING" || core.state == "THINKING" || core.state == "SPEAKING")
                        Button(action: { core.stop() }) {
                            Label("停止", systemImage: "stop.fill").frame(maxWidth: 80)
                        }
                        .buttonStyle(CoreButton()).disabled(!core.running && core.state != "AUTHORIZING" && core.state != "SPEAKING" && core.state != "THINKING")
                    }
                    Toggle("「ジャービス」で応答", isOn: $core.wakeEnabled).toggleStyle(.switch).font(.system(size: 12)).onChange(of: core.wakeEnabled) { _ in core.changeWakeMode() }
                    Text("初回マイク許可が必要です。スリープ中の待機は保証されません。")
                        .font(.system(size: 10)).foregroundStyle(dim).multilineTextAlignment(.center)
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 24).fill(navy))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(line))
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("COMMUNICATION").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(2).foregroundStyle(cyan)
                            Text("会話ログ").font(.system(size: 23, weight: .semibold))
                        }
                        Spacer()
                        Button(action: { core.clear() }) { Image(systemName: "trash").font(.system(size: 15)).padding(8) }.buttonStyle(.plain).help("会話ログを消去")
                    }
                    Divider().overlay(line)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(core.turns) { turn in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(turn.role).font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1.5).foregroundStyle(turn.role == "YOU" ? .white : cyan)
                                        Text(turn.content).font(.system(size: 14)).foregroundStyle(turn.role == "SYSTEM" ? dim : .white.opacity(0.91)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                    }.padding(13).background(RoundedRectangle(cornerRadius: 12).fill(turn.role == "YOU" ? Color.white.opacity(0.055) : cyan.opacity(0.035))).id(turn.id)
                                }
                            }
                        }.onChange(of: core.turns.last?.id) { _ in
                            if let last = core.turns.last { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) } }
                        }
                    }
                    HStack(spacing: 10) {
                        TextField("JARVISに指示を入力", text: $command).textFieldStyle(.plain)
                            .padding(13).background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.25)))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(line)).focused($focus).onSubmit(send)
                        Button(action: send) { Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold)).frame(width: 34) }.buttonStyle(CoreButton(primary: true)).disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || core.state == "SPEAKING" || core.state == "THINKING")
                    }
                    Text("会話ログはアプリ内のみ。患者情報・機密情報は入力しないでください。").font(.system(size: 10)).foregroundStyle(dim)
                }
                .padding(20)
                .frame(width: 370)
                .background(RoundedRectangle(cornerRadius: 24).fill(navy))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(line))
            }.padding(22)
            HStack {
                Circle().fill(core.modelReady ? Color.green : Color.orange).frame(width: 7, height: 7)
                Text(core.modelReady ? "LOCAL AI  •  \(core.model)" : "BASIC CORE  •  \(core.connection)").font(.system(size: 11, design: .monospaced)).foregroundStyle(dim)
                Spacer()
                Text("LOCAL-FIRST  /  NO PAID API").font(.system(size: 10, design: .monospaced)).tracking(1).foregroundStyle(dim)
            }.padding(.horizontal, 24).padding(.bottom, 18)
        }
        .background(Color(red: 0.012, green: 0.027, blue: 0.045))
        .sheet(isPresented: $settings) { Preferences(core: core).frame(width: 520).preferredColorScheme(.dark) }
    }
    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("JARVIS").font(.system(size: 27, weight: .bold, design: .monospaced)).tracking(7)
                Text("PERSONAL ASSISTANT  /  MAC CORE").font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(1.5).foregroundStyle(dim)
            }
            Spacer()
            Button { NSWorkspace.shared.open(URL(string: "https://chatgpt.com/")!) } label: { Label("ChatGPT", systemImage: "arrow.up.right") }.buttonStyle(CoreButton())
            Button { settings = true } label: { Label("設定", systemImage: "gearshape") }.buttonStyle(CoreButton())
        }.padding(.leading, 88).padding(.trailing, 24).padding(.top, 25).padding(.bottom, 4)
    }
    private func send() {
        let value = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, core.state != "THINKING", core.state != "SPEAKING" else { return }
        command = ""; core.submit(value)
    }
}

struct CoreButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 9).fill(primary ? cyan.opacity(configuration.isPressed ? 0.34 : 0.19) : Color.white.opacity(configuration.isPressed ? 0.12 : 0.04)))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(primary ? cyan.opacity(0.65) : line))
            .foregroundStyle(primary ? cyan : .white.opacity(0.85))
    }
}

struct CoreGraphic: View {
    let state: String
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0/30.0, paused: reduced)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let d = min(size.width, size.height), c = CGPoint(x: size.width/2, y: size.height/2)
                let active = ["LISTENING","SPEAKING","THINKING"].contains(state)
                let speed = active ? 1.5 : 0.45
                let phase = reduced ? 0 : t.truncatingRemainder(dividingBy: 600)*speed
                let accent = state == "ERROR" ? Color.orange : cyan
                func circle(_ radius: Double) -> Path { Path(ellipseIn: CGRect(x:c.x-d*radius,y:c.y-d*radius,width:d*radius*2,height:d*radius*2)) }
                context.fill(circle(0.46), with: .radialGradient(Gradient(colors: [accent.opacity(0.15), .clear]), center: c, startRadius: 0, endRadius: d*0.46))
                for r in [0.47, 0.43, 0.38, 0.31, 0.25, 0.18] { context.stroke(circle(r), with: .color(accent.opacity(0.22)), lineWidth: 1) }
                for i in 0..<96 {
                    let a = Double(i)*Double.pi/48+phase*0.03
                    let long = i%8==0
                    var p=Path()
                    let r1=d*(long ? 0.445 : 0.463), r2=d*0.482
                    p.move(to: CGPoint(x:c.x+cos(a)*r1,y:c.y+sin(a)*r1))
                    p.addLine(to: CGPoint(x:c.x+cos(a)*r2,y:c.y+sin(a)*r2))
                    context.stroke(p, with: .color(accent.opacity(long ? 0.88 : 0.3)), lineWidth: long ? 2 : 1)
                }
                for i in 0..<6 {
                    let a=Double(i)*60+phase*11
                    var p=Path(); p.addArc(center:c,radius:d*0.398,startAngle:.degrees(a),endAngle:.degrees(a+36),clockwise:false)
                    context.stroke(p, with:.color(accent.opacity(0.85)),style:StrokeStyle(lineWidth:3,lineCap:.round))
                    var q=Path(); q.addArc(center:c,radius:d*0.337,startAngle:.degrees(-a),endAngle:.degrees(-a+22),clockwise:false)
                    context.stroke(q, with:.color(accent.opacity(0.40)),style:StrokeStyle(lineWidth:7,lineCap:.round))
                }
                for i in 0..<64 {
                    let a=Double(i)*Double.pi/32-phase*0.1
                    let wave = active && !reduced ? (sin(t*5+Double(i)*0.7)+1)*0.5 : 0.17
                    let r=d*0.26, outer=r+d*(0.008+wave*0.04)
                    var p=Path(); p.move(to:CGPoint(x:c.x+cos(a)*r,y:c.y+sin(a)*r)); p.addLine(to:CGPoint(x:c.x+cos(a)*outer,y:c.y+sin(a)*outer))
                    context.stroke(p,with:.color(accent.opacity(0.65)),lineWidth:2)
                }
                context.fill(circle(0.205),with:.radialGradient(Gradient(colors:[accent.opacity(0.18),navy]),center:c,startRadius:0,endRadius:d*0.205))
                context.stroke(circle(0.205),with:.color(accent.opacity(0.75)),lineWidth:1.4)
            }
        }
        .overlay {
            VStack(spacing: 8) {
                Image(systemName: state == "SPEAKING" ? "waveform" : state == "LISTENING" ? "mic.fill" : "circle.hexagongrid.fill").font(.system(size: 27)).foregroundStyle(cyan)
                Text("JARVIS").font(.system(size: 20, weight: .semibold, design: .monospaced)).tracking(4).foregroundStyle(.white)
            }
        }
        .accessibilityLabel("JARVISコア \(state)")
    }
}

@MainActor
struct Preferences: View {
    @ObservedObject var core: Core
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("システム設定").font(.title2.bold()); Spacer(); Button("完了") { dismiss() }.buttonStyle(CoreButton(primary: true)) }
            GroupBox("ローカルAI") {
                VStack(alignment: .leading, spacing: 9) {
                    Picker("モデル", selection: $core.model) {
                        Text("軽量 1.5B").tag("qwen2.5:1.5b")
                        Text("標準 3B").tag("qwen2.5:3b")
                        Text("高性能 7B").tag("qwen2.5:7b")
                    }
                    HStack {
                        Text(core.connection).foregroundStyle(core.modelReady ? .green : dim)
                        Spacer()
                        Button("接続テスト") { core.checkAI() }
                    }
                    Text("Ollamaを起動し、同梱のAI準備.commandでモデルを取得してください。推論先はこのMacの127.0.0.1のみです。").font(.caption).foregroundStyle(dim)
                    Link("Ollama公式ダウンロード", destination: URL(string:"https://ollama.com/download/mac")!)
                }.padding(6)
            }
            GroupBox("音声・プライバシー") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("端末内認識のみ（推奨）", isOn: $core.onDeviceOnly).onChange(of: core.onDeviceOnly) { _ in core.changePrivacy() }
                    Text("OFFではAppleの音声認識サービスに音声が送られる場合があります。機密情報の利用は禁止です。").font(.caption).foregroundStyle(dim)
                    Toggle("応答を読み上げる", isOn: $core.voiceEnabled)
                    Picker("日本語音声", selection: $core.selectedVoice) {
                        Text("システム既定").tag("")
                        ForEach(core.voices,id:\.identifier) { voice in Text(voice.name).tag(voice.identifier) }
                    }
                    Button("読み上げテスト") { core.voiceTest() }
                }.padding(6)
            }
            Text("公式ChatGPTへのリンクは別画面を開きます。ChatGPTのアカウントや記憶とは接続していません。").font(.caption).foregroundStyle(dim)
        }.padding(24).background(navy)
    }
}
