import CodaCore
import SwiftUI

// 展开面板骨架与通用行组件（从 MusicDock.swift 拆出）

enum PanelTab: String, CaseIterable { case today = "今天", search = "搜索", artist = "歌手", mine = "我的", settings = "设置" }

/// 面板摆法（按屏幕宽度分）：外屏窄 → 一列；内屏（竖屏、横屏同一套底部上拉）→ 内容两列。
/// 半折叠按下半屏鱼池的宽度：够宽两列，否则一列。
enum PanelPose: Equatable {
    case outer, inner
    init(size: CGSize, area: CGRect) { self = area.width >= 560 ? .inner : .outer }
}

private struct PanelColumnsKey: EnvironmentKey { static let defaultValue = 1 }
extension EnvironmentValues {
    /// 面板页的列数：内屏竖屏 2，其余 1。各页自己决定怎么分两列。
    var panelColumns: Int {
        get { self[PanelColumnsKey.self] }
        set { self[PanelColumnsKey.self] = newValue }
    }
}

/// 两列时左右并排、顶对齐；一列时上下叠。页面只给出左右两块内容，不用各写两套。
struct PanelColumns<L: View, R: View>: View {
    @Environment(\.panelColumns) private var columns
    @ViewBuilder var left: L
    @ViewBuilder var right: R
    var body: some View {
        if columns >= 2 {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 0) { left }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) { right }.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            left
            right
        }
    }
}

enum PanelDetail: Equatable {
    case playlist(YDPlaylist)
    case artist(YDArtist)
}

struct MusicPanel: View {
    @ObservedObject var player: SongPlayer
    let onClose: () -> Void
    let onPalette: () -> Void
    @ObservedObject private var qishui = YDQishui.shared
    @ObservedObject private var platforms = YDPlatforms.shared
    @AppStorage("panelTab") private var tab: PanelTab = .today
    @State private var detail: PanelDetail?
    /// 多平台聚合界面（默认开）；关掉回旧版 TodayTab / SearchTab / ArtistTab / MineTab（旧代码保留不删）。
    @AppStorage("aggUI") private var aggUI = true
    /// 长按菜单「去歌手页 / 去专辑页」：切到歌手 Tab，AggArtistPage 接走路由。
    @ObservedObject private var songMenu = SongMenuCenter.shared

    var body: some View {
        if aggUI { aggregate } else { classic }
    }

    /// 聚合版：顶部仍是四个 Tab，下方整块交给 App/Aggregate/ 的页面（页面自己管滚动 / 内边距 / 详情导航）。
    private var aggregate: some View {
        VStack(spacing: 0) {
            TabStrip(tab: $tab).padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 8)
            aggregateBody
        }
        .scrollIndicators(.hidden)
        .onAppear { if let t = AggDebug.tab { tab = t }; if songMenu.pendingRoute != nil { tab = .artist } }
        .onChange(of: songMenu.pendingRoute) { _, r in if r != nil { withAnimation(.snappy) { tab = .artist } } }
    }

    private var aggregateBody: some View {
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .today: AggTodayPage(player: player, played: onClose)
                case .search: AggSearchPage(player: player, played: onClose)
                case .artist: AggArtistPage(player: player, played: onClose)
                case .mine: AggMinePage(player: player, played: onClose)
                case .settings: AggSettingsPage(onOpen: onPalette)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
    }

    private var classic: some View {
        VStack(spacing: 0) {
            if let detail {
                HStack {
                    Button { self.detail = nil } label: { Label("返回", systemImage: "chevron.left").font(.system(size: 15, weight: .semibold)) }
                        .buttonStyle(.plain)
                    Spacer()
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
                ScrollView { detailView(detail).padding(.horizontal, 16).padding(.bottom, 12) }
            } else {
                TabStrip(tab: $tab).padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 8)
                ScrollView {
                    Group {
                        // 搜索：任一平台登录即可；今天 / 歌手仍是汽水的推荐与歌手库。
                        if tab != .mine && tab != .settings && !(qishui.isLoggedIn || (tab == .search && !platforms.nicknames.isEmpty)) {
                            LoginPrompt { tab = .mine }
                        } else {
                            switch tab {
                            case .today: TodayTab(player: player, open: { detail = $0 }, played: onClose)
                            case .search: SearchTab(player: player, open: { detail = $0 }, played: onClose)
                            case .artist: ArtistTab(open: { detail = $0 })
                            case .mine: MineTab(player: player, open: { detail = $0 }, played: onClose,
                                                onPalette: { SettingsNav.shared.category = nil; onPalette() })
                            case .settings: AggSettingsPage(onOpen: onPalette)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
            }
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .animation(.snappy, value: detail)
    }

    @ViewBuilder
    private func detailView(_ d: PanelDetail) -> some View {
        switch d {
        case .playlist(let p): PlaylistDetail(player: player, playlist: p, played: onClose)
        case .artist(let a): ArtistDetail(player: player, artist: a, played: onClose)
        }
    }
}

struct TabStrip: View {
    @Binding var tab: PanelTab
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 4) {
            ForEach(PanelTab.allCases, id: \.self) { t in
                Button { withAnimation(.snappy) { tab = t } } label: {
                    Text(t.rawValue).font(.system(size: 15, weight: tab == t ? .bold : .medium))
                        .foregroundStyle(tab == t ? .white : .white.opacity(0.6))
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background {
                            if tab == t {
                                Capsule().fill(.white.opacity(0.18)).matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .liquidGlass(Capsule())
    }
}

struct SectionHeader: View {
    let title: String
    var action: String?
    var onAction: (() -> Void)?
    var body: some View {
        HStack {
            Text(title).font(.system(size: 17, weight: .bold))
            Spacer()
            if let action, let onAction {
                Button(action, action: onAction).font(.system(size: 13, weight: .semibold)).foregroundStyle(.cyan)
            }
        }
        .padding(.top, 16).padding(.bottom, 8)
    }
}

struct PlatformDots: View {
    var lit: [Platform]
    var size: CGFloat = 7
    var body: some View {
        HStack(spacing: 4) {
            ForEach(lit, id: \.self) { p in Circle().fill(p.color).frame(width: size, height: size) }
        }
    }
}

struct SongRow: View {
    let song: YDSong
    var index: Int?
    var playing = false
    @ObservedObject private var offline = YDAggOffline.shared   // 置灰 / 改用（探测定论后由 settle 发布，不盯整张探测表）
    var body: some View {
        let state = offline.state(song)
        HStack(spacing: 12) {
            if let index {
                Text("\(index + 1)").font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45)).frame(width: 22)
            }
            CoverThumb(url: song.coverURL, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(playing ? .cyan : .white)
                Text(song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                AggOfflineNote(state: state)
                DownloadNoteLine(song: song)
            }
            Spacer(minLength: 6)
            if playing { Image(systemName: "waveform").foregroundStyle(.cyan).symbolEffect(.variableColor.iterative) }
            DownloadBadge(song: song)
            PlatformDots(lit: [Platform(rawValue: song.provider) ?? .qishui])
        }
        .padding(.vertical, 6)
        .opacity(state.isGrey ? 0.4 : 1)
        .contentShape(Rectangle())
        .onAppear { offline.resolve(song) }
        // 长按菜单统一由 songRowMenu 提供（含「下载 / 删除下载」），这里不再单独挂 contextMenu，避免内层菜单盖住外层
    }
}

/// 本家已退出的歌：行上一行小字（「汽水未登录」/「改用QQ」/「汽水未登录，别家没有这首」）。
struct AggOfflineNote: View {
    let state: YDAggRowState
    var body: some View {
        if let note = state.note {
            HStack(spacing: 4) {
                Image(systemName: state.isGrey ? "person.crop.circle.badge.xmark" : state.isLocalOnly ? "arrow.down.circle" : "arrow.triangle.swap")
                Text(note).lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(state.isGrey ? Color.orange : state.isLocalOnly ? Color.white.opacity(0.5) : Color.cyan.opacity(0.85))
            .accessibilityIdentifier("aggOfflineNote")
        }
    }
}

struct LoginPrompt: View {
    let go: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "qrcode.viewfinder").font(.system(size: 40)).foregroundStyle(.cyan)
            Text("先登录汽水音乐").font(.headline)
            Text("登录后才能拿推荐、搜歌和整曲播放").font(.footnote).foregroundStyle(.white.opacity(0.6))
            Button("去扫码登录", action: go).buttonStyle(.borderedProminent).tint(.cyan)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }
}

// MARK: 今天
