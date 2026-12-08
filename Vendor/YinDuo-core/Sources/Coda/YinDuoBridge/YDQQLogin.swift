// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: QQ 音乐的三种扫码（QQ / 微信 / QQ 音乐 App）+ 手机号验证码。
// 扫码全走上游现成实现：QQMusicAuth（QQ）、QQMusicAdditionalLogin.wechat（微信）、
// createMusicAppQR + waitMusicApp（QQ 音乐 App，MQTT），流程照 Features/Pages/PlatformLoginSheet：
// 切去别的 App 再回来时接着等同一张码，不重新出码。成功后照旧 MusicAccountManager.addAccount。
import Foundation

public enum YDQQChannel: String, CaseIterable, Identifiable, Sendable {
    case qq, wechat, qqmusic, phone
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .qq: return "QQ"
        case .wechat: return "微信"
        case .qqmusic: return "QQ 音乐"
        case .phone: return "手机号"
        }
    }
    /// 二维码上方那行说明。
    public var scanHint: String {
        switch self {
        case .qq: return "用手机 QQ 扫码并确认"
        case .wechat: return "用微信扫码并确认"
        case .qqmusic: return "用 QQ 音乐 App「扫一扫」扫码并确认"
        case .phone: return "用手机号和短信验证码登录"
        }
    }
    var upstream: QQMusicLoginChannel? {
        switch self {
        case .qq: return .qq
        case .wechat: return .wechat
        case .qqmusic: return .qqmusic
        case .phone: return nil
        }
    }
}

public enum YDQQLoginError: LocalizedError, Equatable {
    case rejected(String)
    public var errorDescription: String? {
        switch self { case .rejected(let message): return message }
    }
}

@MainActor
public final class YDQQLogin {
    public static let shared = YDQQLogin()

    /// 正在等的那张码：切 App 回来接着等它（微信码上游本身不支持续等，回来会重新出码）。
    private enum Pending {
        case qq(QQMusicAuth, Data)
        case qqmusic(QQMusicAdditionalLogin.MusicAppQR)
        var channel: YDQQChannel { if case .qq = self { return .qq }; return .qqmusic }
    }
    private var pending: Pending?
    private var phoneNumber: String?
    /// 后台期间连续网络失败的容忍次数（同上游 PlatformLoginSheet）。
    private static let maxTransientFailures = 15

    private init() {}

    /// 这个渠道有没有一张还能接着等的码。
    public func canResume(_ channel: YDQQChannel) -> Bool {
        switch pending {
        case .qq: return channel == .qq
        case .qqmusic(let qr): return channel == .qqmusic && !qr.isExpired
        case nil: return false
        }
    }

    public func cancel() { pending = nil }

    // MARK: 扫码

    /// 出码（或接着等上一张）→ 等扫码确认 → 存账号，返回昵称。
    /// `fresh == false` 且有同渠道未过期的码时不重新出码。
    public func scanLogin(_ channel: YDQQChannel, fresh: Bool,
                          onImage: @escaping (Data) -> Void,
                          onStatus: @escaping (String) -> Void) async throws -> String {
        guard let upstream = channel.upstream else { throw YDPlatformError.unsupported }
        if fresh || !canResume(channel) { pending = nil }
        switch upstream {
        case .wechat:
            pending = nil
            let result = try await QQMusicAdditionalLogin.wechat(onImage: { data in
                onImage(data)
                onStatus("等待使用微信扫码")
            }, onScanned: {
                onStatus("已扫码，请在微信里点确认")
            })
            try Task.checkCancellation()
            return try await save(result)
        case .qq:
            let auth: QQMusicAuth, png: Data
            if case .qq(let a, let image) = pending {
                auth = a; png = image
            } else {
                auth = QQMusicAuth(persistsSession: false)
                png = try await auth.fetchQRCode()
                try Task.checkCancellation()
                pending = .qq(auth, png)
            }
            onImage(png)
            onStatus("等待使用手机 QQ 扫码")
            return try await pollQQ(auth, onStatus: onStatus)
        case .qqmusic:
            let qr: QQMusicAdditionalLogin.MusicAppQR
            if case .qqmusic(let saved) = pending, !saved.isExpired {
                qr = saved
            } else {
                qr = try await QQMusicAdditionalLogin.createMusicAppQR()
                try Task.checkCancellation()
                pending = .qqmusic(qr)
            }
            return try await waitQQMusic(qr, onImage: onImage, onStatus: onStatus)
        }
    }

    private func pollQQ(_ auth: QQMusicAuth, onStatus: @escaping (String) -> Void) async throws -> String {
        var failures = 0
        while true {
            try await QRLoginForeground.pause(seconds: 2.5)
            let state: QQMusicAuth.ScanState
            do {
                state = try await QRLoginForeground.request { try await auth.poll() }
                failures = 0
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                if failures >= Self.maxTransientFailures { pending = nil; throw error }
                continue
            }
            try Task.checkCancellation()
            switch state {
            case .waiting: onStatus("等待使用手机 QQ 扫码")
            case .scanned: onStatus("已扫码，请在 QQ 里点确认")
            case .expired: pending = nil; throw QQMusicAdditionalLogin.expired
            case .error(let message): pending = nil; throw YDQQLoginError.rejected(message)
            case .success(let nickname):
                pending = nil
                return try await save((auth.exportedCredentials, nickname))
            }
        }
    }

    /// 连 MQTT 等 QQ 音乐 App 的扫码结果；连接断了（切去 QQ 音乐确认）就拿同一张码重连。
    private func waitQQMusic(_ qr: QQMusicAdditionalLogin.MusicAppQR,
                             onImage: @escaping (Data) -> Void,
                             onStatus: @escaping (String) -> Void) async throws -> String {
        var failures = 0
        var scanned = false
        while true {
            try await QRLoginForeground.wait()
            if qr.isExpired { pending = nil; throw QQMusicAdditionalLogin.expired }
            do {
                let result = try await QRLoginForeground.request {
                    try await QQMusicAdditionalLogin.waitMusicApp(qr, onSubscribed: {
                        failures = 0
                        // 订阅上了才亮码，扫了一定能收到。
                        onImage(qr.image)
                        onStatus(scanned ? "已扫码，请在 QQ 音乐 App 里点确认" : "等待使用 QQ 音乐 App 扫码")
                    }, onScanned: {
                        scanned = true
                        onStatus("已扫码，请在 QQ 音乐 App 里点确认")
                    })
                }
                try Task.checkCancellation()
                pending = nil
                return try await save(result)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error where QRLoginForeground.isTransient(error) {
                failures += 1
                if failures >= Self.maxTransientFailures { pending = nil; throw error }
                try await Task.sleep(for: .seconds(2))
            } catch {
                pending = nil
                throw error
            }
        }
    }

    // MARK: 手机号验证码（上游没有；协议见 YDLoginForms 的 qq* 字段）

    /// 发短信验证码，返回倒计时秒数。
    public func sendPhoneCode(phone: String) async throws -> Int {
        guard let digits = YDLoginForms.mainlandPhone(phone) else { throw YDLoginInputError.invalidPhone }
        do {
            _ = try await QQMusicAPI.shared.loginCall("SendPhoneAuthCode", params: YDLoginForms.qqSendCodeParams(phone: digits),
                                                      comm: YDLoginForms.qqSendCodeComm)
        } catch { throw Self.phoneError(error) }
        phoneNumber = digits
        return 60
    }

    public func phoneLogin(phone: String, code: String) async throws -> String {
        guard let digits = YDLoginForms.mainlandPhone(phone) else { throw YDLoginInputError.invalidPhone }
        guard let code = YDLoginForms.smsCode(code) else { throw YDLoginInputError.invalidCode }
        guard phoneNumber == digits else { throw YDLoginInputError.needCode }
        let data: [String: Any]
        do {
            data = try await QQMusicAPI.shared.loginCall("Login", params: YDLoginForms.qqPhoneLoginParams(phone: digits, code: code),
                                                         comm: YDLoginForms.qqPhoneLoginComm)
        } catch { throw Self.phoneError(error) }
        // 凭证字段和扫码一样交给上游 QQMusicAdditionalLogin.credentials 解析。
        let result = try QQMusicAdditionalLogin.credentials(data, defaultLoginType: 2)
        phoneNumber = nil
        return try await save(result)
    }

    static func phoneError(_ error: Error) -> Error {
        if error is CancellationError { return error }
        if case QQMusicSessionError.expired = error { return YDQQLoginError.rejected(YDLoginForms.qqPhoneMessage(code: 104400)) }
        if case ProviderRequestError.unknown(let text) = error, let code = YDLoginForms.trailingCode(text) {
            return YDQQLoginError.rejected(YDLoginForms.qqPhoneMessage(code: code))
        }
        return error
    }

    // MARK: 存账号（与 YDPlatforms.pollQRLogin 同一个入口）

    private func save(_ result: (credentials: [String: String], nickname: String)) async throws -> String {
        let item = try await QRLoginForeground.retrying {
            try await MusicAccountManager.shared.addAccount(provider: .qq, credentials: result.credentials, nickname: result.nickname)
        }
        return item.nickname
    }
}
