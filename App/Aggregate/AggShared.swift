import CodaCore
import SwiftUI

// 多平台聚合：App 侧共享小件（各功能页只引用，改动前先确认不影响其它页面）。
// 分工见 docs/aggregate-ownership.md。

/// 调试直达：`YD_AGG=search|today|artist|mine|order|settings|downloads` 启动即打开面板停在对应 Tab；`YD_AGG=source` 打开专辑卡。
/// order / source 由对应页面自己读 `AggDebug.screen` 再弹各自的 sheet。
enum AggDebug {
    static let screen = ProcessInfo.processInfo.environment["YD_AGG"] ?? ""

    static var tab: PanelTab? {
        switch screen {
        case "search": .search
        case "today", "explore", "charts": .today
        case "artist": .artist
        case "mine", "order", "download-select": .mine
        case "downloads", "settings": .settings
        default: nil
        }
    }

    /// App.init 里调用：复用底栏原有的 YD_PANEL / YD_ALBUM 调试开关。
    static func bootstrap() {
        if screen == "source" { setenv("YD_ALBUM", "1", 1) } else if tab != nil { setenv("YD_PANEL", "1", 1) }
    }
}

/// 页面内二级页顶上的「‹ 返回」条。
struct AggBackBar: View {
    var title = ""
    let back: () -> Void
    var body: some View {
        HStack {
            Button(action: back) { Label("返回", systemImage: "chevron.left").font(.system(size: 15, weight: .semibold)) }
                .buttonStyle(.plain)
            Spacer()
            Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Spacer()
            Color.clear.frame(width: 56, height: 1)
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
    }
}

/// 平台小标：色点 + 简称（Tab、分区头、来源行共用）。
struct AggPlatformLabel: View {
    let platform: String
    var selected = false
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(PlatformBrand.color(platform)).frame(width: 8, height: 8)
            Text(Platform(rawValue: platform)?.name ?? platform)
                .font(.system(size: 14, weight: selected ? .bold : .medium))
                .foregroundStyle(selected ? .white : .white.opacity(0.6))
        }
    }
}

/// 一家都没登录时的占位（任一平台登录即可用），点了跳「我的」去登录。
struct AggLoginHint: View {
    let go: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "qrcode.viewfinder").font(.system(size: 40)).foregroundStyle(.cyan)
            Text("先登录任一音乐平台").font(.headline)
            Text("汽水 / 网易云 / QQ / 酷狗 / 波点，登录哪家聚合哪家").font(.footnote).foregroundStyle(.white.opacity(0.6))
            Button("去「我的」登录", action: go).buttonStyle(.borderedProminent).tint(.cyan)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }
}
