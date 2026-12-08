// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: a small public surface over CodaCore's internal Qishui client.
// Only this folder is YinDuo-specific; upstream Coda files stay untouched so
// `git merge upstream/main` keeps applying cleanly.
import Combine
import Foundation
import WebKit

/// A song as YinDuo sees it, independent of Coda's model types.
public struct YDSong: Identifiable, Hashable, Sendable {
    public let id: String          // "qishui:<trackID>"
    public let provider: String    // "qishui"
    public let trackID: String
    public let title: String
    public let artist: String
    public let album: String
    public let coverURL: URL?
    public let duration: TimeInterval
}

public struct YDQRCode: Sendable {
    public let token: String
    /// Payload to render as a QR image (the Qishui mobile scanner route).
    public let payload: String
    public let expiresAt: Date
}

public enum YDQRState: Equatable, Sendable {
    case waiting, scanned, processing, expired
    case loggedIn(nickname: String)
}

/// Facade for Qishui (汽水音乐): QR login, search, playable file and lyrics.
@MainActor
public final class YDQishui: ObservableObject {
    public static let shared = YDQishui()

    /// Non-nil while Qishui demands its official security check (slider / SMS).
    /// Host it in a sheet; it clears itself when the check finishes or is cancelled.
    @Published public private(set) var verificationView: WKWebView?
    @Published public private(set) var isLoggedIn: Bool
    @Published public private(set) var nickname: String

    private var auth: QishuiMusicAPI?
    private var watch: AnyCancellable?

    private init() {
        isLoggedIn = QishuiMusicAPI.shared.isLoggedIn
        nickname = QishuiMusicAPI.shared.nickname
    }

    // MARK: Login

    public func startQRLogin() async throws -> YDQRCode {
        cancelLogin()
        let flow = QishuiMusicAPI()
        auth = flow
        watch = flow.$verificationWebView.sink { [weak self] view in
            self?.verificationView = view
            Task { @MainActor in await Self.forceUTF8Scripts(view) }   // 扫码路径的验证组件同样补编码
        }
        let qr = try await flow.qrCode()
        return YDQRCode(token: qr.token, payload: qr.scanURL.absoluteString,
                        expiresAt: Date(timeIntervalSince1970: qr.expiresAt))
    }

    public func pollQRLogin(token: String) async throws -> YDQRState {
        guard let flow = auth else { return .expired }
        if flow.isQRCodeExpired(token: token) { return .expired }
        switch try await flow.pollQRCode(token: token) {
        case .waiting: return .waiting
        case .scanned: return .scanned
        case .processing: return .processing
        case .expired: return .expired
        case .confirmed(let credentials):
            return .loggedIn(nickname: try await activate(credentials))
        }
    }

    /// 扫码和短信共用：Coda 激活账号前的同一套校验 → 存凭证 → 收尾。
    private func activate(_ credentials: [String: String]) async throws -> String {
        let profile = try await QishuiMusicAPI.shared.profile(credentials: credentials)
        guard QishuiMusicAPI.string(profile["id"]) == credentials["userid"] else { throw QishuiError.expiredLogin }
        try QishuiMusicAPI.shared.restore(credentials)
        cancelLogin()
        refresh()
        return nickname
    }

    // MARK: SMS login（电脑版界面没有，passport 接口支持；全走上游 QishuiPassportSession 签名通道）

    /// 发短信验证码，返回平台给的重发倒计时（retry_time，秒）。
    public func sendSmsCode(phone: String) async throws -> Int {
        guard let mobile = YDLoginForms.qishuiMobile(phone) else { throw YDLoginInputError.invalidPhone }
        // 同一个 flow 贯穿发码和登录：同一个 passport WebView、同一套设备号和 cookie。
        let flow = smsFlow?.mobile == mobile ? smsFlow!.api : beginSmsFlow(mobile: mobile)
        let (body, _) = try await passport(flow, path: "/passport/web/send_code/",
                                           form: YDLoginForms.qishuiSendCodeForm(mobile: mobile), secrets: [mobile])
        let data = body["data"] as? [String: Any] ?? body
        let retry = Int(QishuiMusicAPI.number(data["retry_time"] ?? body["retry_time"]))
        return retry > 0 ? retry : 60
    }

    /// 用短信验证码登录；成功后和扫码走同一条存凭证路径，返回昵称。
    public func smsLogin(phone: String, code: String) async throws -> String {
        guard let mobile = YDLoginForms.qishuiMobile(phone) else { throw YDLoginInputError.invalidPhone }
        guard let code = YDLoginForms.smsCode(code) else { throw YDLoginInputError.invalidCode }
        guard let flow = smsFlow, flow.mobile == mobile else { throw YDLoginInputError.needCode }
        let (_, cookie) = try await passport(flow.api, path: "/passport/web/sms_login/",
                                             form: YDLoginForms.qishuiSmsLoginForm(mobile: mobile, code: code), secrets: [mobile, code])
        // 与 pollQRCode 的 .confirmed 同一套：sessionid 取自 passport cookie 罐，凭证由 loginCredentials 生成。
        let jar = Self.cookieValues(cookie)
        guard let sessionID = jar["sessionid"] ?? jar["sessionid_ss"], QishuiMusicAPI.validSessionID(sessionID) else {
            throw QishuiError.loginRejected(code: -1, detail: "平台没有下发登录凭证，请重新获取验证码")
        }
        let accountCookie = QishuiMusicAPI.accountCookie(["cookie": cookie, "sessionid": sessionID])
        let profile = try await flow.api.profile(sessionID: sessionID, cookie: accountCookie)
        let credentials = QishuiMusicAPI.loginCredentials(sessionID: sessionID, profile: profile, cookie: cookie)
        return try await activate(credentials)
    }

    private var smsFlow: (mobile: String, api: QishuiMusicAPI)?

    private func beginSmsFlow(mobile: String) -> QishuiMusicAPI {
        cancelLogin()
        let flow = QishuiMusicAPI()
        auth = flow
        smsFlow = (mobile, flow)
        watch = flow.$verificationWebView.sink { [weak self] view in
            self?.verificationView = view
            Task { @MainActor in await Self.forceUTF8Scripts(view) }   // 扫码路径的验证组件同样补编码
        }
        return flow
    }

    /// POST 一个 passport 表单；2046（要二次验证）时照 pollQRCode 的做法弹官方验证组件，过了再带 isResend 重发一次。
    private func passport(_ flow: QishuiMusicAPI, path: String, form: [String: String], secrets: [String]) async throws -> ([String: Any], String) {
        var (body, cookie) = try await flow.send(host: .pc, path: path, form: form, cookie: "", validatesBusiness: false)
        try Task.checkCancellation()
        if Self.errorCode(body) == 2046 {
            var decision = body.merging(body["data"] as? [String: Any] ?? [:]) { _, data in data }
            decision["data"] = nil
            let identity = Self.passportIdentity(flow)
            decision["verify_portrait_id"] = decision["verify_portrait_id"] ?? identity.portrait
            let general = ["device_id": identity.device, "install_id": identity.install, "did": identity.device, "iid": identity.install,
                           "device_platform": "PC", "version_code": "3.5.2"]
            if QishuiMusicAPI.string(decision["verify_from"]) == "verify_center" {
                var payload = decision
                payload["aid"] = "386088"
                payload["is_login"] = nil
                for (key, value) in general { payload[key] = value }
                let expanded = try await flow.send(host: .pc, path: "/passport/safe/pack_verify_ways_data/", query: ["aid": "386088"],
                                                   form: try QishuiMusicAPI.verificationParameters(payload, protectingIdentity: false), cookie: "")
                decision.merge(expanded.0["data"] as? [String: Any] ?? expanded.0) { _, value in value }
            }
            let business = try QishuiMusicAPI.verificationParameters(decision["biz_params"])
            guard let transport = Self.passportSession(flow) else { throw QishuiPassportError.verificationUnavailable }
            verificationView = transport.verificationView
            defer { verificationView = nil }
            await Self.forceUTF8Scripts(transport.verificationView)
            try await transport.verify(decision, generalParameters: general)
            try Task.checkCancellation()
            var retry = form
            retry.merge(business) { old, _ in old }
            (body, cookie) = try await flow.send(host: .pc, path: path, query: ["isResend": "true"], form: retry, cookie: "", validatesBusiness: false)
            try Task.checkCancellation()
        }
        let code = Self.errorCode(body)
        guard code == 0 else {
            throw QishuiMusicAPI.loginError(code: code, body: body["data"] as? [String: Any] ?? body, secrets: secrets + secrets.map(YDLoginForms.xor5))
        }
        return (body, cookie)
    }

    /// 验证组件挂在 api.qishui.com 的 404 空页上：这页没声明编码，中文系统按 GB18030 解码。
    /// 上游只给组件入口脚本设了 charset=utf-8，组件运行时再懒加载的分块脚本没设，
    /// 里面的中文文案就被当 GB18030 读成乱码（标题/按钮在入口里所以正常，正文在分块里所以乱）。
    /// 这里在跑组件前把页面里之后新建的所有 <script> 统一补上 charset=utf-8。扫码和短信两条路都用。
    static let utf8ScriptPatch = #"""
    (() => {
      if (window.__ydUTF8Scripts) return true;
      window.__ydUTF8Scripts = true;
      const fix = el => { try { if (el && el.tagName === 'SCRIPT' && !el.charset) el.charset = 'utf-8'; } catch (_) {} return el; };
      const make = Document.prototype.createElement;
      Document.prototype.createElement = function (name, opts) { return fix(make.call(this, name, opts)); };
      const makeNS = Document.prototype.createElementNS;
      Document.prototype.createElementNS = function (ns, name, opts) { return fix(makeNS.call(this, ns, name, opts)); };
      for (const k of ['appendChild', 'insertBefore']) {
        const raw = Node.prototype[k];
        Node.prototype[k] = function (node, ...rest) { fix(node); return raw.call(this, node, ...rest); };
      }
      return true;
    })()
    """#
    @MainActor static func forceUTF8Scripts(_ web: WKWebView?) async {
        guard let web else { return }
        _ = try? await web.evaluateJavaScript(utf8ScriptPatch)
    }

    private static func errorCode(_ body: [String: Any]) -> Int {
        let data = body["data"] as? [String: Any] ?? [:]
        return Int(QishuiMusicAPI.number(data["error_code"] ?? body["error_code"] ?? body["status_code"] ?? 0))
    }

    private static func cookieValues(_ header: String) -> [String: String] {
        header.split(separator: ";").reduce(into: [:]) { result, part in
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { result[pair[0]] = pair[1] }
        }
    }

    /// 上游把这几个成员定为 private（扫码流程内部用）。桥接层不能改上游文件，只读不写地反射取出：
    /// 签名通道实例（验证组件跑在它的 WebView 里）和本次 flow 的设备号。成员名由 test-login-channels.sh 盯住。
    static let passportMemberNames = ["passportSession", "passportDeviceID", "passportInstallID", "passportPortraitID"]
    private static func member(_ flow: QishuiMusicAPI, _ name: String) -> Any? {
        Mirror(reflecting: flow).children.first { $0.label == name }?.value
    }
    private static func passportSession(_ flow: QishuiMusicAPI) -> QishuiPassportSession? {
        member(flow, "passportSession") as? QishuiPassportSession
    }
    private static func passportIdentity(_ flow: QishuiMusicAPI) -> (device: String, install: String, portrait: String) {
        (member(flow, "passportDeviceID") as? String ?? "", member(flow, "passportInstallID") as? String ?? "",
         member(flow, "passportPortraitID") as? String ?? "")
    }

    public func cancelVerification() { auth?.cancelVerification() }

    public func cancelLogin() {
        auth?.cancelLogin()
        auth = nil
        smsFlow = nil
        watch = nil
        verificationView = nil
    }

    public func logout() throws {
        try QishuiMusicAPI.shared.logout()
        refresh()
    }

    private func refresh() {
        isLoggedIn = QishuiMusicAPI.shared.isLoggedIn
        nickname = QishuiMusicAPI.shared.nickname
    }

    // MARK: Catalog

    public func search(_ keyword: String, limit: Int = 30) async throws -> [YDSong] {
        let result = try await QishuiMusicAPI.shared.search(keyword: keyword, type: .songs, limit: limit, offset: 0)
        return result.songs.compactMap(Self.song)
    }

    /// A local, already-decrypted audio file ready for AVAudioPlayer.
    /// Throws `YDError.previewOnly` when the account only gets a preview clip.
    /// `highQuality == false` (default) asks for 极高 (320k): no header probing of
    /// lossless candidates and a much smaller download, so playback starts sooner.
    public func playableFile(trackID: String, highQuality: Bool = false) async throws -> URL {
        let resource: QishuiMusicAPI.PlaybackResource
        do { resource = try await QishuiMusicAPI.shared.playback(trackID: trackID, quality: highQuality ? nil : .exhigh) }
        catch QishuiError.previewOnly { throw YDError.previewOnly }
        guard let url = URL(string: resource.url) else { throw YDError.unavailable }
        if url.isFileURL { return url }
        return try await Self.download(url, ext: resource.format.isEmpty ? "m4a" : resource.format)
    }

    /// Plain LRC text (line-timed). Empty string when the song has no lyric.
    public func lyric(trackID: String) async throws -> String {
        try await lyrics(trackID: trackID).lrc
    }

    /// Line-timed LRC plus Qishui's own word timing when the track has it.
    /// `words` is YRC: `[lineStartMs,lineDurMs](wordStartMs,wordDurMs,0)word…` per line,
    /// absolute milliseconds — the same timing the Qishui app uses to light each word.
    public func lyrics(trackID: String) async throws -> (lrc: String, words: String) {
        let response = try await QishuiMusicAPI.shared.lyric(trackID: trackID)
        return (response.lrc?.lyric ?? "", response.yrc?.lyric ?? "")
    }

    private static func download(_ url: URL, ext: String) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("YinDuo-Audio", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let (tmp, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw YDError.unavailable }
        let dest = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
    }
}

public enum YDError: LocalizedError {
    case previewOnly, unavailable
    public var errorDescription: String? {
        switch self {
        case .previewOnly: return "这首歌汽水只给试听片段（需要会员或版权受限）"
        case .unavailable: return "这首歌暂时拿不到音源"
        }
    }
}
