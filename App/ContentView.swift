import SwiftUI
import ReplayKit

struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var pip = PiPSubtitleManager()
    @State private var pipDebug = "-"

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                header
                subtitleCard
                broadcastCard
                loginCard
                keysCard
            }
            .padding(24)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            pip.onDebug = { text in pipDebug = text }
        }
        .onChange(of: model.subtitleZh) { _ in
            pip.update(zh: model.subtitleZh, ja: model.subtitleJa)
        }
        .onChange(of: model.subtitleJa) { _ in
            pip.update(zh: model.subtitleZh, ja: model.subtitleJa)
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("直播翻譯")
                    .font(.largeTitle.bold())
                    .foregroundColor(.white)
                Text("iPad 版 · 藍牙耳機 · 後台捉聲 · 唔使開電腦 · v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                    .font(.subheadline)
                    .foregroundColor(.gray)
            }
            Spacer()
            Text(model.isBroadcasting ? "翻譯緊" : "未開始")
                .font(.caption.bold())
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(model.isBroadcasting ? Color.red : Color.white.opacity(0.15))
                .foregroundColor(.white)
                .clipShape(Capsule())
        }
    }

    private var subtitleCard: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.white.opacity(0.08))
                PiPHostView(pip: pip)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                VStack(spacing: 8) {
                    Text(model.subtitleZh.isEmpty ? "字幕會顯示喺呢度" : model.subtitleZh)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                    if !model.subtitleJa.isEmpty {
                        Text(model.subtitleJa)
                            .font(.system(size: 18))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(20)
            }
            Text(model.broadcastStatus)
                .font(.footnote)
                .foregroundColor(.gray)
            Button {
                if pip.isActive { pip.stop() } else { pip.start() }
            } label: {
                Label("子母畫面字幕（浮喺 YouTube 上面）", systemImage: "pip.enter")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            Button {
                model.aiPolishOn.toggle()
            } label: {
                Label(model.aiPolishOn ? "AI 潤飾：開（字幕會自動變自然）" : "AI 潤飾：關（只用 DeepL 快版）",
                      systemImage: model.aiPolishOn ? "sparkles" : "sparkles.slash")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .tint(model.aiPolishOn ? .green : .gray)
        }
    }

    private var broadcastCard: some View {
        card(title: "開始翻譯") {
            VStack(alignment: .leading, spacing: 10) {
                Text("1. 先撳上面紅色掣開子母畫面字幕")
                Text("2. 撳下面圓圈掣，揀 LiveTranslate 開始廣播")
                Text("3. 戴好藍牙耳機，返去 YouTube 睇直播")
                Text("睇完記得停止廣播，唔係 AssemblyAI 會繼續計時間。")
                    .foregroundColor(.orange)
                Text("診斷：key \(model.assemblyKey.isEmpty ? "冇" : "有") · 廣播連接 \(model.extensionConnected ? "已連" : "未連") · 音訊幀 \(model.frameCount) · 音量 \(String(format: "%.3f", model.peakRMS)) · ASR \(model.asrStatus)")
                Text(model.extStats)
                Text(model.asrDebug)
                Text(pipDebug)
                    .font(.caption).foregroundColor(.gray)
                BroadcastPickerView()
                    .frame(height: 54)
                    .background(Color.white.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .font(.body)
            .foregroundColor(.white)
        }
    }

    private var loginCard: some View {
        card(title: "電郵登入同步") {
            VStack(spacing: 12) {
                if let account = model.accountEmail {
                    HStack {
                        Text("已登入：\(account)").foregroundColor(.white)
                        Spacer()
                        Button("登出") { model.logout() }
                    }
                } else {
                    TextField("電郵地址", text: $model.email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .autocapitalization(.none)
                        .fieldStyle()
                    SecureField("登入密碼", text: $model.password)
                        .fieldStyle()
                    HStack(spacing: 12) {
                        Button("登入") { model.login() }
                            .buttonStyle(.borderedProminent).tint(.red)
                        Button("註冊") { model.register() }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                SecureField("備份密碼（加密 key 用，同 Android 版一樣）",
                            text: $model.passphrase)
                    .fieldStyle()
                    .onSubmit { model.passphraseEntered() }
                Button("入好備份密碼，自動同步") { model.passphraseEntered() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(model.syncStatus)
                    .font(.footnote).foregroundColor(.gray)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var keysCard: some View {
        card(title: "API Key 設定") {
            VStack(spacing: 12) {
                SecureField("AssemblyAI key", text: $model.assemblyKey)
                    .fieldStyle()
                    .onChange(of: model.assemblyKey) { _ in model.keysChanged() }
                SecureField("DeepL key（連 :fx 尾一齊貼）", text: $model.deeplKey)
                SecureField("OpenRouter key（AI 潤飾，免費申請，唔填就唔用）", text: $model.geminiKey)
                    .onChange(of: model.geminiKey) { _ in model.keysChanged() }
                    .fieldStyle()
                    .onChange(of: model.deeplKey) { _ in model.keysChanged() }
                Text("登入同步之後會自動填返，唔使手動貼。Key 只存喺呢部 iPad，同步上雲端嗰陣係加密咗嘅。")
                    .font(.footnote).foregroundColor(.gray)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func card<Content: View>(title: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).foregroundColor(.white)
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

private extension View {
    func fieldStyle() -> some View {
        self
            .padding(14)
            .background(Color.white.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .foregroundColor(.white)
            .autocorrectionDisabled()
    }
}

/// Host view for the PiP sample-buffer layer.
struct PiPHostView: UIViewRepresentable {
    let pip: PiPSubtitleManager

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        DispatchQueue.main.async { pip.attach(to: view) }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        pip.layout()
    }
}

/// System broadcast picker (RPSystemBroadcastPickerView) pointed at our
/// broadcast extension.
struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(
            frame: CGRect(x: 0, y: 0, width: 320, height: 54))
        // No preferredExtension: SideStore resigning changes bundle IDs,
        // so let the system list show and Jayden picks LiveTranslate.
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}
