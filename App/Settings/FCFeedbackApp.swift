import CodaCore
import SwiftUI

/// 反馈中心在音多里的配置：名称 / 颜色 / 日志（FCFeedback.swift 是几个 App 共用的，别在那里写 App 专属的东西）
enum FCFeedbackApp {
    static let name = "音多"
    /// 官网反馈接口的项目名
    static let project = "音多"

    // 音多界面固定深色：墨蓝底 + 青色主色
    static var background: Color { Color(red: 0.035, green: 0.06, blue: 0.10) }
    static var surface: Color { Color.white.opacity(0.07) }
    static var surfaceHigh: Color { Color.white.opacity(0.12) }
    static var accent: Color { .cyan }
    static var onAccent: Color { .black }
    static var textPrimary: Color { .white }
    static var textSecondary: Color { .white.opacity(0.6) }
    static var textTertiary: Color { .white.opacity(0.38) }
    static var radius: CGFloat { 12 }

    /// 操作日志：Documents/yinduo.log，反馈时附上（连同播放取源日志 play.log 的末尾）。
    static var logURL: URL { AppLog.url }
    static var logSize: Int? {
        let n = ((try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size]) as? NSNumber)?.intValue ?? 0
        return n > 0 ? n : nil
    }
    static func log(_ s: String) { AppLog.write(s) }

    /// 上传前把各平台账号昵称换成代号，name=/nick= 后面的值一并隐藏。
    @MainActor static func scrubLog(_ d: Data) -> Data {
        guard var s = String(data: d, encoding: .utf8) else { return d }
        let names = YDAggCore.allPlatforms.compactMap { YDAggCore.shared.nickname($0) }
            .filter { $0.count >= 2 }.sorted { $0.count > $1.count }
        for (i, n) in names.enumerated() { s = s.replacingOccurrences(of: n, with: "<账号\(i + 1)>") }
        let rules: [(String, String)] = [
            (#"((?:^|\s)(?:name|nick|nickname|me|author)=)[^ \n]+"#, "$1<用户>"),
            (#"(登录成功 )[^\n]+"#, "$1<用户>"),
        ]
        for (p, r) in rules {
            if let re = try? NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) {
                s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: r)
            }
        }
        return Data(s.utf8)
    }
}

/// 音多操作日志：Documents/yinduo.log，一行一条，超 400KB 砍掉前一半。
/// 反馈时把 play.log（播放取源）末尾也拼进来，方便查「放不了 / 切歌慢」。
enum AppLog {
    static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("yinduo.log")
    private static let queue = DispatchQueue(label: "yinduo.applog")

    static func write(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) \(s)\n"
        queue.async {
            var data = (try? Data(contentsOf: url)) ?? Data()
            if data.count > 400_000 { data = data.suffix(200_000) }
            data.append(Data(line.utf8))
            try? data.write(to: url)
        }
    }

    /// 启动时记一行环境，并把 play.log 末尾 40KB 同步进来（反馈只带这一个文件）。
    static func launch() {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        write("launch 音多 \(v) (\(b)) \(FCDeviceInfo.model) \(FCDeviceInfo.system)")
    }

    static func snapshotPlayLog() {
        let play = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("play.log")
        guard let d = try? Data(contentsOf: play), !d.isEmpty else { return }
        let tail = String(decoding: d.suffix(40_000), as: UTF8.self)
        write("---- play.log 末尾 ----\n" + tail + "---- play.log 结束 ----")
    }
}
