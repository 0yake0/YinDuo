import CodaCore
import SwiftUI
import UIKit

// 面板第五个 Tab「设置」：顶部一张音多名片（版本 / 有无更新），下面按用途分组的卡片，彩色方块图标。
// 点一行在同一块玻璃里左推进去（复用 MusicDock 外观页的推入 / 右滑返回）：
// 播放 / 鱼池 / 歌词 = PondPickerForm 按分类过滤；下载管理 = AggDownloadsPage；通知 / 关于 = 本文件里的页。
// 问题反馈 / 我的反馈 用全屏表单（FCFeedback.swift，和抖多 / 果多共用），浏览器登录弹 LanLoginPage。

/// 设置分类。nil（见 SettingsNav.category）= 整张表单全显示（sheet 版 PondPicker）。
enum SettingsCategory: String, CaseIterable, Identifiable {
    case play, downloads, pond, lyrics, notices, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .play: "播放"
        case .downloads: "下载管理"
        case .pond: "鱼池"
        case .lyrics: "歌词"
        case .notices: "通知"
        case .about: "关于音多"
        }
    }

    var icon: String {
        switch self {
        case .play: "play.fill"
        case .downloads: "arrow.down.to.line"
        case .pond: "drop.fill"
        case .lyrics: "quote.bubble.fill"
        case .notices: "bell.fill"
        case .about: "info"
        }
    }

    var tint: Color {
        switch self {
        case .play: Color(red: 0.98, green: 0.36, blue: 0.42)
        case .downloads: Color(red: 0.22, green: 0.62, blue: 1.0)
        case .pond: Color(red: 0.12, green: 0.74, blue: 0.86)
        case .lyrics: Color(red: 0.62, green: 0.42, blue: 1.0)
        case .notices: Color(red: 1.0, green: 0.58, blue: 0.16)
        case .about: Color(red: 0.24, green: 0.78, blue: 0.48)
        }
    }

    var detail: String {
        switch self {
        case .play: "待播清单 · 切歌淡入淡出"
        case .pond: "池底主题 · 水底封面 · 鱼 · 水声 · 睡眠"
        case .lyrics: "播放方式 · 歌词样式 · 翻译 · 字体"
        case .downloads, .notices, .about: ""
        }
    }
}

/// 设置 Tab 当前推进去的分类。MusicDock 的外观页读它决定标题和内容。
@MainActor
final class SettingsNav: ObservableObject {
    static let shared = SettingsNav()
    @Published var category: SettingsCategory? = SettingsNav.launchCategory
    /// 问题反馈 / 我的反馈 全屏表单
    @Published var feedback: FeedbackRoute?

    enum FeedbackRoute: String, Identifiable { case new, mine; var id: String { rawValue } }

    /// 调试直达：`YD_SETTINGS=play|downloads|pond|lyrics|notices|about`、`YD_AGG=downloads` 启动即推进该分类；
    /// 旧开关 POND_SFX_PAGE=1 → 鱼池，YD_QUEUE=1 / YD_PALETTE=1 / POND_PICKER=1 → 播放。
    static let launchCategory: SettingsCategory? = {
        let env = ProcessInfo.processInfo.environment
        if let s = env["YD_SETTINGS"], let c = SettingsCategory(rawValue: s) { return c }
        if env["YD_AGG"] == "downloads" { return .downloads }
        if env["POND_SFX_PAGE"] == "1" { return .pond }
        if ["YD_QUEUE", "YD_PALETTE", "POND_PICKER"].contains(where: { env[$0] == "1" }) { return .play }
        return nil
    }()

    /// 启动就要推进设置页（MusicDock.paletteOnLaunch 用）。
    static var openOnLaunch: Bool { launchCategory != nil }
}

/// 设置里的彩色方块图标（iOS 设置那种）。
struct SettingsIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 30
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.72)], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
    }
}

/// 设置 Tab 根页。
struct AggSettingsPage: View {
    let onOpen: () -> Void
    @ObservedObject private var downloads = YDDownload.shared
    @ObservedObject private var update = YinDuoUpdate.shared
    @ObservedObject private var notices = YinDuoNotices.shared
    @ObservedObject private var core = YDAggCore.shared
    private var feedback: FCFeedbackStore { FCFeedbackStore.shared }

    private var downloadSummary: String {
        let n = downloads.tasks.count
        return n > 0 ? "下载中 \(n) 首" : downloads.downloadedCount > 0 ? "\(downloads.downloadedCount) 首 · \(YDDownload.sizeText(downloads.totalBytes))" : "没有下载"
    }

    private var loggedCount: Int { YDAggCore.allPlatforms.filter(core.isLoggedIn).count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero
                group("听歌") {
                    row(.play)
                    divider
                    row(.downloads, value: downloadSummary)
                    divider
                    row(.lyrics)
                }
                group("鱼池") {
                    row(.pond)
                }
                group("账号") {
                    action(symbol: "globe", tint: Color(red: 0.2, green: 0.55, blue: 0.95), title: "浏览器登录",
                           sub: "电脑浏览器输入地址，扫码登录各平台", value: "\(loggedCount)/5 已登录", id: "settings.lanLogin") {
                        LanLoginNav.shared.open = true
                    }
                }
                group("帮助与反馈") {
                    row(.notices, badge: notices.unread, value: notices.items.isEmpty ? "暂无" : nil)
                    divider
                    action(symbol: "exclamationmark.bubble.fill", tint: Color(red: 0.95, green: 0.3, blue: 0.3), title: "问题反馈",
                           sub: "自动带上机型和操作日志", id: "settings.feedback") { SettingsNav.shared.feedback = .new }
                    divider
                    action(symbol: "tray.full.fill", tint: Color(red: 0.35, green: 0.45, blue: 0.95), title: "我的反馈",
                           sub: "看处理进度和开发者回复", value: feedback.records.isEmpty ? nil : "\(feedback.records.count) 条",
                           badge: feedback.unreadCount, id: "settings.myFeedback") { SettingsNav.shared.feedback = .mine }
                    divider
                    action(symbol: "play.rectangle.fill", tint: Color(red: 0.14, green: 0.14, blue: 0.16), title: "抖音看教程",
                           sub: "关注「\(YinDuoAbout.douyinName)」，新功能先在这里讲", id: "settings.douyin") { YinDuoAbout.openDouyin() }
                    divider
                    row(.about, badge: update.hasUpdate ? 1 : 0, value: update.hasUpdate ? "有新版" : "v\(YinDuoAbout.version)")
                }
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: 名片

    private var hero: some View {
        Button { open(.about) } label: {
            HStack(spacing: 14) {
                AppIconImage(size: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text("音多").font(.system(size: 22, weight: .bold))
                    Text("音乐本无门户").font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                    HStack(spacing: 6) {
                        Text("v\(YinDuoAbout.version) (\(YinDuoAbout.build))").font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                        if update.hasUpdate, let v = update.latest?.version {
                            Text("新版 \(v)").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                                .padding(.horizontal, 7).padding(.vertical, 2).background(Color.cyan, in: Capsule())
                        }
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.35))
            }
            .padding(16)
            .background {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(LinearGradient(colors: [Color.cyan.opacity(0.22), Color.blue.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 24, style: .continuous), interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.hero")
    }

    // MARK: 分组 / 行

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
            VStack(spacing: 0) { content() }
                .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var divider: some View { Divider().overlay(.white.opacity(0.08)).padding(.leading, 60) }

    private func open(_ c: SettingsCategory) {
        SettingsNav.shared.category = c
        onOpen()
    }

    private func row(_ c: SettingsCategory, badge: Int = 0, value: String? = nil) -> some View {
        Button { open(c) } label: {
            cell(icon: SettingsIcon(symbol: c.icon, tint: c.tint), title: c.title, sub: c.detail, value: value, badge: badge)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.\(c.rawValue)")
    }

    private func action(symbol: String, tint: Color, title: String, sub: String = "", value: String? = nil, badge: Int = 0,
                        id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            cell(icon: SettingsIcon(symbol: symbol, tint: tint), title: title, sub: sub, value: value, badge: badge)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func cell(icon: SettingsIcon, title: String, sub: String, value: String?, badge: Int) -> some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15.5, weight: .semibold))
                if !sub.isEmpty {
                    Text(sub).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let value { Text(value).font(.system(size: 13)).foregroundStyle(.white.opacity(0.45)).lineLimit(1) }
            if badge > 0 {
                Text("\(badge)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .frame(minWidth: 18, minHeight: 18).padding(.horizontal, badge > 9 ? 4 : 0)
                    .background(Color.red, in: Capsule())
            }
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.3))
        }
        .padding(.horizontal, 15).frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

/// App 图标（读 Info.plist 里的主图标文件，读不到用音符兜底）。
struct AppIconImage: View {
    var size: CGFloat = 58
    private static let image: UIImage? = {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String], let name = files.last else { return nil }
        return UIImage(named: name)
    }()
    var body: some View {
        Group {
            if let img = Self.image { Image(uiImage: img).resizable().scaledToFill() }
            else {
                ZStack {
                    Color(red: 0.06, green: 0.13, blue: 0.24)
                    Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.cyan)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous).stroke(.white.opacity(0.12), lineWidth: 0.5))
    }
}

// MARK: - 通知页

struct SettingsNoticesPage: View {
    @ObservedObject private var notices = YinDuoNotices.shared
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if notices.items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bell.slash").font(.system(size: 30)).foregroundStyle(.white.opacity(0.35))
                        Text(loading ? "正在获取…" : "暂时没有通知").foregroundStyle(.white.opacity(0.55))
                        Text("新功能、使用教程会在这里发，也可以关注我们的抖音").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 50)
                } else {
                    if notices.unread > 0 {
                        HStack {
                            Spacer()
                            Button("全部已读") { notices.markAllRead() }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan)
                        }
                    }
                    ForEach(notices.items) { n in card(n) }
                }
                DouyinCard()
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
        .task { loading = true; await notices.refresh(); loading = false }
    }

    private func card(_ n: YinDuoNotice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !notices.isRead(n) { Circle().fill(Color.red).frame(width: 8, height: 8) }
                Text(n.title).font(.system(size: 16, weight: .bold))
                Spacer()
                if let d = n.date { Text(d).font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
            }
            Text(n.body).font(.system(size: 14)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            if let url = n.link {
                Button { notices.markRead(n); YinDuoAbout.open(url) } label: {
                    HStack(spacing: 6) {
                        Text(n.action ?? "去看看").font(.system(size: 14, weight: .semibold))
                        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.cyan)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { notices.markRead(n) }
    }
}

/// 我们的抖音：抖音色图标 + 名字 + 抖音号 + 一键打开。
struct DouyinCard: View {
    var body: some View {
        Button { YinDuoAbout.openDouyin() } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black)
                    Image(systemName: "music.note").font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(Color(red: 0.15, green: 0.95, blue: 0.93)).offset(x: -1.2, y: -1.2)
                    Image(systemName: "music.note").font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(Color(red: 1.0, green: 0.17, blue: 0.33)).offset(x: 1.2, y: 1.2).blendMode(.screen)
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("抖音 · \(YinDuoAbout.douyinName)").font(.system(size: 16, weight: .bold))
                    Text("抖音号 \(YinDuoAbout.douyinID) · 教程和新功能都在这").font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("去关注").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color(red: 1.0, green: 0.17, blue: 0.33), in: Capsule())
            }
            .padding(14)
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous), interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.douyinCard")
    }
}

// MARK: - 关于页

struct SettingsAboutPage: View {
    @ObservedObject private var update = YinDuoUpdate.shared
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 8) {
                    AppIconImage(size: 84)
                    Text("音多").font(.system(size: 24, weight: .bold))
                    Text("版本 \(YinDuoAbout.version) (\(YinDuoAbout.build))").font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .padding(.top, 10)

                updateCard
                DouyinCard()

                VStack(spacing: 0) {
                    info("抖音号", YinDuoAbout.douyinID, copy: true)
                    Divider().overlay(.white.opacity(0.08)).padding(.leading, 16)
                    info("支持平台", "汽水 · 网易云 · QQ · 酷狗 · 波点")
                    Divider().overlay(.white.opacity(0.08)).padding(.leading, 16)
                    info("账号凭证", "只存在本机，不上传")
                    Divider().overlay(.white.opacity(0.08)).padding(.leading, 16)
                    link("源码", "github.com/81199000/YinDuo", YinDuoAbout.sourceURL, id: "about.source")
                }
                .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))

                otherApps

                Text("音多只调用各平台官方网页接口，播放的都是平台给的普通文件，不破解任何加密格式。歌曲版权归各平台及权利人所有。")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)).multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .task { if update.checkedAt == nil { await update.check() } }
    }

    private var updateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SettingsIcon(symbol: "arrow.triangle.2.circlepath", tint: Color(red: 0.24, green: 0.78, blue: 0.48))
                VStack(alignment: .leading, spacing: 2) {
                    Text("版本更新").font(.system(size: 15.5, weight: .semibold))
                    Text(statusText).font(.system(size: 12)).foregroundStyle(update.hasUpdate ? Color.cyan : .white.opacity(0.5))
                }
                Spacer()
                Button {
                    Task { await update.check() }
                } label: {
                    Group {
                        if update.checking { ProgressView().controlSize(.small).tint(.white) }
                        else { Text("检查更新").font(.system(size: 13, weight: .semibold)) }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("about.checkUpdate")
            }
            if update.hasUpdate, let r = update.latest {
                if !r.notes.isEmpty {
                    Text(r.notes).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
                }
                Text("新版安装教程在我们抖音里，装新版不会丢登录和设置。")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                Button { YinDuoAbout.openDouyin() } label: {
                    Text("去抖音看怎么更新").font(.system(size: 14, weight: .bold)).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).frame(height: 42)
                        .background(Color.cyan, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(15)
        .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    /// 我们的其他 App：每行图标 + 名字 + 一句话，点开对应 GitHub；底下一行去官网全部下载。
    private var otherApps: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("我们的其他 App").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.5)).padding(.leading, 6)
            VStack(spacing: 0) {
                ForEach(YinDuoAbout.otherApps) { app in
                    Button { UIApplication.shared.open(app.url) } label: {
                        HStack(spacing: 14) {
                            Image(app.icon).resizable().scaledToFill()
                                .frame(width: 30, height: 30)
                                .clipShape(RoundedRectangle(cornerRadius: 30 * 0.27, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).font(.system(size: 15.5, weight: .semibold))
                                Text(app.blurb).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.3))
                        }
                        .padding(.horizontal, 15).frame(minHeight: 60)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("about.app.\(app.id)")
                    Divider().overlay(.white.opacity(0.08)).padding(.leading, 60)
                }
                link("全部下载", "oneduo.app", YinDuoAbout.siteURL, id: "about.site")
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func link(_ k: String, _ v: String, _ url: URL, id: String) -> some View {
        Button { UIApplication.shared.open(url) } label: {
            HStack {
                Text(k).font(.system(size: 15))
                Spacer()
                Text(v).font(.system(size: 14)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                Image(systemName: "arrow.up.right").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 16).frame(height: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var statusText: String {
        if update.checking { return "正在检查…" }
        if update.hasUpdate, let v = update.latest?.version { return "发现新版 \(v)" }
        if update.failed { return "暂时查不到，稍后再试" }
        if update.checkedAt != nil { return "已是最新版本" }
        return "启动时自动检查"
    }

    private func info(_ k: String, _ v: String, copy: Bool = false) -> some View {
        HStack {
            Text(k).font(.system(size: 15))
            Spacer()
            Text(copy && copied ? "已复制" : v).font(.system(size: 14)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            if copy { Image(systemName: "doc.on.doc").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4)) }
        }
        .padding(.horizontal, 16).frame(height: 48)
        .contentShape(Rectangle())
        .onTapGesture {
            guard copy else { return }
            UIPasteboard.general.string = v
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        }
    }
}

// MARK: - 反馈全屏表单挂点

/// 挂在根视图上：设置里点「问题反馈 / 我的反馈」弹全屏表单。
struct SettingsFeedbackHost: ViewModifier {
    @ObservedObject private var nav = SettingsNav.shared

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $nav.feedback) { route in
                NavigationStack {
                    Group {
                        switch route {
                        case .new: FCFeedbackScreen()
                        case .mine: FCMyFeedbackScreen()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭") { nav.feedback = nil }
                        }
                    }
                }
                .tint(.cyan)
                .preferredColorScheme(.dark)
            }
            .task {
                let env = ProcessInfo.processInfo.environment["YD_FEEDBACK"]
                if env == "new" { nav.feedback = .new } else if env == "mine" { nav.feedback = .mine }
            }
    }
}

/// PondPickerForm 里每一节挂这个：当前分类不是它就整节不出（nil = 全显示）。
struct SettingsSectionFilter: ViewModifier {
    let category: SettingsCategory
    let shown: SettingsCategory?
    func body(content: Content) -> some View {
        if shown == nil || shown == category { content }
    }
}

extension View {
    func settingsCategory(_ c: SettingsCategory, shown: SettingsCategory?) -> some View {
        modifier(SettingsSectionFilter(category: c, shown: shown))
    }
}
