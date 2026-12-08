import SwiftUI
import UIKit

// 音多自家服务：版本更新 / 用户数统计 / 通知 / 关于里的抖音。
// 统计不接任何 SDK：启动时用 UA「YinDuo-iOS/<版本>」读一次 dl.oneduo.app 上的软件源，
// 后端 oneduo_usage.py 按这个路径 + UA 数每天的独立设备（同抖多、果多一套）。
// 通知：同一个桶里的 notice.json，发布用 scripts/publish-notice.py；新通知进 App 弹一次，设置里有通知列表和红点。

// MARK: - 远端配置

enum YinDuoRemote {
    static let sourceURL = URL(string: "https://dl.oneduo.app/yinduo/yinduo.json")!
    static let noticeURL = URL(string: "https://dl.oneduo.app/yinduo/notice.json")!
    static var userAgent: String { "YinDuo-iOS/\(YinDuoAbout.version)" }

    static func get(_ url: URL) async -> Data? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.httpShouldSetCookies = false
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession(configuration: cfg).data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}

// MARK: - 关于

enum YinDuoAbout {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0" }

    /// 官方抖音号「無為」（抖音号 102071606）。
    static let douyinName = "無為"
    static let douyinID = "102071606"
    static let douyinUID = "59242987601"
    static let douyinSecUID = "MS4wLjABAAAAngpQC5c8sepqe-05JX9zV8agpTy34e9rOeLOLUGIWZQ"
    static var douyinApp: URL { URL(string: "snssdk1128://user/profile/\(douyinUID)")! }
    static var douyinWeb: URL { URL(string: "https://www.douyin.com/user/\(douyinSecUID)")! }

    /// 一键去抖音：装了抖音直接拉起主页，没装打开网页版。
    @MainActor static func openDouyin(_ link: URL? = nil) {
        AppLog.write("ui 打开抖音 \(link?.absoluteString ?? "主页")")
        let app = link ?? douyinApp
        UIApplication.shared.open(app, options: [:]) { ok in
            if !ok { UIApplication.shared.open(link?.scheme?.hasPrefix("http") == true ? link! : douyinWeb) }
        }
    }

    /// 开源仓库与同系列 App（关于页「源码」「我们的其他 App」）。
    static let sourceURL = URL(string: "https://github.com/81199000/YinDuo")!
    static let siteURL = URL(string: "https://oneduo.app")!

    struct OtherApp: Identifiable {
        let id: String
        let name: String
        let blurb: String
        /// Assets 里的图标名。
        let icon: String
        let url: URL
    }

    static let otherApps: [OtherApp] = [
        OtherApp(id: "douduo", name: "抖多 DouDuo", blurb: "第三方抖音客户端", icon: "OtherApp-douduo",
                 url: URL(string: "https://github.com/81199000/DouDuo")!),
        OtherApp(id: "guoduo", name: "果多 GuoDuo", blurb: "红果短剧客户端", icon: "OtherApp-guoduo",
                 url: URL(string: "https://github.com/81199000/GuoDuo")!),
        OtherApp(id: "guoduo-tv", name: "果多 TV", blurb: "果多的电视 / 投影仪版", icon: "OtherApp-guoduo",
                 url: URL(string: "https://github.com/81199000/GuoDuo-TV")!),
        OtherApp(id: "oneduo", name: "一键签 OneDuo", blurb: "电脑装机工具，免费签名、自动续签", icon: "OtherApp-oneduo",
                 url: URL(string: "https://github.com/81199000/OneDuo")!),
    ]

    /// 通知 / 关于里的链接：douyin 开头的走抖音（拉不起退网页），其它直接打开。
    @MainActor static func open(_ url: URL) {
        let host = url.host ?? ""
        if url.scheme == "snssdk1128" || host.hasSuffix("douyin.com") || host.hasSuffix("iesdouyin.com") {
            UIApplication.shared.open(url.scheme == "snssdk1128" ? url : url, options: [:]) { ok in
                if !ok { UIApplication.shared.open(douyinWeb) }
            }
        } else {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - 版本更新

struct YinDuoRelease: Equatable {
    let version: String
    let date: String
    let notes: String
    let page: URL?
}

@MainActor
final class YinDuoUpdate: ObservableObject {
    static let shared = YinDuoUpdate()
    @Published private(set) var latest: YinDuoRelease?
    @Published private(set) var checking = false
    @Published private(set) var checkedAt: Date?
    @Published private(set) var failed = false

    var hasUpdate: Bool { latest.map { Self.newer($0.version, than: YinDuoAbout.version) } ?? false }

    /// 启动时调一次（顺带完成当天的用户数统计）；关于页「检查更新」再手动调。
    func check() async {
        guard !checking else { return }
        checking = true; failed = false
        defer { checking = false; checkedAt = Date() }
        guard let data = await YinDuoRemote.get(YinDuoRemote.sourceURL) else { failed = true; return }
        latest = Self.parse(data)
        AppLog.write("update 软件源 \(latest?.version ?? "无") 本机 \(YinDuoAbout.version)")
    }

    /// 软件源 JSON（全能签格式）：apps[0].version / versionDate / versionDescription / downloadURL。
    nonisolated static func parse(_ data: Data) -> YinDuoRelease? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = (obj["apps"] as? [[String: Any]])?.first,
              let ver = app["version"] as? String, ver.first?.isNumber == true else { return nil }
        let page = (app["pageURL"] as? String ?? obj["website"] as? String).flatMap(URL.init(string:))
        return YinDuoRelease(version: ver, date: app["versionDate"] as? String ?? "",
                             notes: app["versionDescription"] as? String ?? "", page: page)
    }

    /// 1.2.10 > 1.2.9：按段比数字。
    nonisolated static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

// MARK: - 通知

struct YinDuoNotice: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let body: String
    var date: String?
    /// 点按钮去哪：抖音视频 / 主页链接、网页；空 = 只看文字。
    var url: String?
    /// 按钮文字，默认「去看看」。
    var action: String?
    /// 进 App 弹一次（默认是）；false 只进列表、亮红点。
    var popup: Bool?
    /// 只给某些版本看（如 "<0.11.0"、">=0.10.0"）；空 = 全部。
    var versions: String?

    var link: URL? { url.flatMap(URL.init(string:)) }
}

@MainActor
final class YinDuoNotices: ObservableObject {
    static let shared = YinDuoNotices()
    @Published private(set) var items: [YinDuoNotice] = []
    @Published var popup: YinDuoNotice?
    @AppStorage("yinduoNoticeRead") private var readRaw = ""
    @AppStorage("yinduoNoticeShown") private var shownRaw = ""
    @AppStorage("yinduoNoticeCache") private var cacheRaw = ""

    private var read: Set<String> { Set(readRaw.split(separator: ",").map(String.init)) }
    var unread: Int { items.filter { !read.contains($0.id) }.count }
    func isRead(_ n: YinDuoNotice) -> Bool { read.contains(n.id) }

    init() {
        if let d = cacheRaw.data(using: .utf8), let list = try? JSONDecoder().decode([YinDuoNotice].self, from: d) { items = list }
    }

    func markRead(_ n: YinDuoNotice) {
        guard !read.contains(n.id) else { return }
        readRaw = (Array(read) + [n.id]).suffix(200).joined(separator: ",")
    }
    func markAllRead() { readRaw = (Array(read) + items.map(\.id)).suffix(200).joined(separator: ",") }

    func refresh() async {
        guard let data = await YinDuoRemote.get(YinDuoRemote.noticeURL) else { return }
        apply(Self.parse(data))
    }

    private func apply(_ list: [YinDuoNotice]) {
        items = list.filter { Self.matches($0.versions, YinDuoAbout.version) }
        if let d = try? JSONEncoder().encode(items) { cacheRaw = String(decoding: d, as: UTF8.self) }
        let shown = Set(shownRaw.split(separator: ",").map(String.init))
        if popup == nil, let n = items.first(where: { $0.popup != false && !shown.contains($0.id) && !read.contains($0.id) }) {
            shownRaw = (Array(shown) + [n.id]).suffix(200).joined(separator: ",")
            popup = n
            AppLog.write("notice 弹出 \(n.id)")
        }
    }

    /// notice.json：{"notices":[{id,title,body,date,url,action,popup,versions}]}，新的在前。
    nonisolated static func parse(_ data: Data) -> [YinDuoNotice] {
        struct Box: Decodable { let notices: [YinDuoNotice] }
        return (try? JSONDecoder().decode(Box.self, from: data))?.notices ?? []
    }

    /// 版本条件："<0.11.0" / "<=…" / ">=…" / ">…" / "=…"，多个用空格隔开（同时满足）。
    nonisolated static func matches(_ rule: String?, _ version: String) -> Bool {
        guard let rule, !rule.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        for part in rule.split(separator: " ") {
            let s = String(part)
            let ops = ["<=", ">=", "<", ">", "="]
            guard let op = ops.first(where: { s.hasPrefix($0) }) else { continue }
            let v = String(s.dropFirst(op.count))
            let gt = YinDuoUpdate.newer(version, than: v), lt = YinDuoUpdate.newer(v, than: version), eq = !gt && !lt
            let ok: Bool = switch op {
            case "<=": lt || eq
            case ">=": gt || eq
            case "<": lt
            case ">": gt
            default: eq
            }
            if !ok { return false }
        }
        return true
    }
}

// MARK: - 启动挂点

/// 挂在根视图上：启动 / 回前台查更新（兼统计）、拉通知，新通知弹一张卡片。
struct YinDuoServicesHost: ViewModifier {
    @ObservedObject private var notices = YinDuoNotices.shared
    @Environment(\.scenePhase) private var phase
    @State private var lastRun = Date.distantPast

    func body(content: Content) -> some View {
        content
            .task {
                Self.migrate()
                AppLog.launch()
                await run()
                await FCFeedbackStore.shared.refresh()
            }
            .onChange(of: phase) { _, p in
                if p == .active, Date().timeIntervalSince(lastRun) > 30 * 60 { Task { await run() } }
            }
            .sheet(item: $notices.popup) { n in
                NoticePopup(notice: n) { notices.popup = nil }
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
    }

    private func run() async {
        lastRun = Date()
        // 调试 / 截图启动不去打扰（除非显式要假数据）
        let env = ProcessInfo.processInfo.environment
        let debug = env.keys.contains { $0.hasPrefix("POND_") || $0 == "YD_PANEL" }
        if debug { return }
        await YinDuoUpdate.shared.check()
        await YinDuoNotices.shared.refresh()
    }

    /// 一次性迁移：入水声改为默认关，老用户存过的「开」也关掉一次（之后用户自己打开就不再动）。
    static func migrate() {
        let d = UserDefaults.standard
        if !d.bool(forKey: "migrate.impactOff.v1") {
            d.set(false, forKey: PondSFX.impactKey)
            d.set(true, forKey: "migrate.impactOff.v1")
        }
        // 听歌模式染色已下线：清掉旧键
        d.removeObject(forKey: "listeningModeTint")
        d.removeObject(forKey: "listeningModeTintStrength")
    }
}

/// 新通知弹窗。
struct NoticePopup: View {
    let notice: YinDuoNotice
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SettingsIcon(symbol: "bell.badge.fill", tint: .orange)
                Text("音多通知").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                Spacer()
                if let d = notice.date { Text(d).font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
            }
            Text(notice.title).font(.system(size: 22, weight: .bold))
            ScrollView { Text(notice.body).font(.system(size: 15)).foregroundStyle(.white.opacity(0.8)).frame(maxWidth: .infinity, alignment: .leading) }
            HStack(spacing: 12) {
                Button("知道了") { YinDuoNotices.shared.markRead(notice); close() }
                    .buttonStyle(.plain).font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 46)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                if let url = notice.link {
                    Button(notice.action ?? "去看看") { YinDuoNotices.shared.markRead(notice); close(); YinDuoAbout.open(url) }
                        .buttonStyle(.plain).font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(red: 0.05, green: 0.08, blue: 0.13).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
