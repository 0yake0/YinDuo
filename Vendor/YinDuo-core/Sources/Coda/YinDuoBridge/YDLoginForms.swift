// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: pure request-shape helpers for the phone-code logins.
// Only Foundation, so scripts/test-login-channels.sh can compile this file on
// its own and check the exact form fields without sending any request.
import Foundation

public enum YDLoginForms {
    // MARK: 汽水（抖音系 passport）

    /// passport 的 mix_mode=1 混淆：每个字节与 5 异或，再写成两位小写十六进制（抖多 DYNativeLogin.xor5Hex 同款）。
    public static func xor5(_ text: String) -> String {
        Data(text.utf8).map { String(format: "%02x", $0 ^ 0x05) }.joined()
    }

    /// 大陆手机号 → passport 要的 "+86 1xxxxxxxxxx"；不是 11 位 1 开头的数字就返回 nil。
    public static func qishuiMobile(_ phone: String) -> String? {
        guard let digits = mainlandPhone(phone) else { return nil }
        return "+86 " + digits
    }

    /// POST /passport/web/send_code/ 的表单。type=24 是「短信登录」。
    public static func qishuiSendCodeForm(mobile: String) -> [String: String] {
        ["is6Digits": "1", "mix_mode": "1", "mobile": xor5(mobile), "type": xor5("24"), "fixed_mix_mode": "1"]
    }

    /// POST /passport/web/sms_login/ 的表单。
    public static func qishuiSmsLoginForm(mobile: String, code: String) -> [String: String] {
        ["service": "https://api.qishui.com", "mix_mode": "1", "mobile": xor5(mobile), "code": xor5(code), "fixed_mix_mode": "1"]
    }

    // MARK: QQ 音乐（musicu.fcg · music.login.LoginServer，Android 客户端通道）

    /// SendPhoneAuthCode 的 param；comm 另加 tmeLoginMethod=3。
    public static func qqSendCodeParams(phone: String) -> [String: Any] {
        ["tmeAppid": "qqmusic", "areaCode": "86", "phoneNo": phone]
    }

    /// Login（短信验证码）的 param；comm 另加 tmeLoginMethod=3、tmeLoginType=0。
    public static func qqPhoneLoginParams(phone: String, code: String) -> [String: Any] {
        ["phoneNo": phone, "code": code, "loginMode": 1]
    }

    public static let qqSendCodeComm: [String: Any] = ["tmeLoginMethod": 3]
    public static let qqPhoneLoginComm: [String: Any] = ["tmeLoginMethod": 3, "tmeLoginType": 0]

    /// LoginServer 业务码 → 中文提示（都带上错误码）。
    public static func qqPhoneMessage(code: Int) -> String {
        switch code {
        case 20276: return "QQ 音乐要求先过人机验证（20276），App 里还接不了，请改用扫码登录"
        case 100001: return "验证码发送太频繁（100001），请稍后再试"
        case 104604: return "操作太频繁（104604），请稍后再试"
        case 20271: return "验证码错误（20271）"
        case 20261: return "登录参数错误（20261）"
        case 20279: return "这个账号登录的设备数已到上限（20279）"
        case 20277, 20278, 20450: return "账号受限（\(code)），请到 QQ 音乐 App 里处理"
        case 1000, 104400, 104401: return "QQ 音乐拒绝了这次请求（\(code)），请核对手机号和验证码"
        default: return "QQ 音乐手机号登录失败（\(code)）"
        }
    }

    /// 从核心报错文字「…失败（20276）」里取出业务码。
    public static func trailingCode(_ text: String) -> Int? {
        guard let open = text.lastIndex(of: "（"), let close = text.lastIndex(of: "）"), open < close else { return nil }
        return Int(text[text.index(after: open)..<close])
    }

    // MARK: 输入校验

    /// 只留数字；必须 11 位且 1 开头。
    public static func mainlandPhone(_ phone: String) -> String? {
        let digits = phone.filter { $0.isASCII && $0.isNumber }
        guard digits.count == 11, digits.first == "1" else { return nil }
        return digits
    }

    /// 短信验证码：4~8 位数字。
    public static func smsCode(_ code: String) -> String? {
        let digits = code.filter { $0.isASCII && $0.isNumber }
        return (4...8).contains(digits.count) ? digits : nil
    }

    /// 界面提示用：138****5678。
    public static func maskedPhone(_ phone: String) -> String {
        let digits = Array(phone.filter { $0.isASCII && $0.isNumber })
        guard digits.count == 11 else { return String(digits) }
        return String(digits[0..<3]) + "****" + String(digits[7..<11])
    }
}

public enum YDLoginInputError: LocalizedError, Equatable {
    case invalidPhone, invalidCode, needCode
    public var errorDescription: String? {
        switch self {
        case .invalidPhone: return "手机号要填 11 位大陆号码"
        case .invalidCode: return "验证码要填短信里的 4~8 位数字"
        case .needCode: return "请先点「获取验证码」"
        }
    }
}
