import CodaCore
import SwiftUI

// 浏览器登录页：页面停在前台时开局域网服务 YDLanLogin（_yinduo-login._tcp），
// 电脑浏览器输入本页显示的地址就能出五家的二维码，用各平台官方 App 扫，登录结果落在这台手机的音多里。
// 页面关闭即停服务；进后台暂停监听；10 分钟自动关；停留期间保持亮屏。
// 入口：「我的」账号区一行（LanLoginEntryRow）；首次启动五家都没登录时自动弹（LanLoginHost）。
// 调试：YD_LAN=1 启动即打开本页。

/// 全局开关：入口行和首次自动弹出都只改它，由根视图上的 LanLoginHost 统一弹出。
@MainActor
final class LanLoginNav: ObservableObject {
    static let shared = LanLoginNav()
    @Published var open = false
}

/// 挂在根视图上：负责弹出页面 + 首次启动自动弹。
struct LanLoginHost: ViewModifier {
    @ObservedObject private var nav = LanLoginNav.shared
    @AppStorage("lanLoginAutoShown") private var autoShown = false

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $nav.open) { LanLoginPage { nav.open = false } }
            .task {
                let env = ProcessInfo.processInfo.environment
                if env["YD_LAN"] == "1" { nav.open = true; return }
                // 调试 / 截图启动（带 YD_* / POND_* / SLEEP_* 开关）不自动弹，免得挡住别的页面截图。
                let debugLaunch = env.keys.contains { $0.hasPrefix("YD_") || $0.hasPrefix("POND_") || $0.hasPrefix("SLEEP_") }
                guard !autoShown, !debugLaunch else { return }
                autoShown = true
                // 等账号表从钥匙串 / 偏好里读完再判断。
                try? await Task.sleep(for: .seconds(1.2))
                if !YDAggCore.allPlatforms.contains(where: YDAggCore.shared.isLoggedIn) { nav.open = true }
            }
    }
}

/// 「我的」账号区里的入口行。
struct LanLoginEntryRow: View {
    var body: some View {
        Button { LanLoginNav.shared.open = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe").font(.system(size: 15, weight: .semibold)).foregroundStyle(.cyan)
                    .frame(width: 22)
                Text("浏览器登录").font(.system(size: 15, weight: .semibold))
                Text("电脑浏览器打开地址扫码").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 16).frame(height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LanLoginPage: View {
    let close: () -> Void
    @ObservedObject private var lan = YDLanLogin.shared
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var qishui = YDQishui.shared
    @ObservedObject private var platforms = YDPlatforms.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var idleBefore = false
    /// 本页直接展开登录的那一家
    @State private var openPane: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    SectionHeader(title: "本机地址")
                    addressCard
                    SectionHeader(title: "平台")
                    platformCard
                    SectionHeader(title: "已打开的浏览器")
                    clientsCard
                    Text("登录凭证只保存在这台手机上，浏览器只拿到二维码和登录状态。离开本页或 10 分钟后服务自动关闭。")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                        .padding(.top, 14).padding(.horizontal, 4)
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("浏览器登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("完成", action: close).fontWeight(.semibold) }
            }
        }
        .preferredColorScheme(.dark)
        .modifier(QishuiVerificationSheet())   // 汽水短信 / 扫码遇到 2046 时官方验证组件在这里弹
        .onAppear {
            idleBefore = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            lan.start()
        }
        .onDisappear {
            lan.stop()
            // 恢复旧值，但 App 在前台时保持不息屏（前台默认常亮，不能被这里关回去）
            UIApplication.shared.isIdleTimerDisabled = idleBefore
                || SleepClock.keepScreenAwake(foreground: UIApplication.shared.applicationState == .active)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: lan.resume()
            case .background: lan.pause()
            default: break
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("在电脑浏览器里扫码登录").font(.system(size: 22, weight: .bold))
            Text("电脑和手机连同一个 Wi‑Fi，在电脑浏览器地址栏输入下面的地址，点平台出二维码，用那家官方 App 扫。\n也可以直接点下面没登录的平台，在本机出码。")
                .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 12)
    }

    private var addressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(lan.isRunning ? Color.green : Color.orange).frame(width: 8, height: 8)
                Text(lan.isRunning ? "服务已开启" : (lan.notice == nil ? "正在开启…" : "服务已关闭"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let stopsAt = lan.stopsAt, lan.isRunning {
                    Text(timerInterval: Date()...stopsAt, countsDown: true).monospacedDigit()
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    Text("后关闭").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                }
            }
            if let port = lan.port {
                if lan.addresses.isEmpty {
                    Text("没连上 Wi‑Fi，电脑浏览器打不开这台手机").font(.system(size: 15)).foregroundStyle(.orange)
                } else {
                    ForEach(lan.addresses, id: \.self) { ip in
                        Text("http://\(ip):\(String(port))").font(.system(size: 22, weight: .bold, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .textSelection(.enabled)
                    }
                }
            }
            if let name = lan.serviceName {
                Text("局域网名称：\(name)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
            }
            if let notice = lan.notice {
                Text(notice).font(.system(size: 13)).foregroundStyle(.orange)
                Button("重新开启") { lan.start() }.buttonStyle(.bordered).font(.system(size: 13))
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var platformCard: some View {
        VStack(spacing: 0) {
            ForEach(YDLanProtocol.platforms, id: \.id) { p in
                // 没登录的点一下就在本页直接出这家的二维码（不用电脑也能登）；再点收起
                Button {
                    guard !core.isLoggedIn(p.id) else { return }
                    withAnimation(.snappy) { openPane = openPane == p.id ? nil : p.id }
                } label: {
                    HStack(spacing: 12) {
                        Circle().fill(PlatformBrand.color(p.id)).frame(width: 10, height: 10)
                        Text(PlatformBrand.name(p.id)).font(.system(size: 15, weight: .semibold))
                        Spacer()
                        status(p.id)
                        if !core.isLoggedIn(p.id) {
                            Image(systemName: openPane == p.id ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .padding(.horizontal, 16).frame(height: 48).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if openPane == p.id && !core.isLoggedIn(p.id) {
                    Group {
                        if p.id == "qishui" { QRLoginPane().colorScheme(.dark) }
                        else if p.id == "qq" { QQLoginPane() }
                        else if let platform = Platform(rawValue: p.id) { PlatformQRPane(platform: platform) }
                    }
                    .padding(.bottom, 14).transition(.opacity)
                }
                if p.id != YDLanProtocol.platforms.last?.id { Divider().overlay(.white.opacity(0.1)).padding(.leading, 38) }
            }
        }
        .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @ViewBuilder private func status(_ p: String) -> some View {
        if let name = core.nickname(p) {
            Text("✓ \(name)").font(.system(size: 14, weight: .semibold)).foregroundStyle(.green).lineLimit(1)
        } else if lan.scanStates[p] == "scanned" {
            Text("已扫码，请在手机上确认").font(.system(size: 13, weight: .semibold)).foregroundStyle(.yellow)
        } else if lan.scanStates[p] == "waiting" {
            Text("浏览器已出码，等待扫码").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
        } else {
            Text("未登录").font(.system(size: 13)).foregroundStyle(.white.opacity(0.45))
        }
    }

    private var clientsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if lan.clients.isEmpty {
                Text("还没有浏览器打开").font(.system(size: 14)).foregroundStyle(.white.opacity(0.5))
                    .padding(16)
            } else {
                ForEach(lan.clients) { c in
                    HStack(spacing: 12) {
                        Image(systemName: "desktopcomputer").foregroundStyle(.cyan)
                        Text(c.ip).font(.system(size: 15, weight: .semibold, design: .monospaced))
                        Spacer()
                        Text(c.lastSeen, style: .time).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.horizontal, 16).frame(height: 44)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
