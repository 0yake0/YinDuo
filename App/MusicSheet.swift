import CodaCore
import CoreImage.CIFilterBuiltins
import SwiftUI
import WebKit

/// 汽水音乐安全验证（新号扫码后可能出现的滑块 / 短信），挂在根视图上。
struct QishuiVerificationSheet: ViewModifier {
    @ObservedObject private var qishui = YDQishui.shared
    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { qishui.verificationView != nil }, set: { if !$0 { qishui.cancelVerification() } })) {
            if let web = qishui.verificationView {
                VStack(spacing: 12) {
                    Text("汽水音乐安全验证").font(.headline).padding(.top)
                    WebHost(webView: web)
                    Button("取消验证") { qishui.cancelVerification() }.padding(.bottom)
                }
            }
        }
    }
}

// MARK: - 扫码登录

/// 汽水登录入口：「扫码 / 手机号」两种。手机号走 YDQishui.sendSmsCode / smsLogin（passport 签名通道）。
struct QRLoginPane: View {
    enum Mode: String, CaseIterable { case scan, phone }
    /// YD_LOGIN_MODE=phone 调试时直接打开手机号页。
    @State private var mode = Mode(rawValue: ProcessInfo.processInfo.environment["YD_LOGIN_MODE"] ?? "") ?? .scan

    var body: some View {
        VStack(spacing: 14) {
            Picker("登录方式", selection: $mode) {
                Text("扫码").tag(Mode.scan)
                Text("手机号").tag(Mode.phone)
            }
            .pickerStyle(.segmented).frame(maxWidth: 260)
            switch mode {
            case .scan: QishuiScanPane()
            case .phone:
                PhoneCodeLoginForm(hint: "用汽水音乐账号绑定的手机号登录",
                                   send: { try await YDQishui.shared.sendSmsCode(phone: $0) },
                                   login: { try await YDQishui.shared.smsLogin(phone: $0, code: $1) })
                    .padding(.horizontal, 24)
            }
        }
        .padding(.top, 10)
        .onChange(of: mode) { _, _ in YDQishui.shared.cancelLogin() }
    }

    static func qrImage(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: .init(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// 汽水扫码（原 QRLoginPane 的内容）。
struct QishuiScanPane: View {
    @ObservedObject private var qishui = YDQishui.shared
    @State private var image: UIImage?
    @State private var status = "正在获取二维码…"
    @State private var refresh = UUID()
    @State private var saved = false

    var body: some View {
        VStack(spacing: 18) {
            Text("用已登录的汽水音乐 App 扫码，并在汽水里点确认").font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(.white)
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(14)
                } else { ProgressView().tint(.black) }
            }
            .frame(width: 240, height: 240)
            Text(status).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 14) {
                Button("刷新二维码") { refresh = UUID() }
                Button(saved ? "已存到相册" : "存到相册") {
                    if let image { UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil); saved = true }
                }
                .disabled(image == nil)
            }
            .buttonStyle(.bordered)
            Text("只有这一台手机时：存到相册 → 打开汽水音乐「扫一扫」→ 从相册选这张图。")
                .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
            Spacer()
        }
        .padding(24)
        .task(id: refresh) { await run() }
        .onDisappear { qishui.cancelLogin() }
    }

    private func run() async {
        image = nil; saved = false; status = "正在获取二维码…"
        do {
            let qr = try await qishui.startQRLogin()
            image = QRLoginPane.qrImage(qr.payload)
            status = "等待扫码"
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(3))
                switch try await qishui.pollQRLogin(token: qr.token) {
                case .waiting: status = "等待扫码"
                case .scanned: status = "已扫码，请在汽水音乐里点确认"
                case .processing: status = "正在完成登录…"
                case .expired: status = "二维码过期了，点「刷新二维码」"; return
                case .loggedIn(let name): status = "登录成功：\(name)"; return
                }
            }
        } catch is CancellationError {
        } catch { status = "失败：\(error.localizedDescription)" }
    }
}

/// 手机号 + 短信验证码表单（汽水、QQ 共用）。send 返回重发倒计时秒数；login 返回昵称。
struct PhoneCodeLoginForm: View {
    let hint: String
    let send: (String) async throws -> Int
    let login: (String, String) async throws -> String
    @State private var phone = ""
    @State private var code = ""
    @State private var countdown = 0
    @State private var sending = false
    @State private var loggingIn = false
    @State private var error: String?
    @State private var done: String?
    @FocusState private var focus: Field?
    enum Field { case phone, code }

    var body: some View {
        VStack(spacing: 12) {
            Text(hint).font(.footnote).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Text("+86").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                TextField("手机号", text: $phone)
                    .keyboardType(.numberPad).textContentType(.telephoneNumber)
                    .focused($focus, equals: .phone)
                    .onChange(of: phone) { _, v in
                        let d = String(v.filter(\.isNumber).prefix(11)); if d != v { phone = d }
                    }
            }
            .loginField()
            HStack(spacing: 8) {
                TextField("短信验证码", text: $code)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .focused($focus, equals: .code)
                    .onChange(of: code) { _, v in
                        let d = String(v.filter(\.isNumber).prefix(8)); if d != v { code = d }
                    }
                Button(countdown > 0 ? "\(countdown) 秒后重发" : (sending ? "发送中…" : "获取验证码")) {
                    Task { await sendCode() }
                }
                .font(.system(size: 13, weight: .semibold)).buttonStyle(.plain)
                .foregroundStyle(canSend ? Color.cyan : .white.opacity(0.35))
                .disabled(!canSend)
                .fixedSize()
            }
            .loginField()
            Button {
                Task { await doLogin() }
            } label: {
                Text(loggingIn ? "正在登录…" : "登录").font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 40)
            }
            .buttonStyle(.borderedProminent).tint(.cyan)
            .disabled(loggingIn || phone.count != 11 || code.count < 4)
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            } else if let done {
                Text(done).font(.footnote).foregroundStyle(.green)
            }
        }
        .task(id: countdown > 0) {
            while countdown > 0, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                if countdown > 0 { countdown -= 1 }
            }
        }
    }

    private var canSend: Bool { countdown == 0 && !sending && phone.count == 11 }

    private func sendCode() async {
        sending = true; error = nil; done = nil
        defer { sending = false }
        do {
            countdown = try await send(phone)
            focus = .code
        } catch is CancellationError {
        } catch { self.error = Self.describe(error) }
    }

    private func doLogin() async {
        loggingIn = true; error = nil
        defer { loggingIn = false }
        do {
            let name = try await login(phone, code)
            done = "登录成功：\(name)"; focus = nil
        } catch is CancellationError {
        } catch { self.error = Self.describe(error) }
    }

    /// 红字：业务错误文案里已带平台错误码；系统/网络错误补上 NSError 码。
    static func describe(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.contains(where: \.isNumber) { return "失败：\(text)" }
        let ns = error as NSError
        return "失败：\(text)（\(ns.domain == NSURLErrorDomain ? "网络 " : "")\(ns.code)）"
    }
}

private extension View {
    func loginField() -> some View {
        padding(.horizontal, 14).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.08)))
    }
}

struct WebHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
