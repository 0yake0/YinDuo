import CodaCore
import SwiftUI

// 歌单广场 + 排行榜。入口在「今天」页最下面两块；点进去在同一块面板里左推（同「我的 → 外观设置」），
// 右滑 / 点「‹」返回；里面再点歌单 / 榜单继续往里推，复用今天页的歌单详情（AggTodayListDetail）。
// 数据全走 YinDuoBridge/YDAggExplore.swift（上游 ExploreCategory / ExploreCategoryModel / toplists 现成件）。
//
// 调试直达（截图用）：YD_AGG=explore 进歌单广场（YD_EXPLORE_CAT=摇滚 选分类，YD_EXPLORE_OPEN=1 打开第一张歌单）；
// YD_AGG=charts 进排行榜（YD_EXPLORE_TAB=qq 选平台 Tab，YD_EXPLORE_HOT=1 直接打开热歌合榜全部）。
// 实测：YD_EXPLORE_TEST=1 跑一遍分类 / 歌单 / 榜单 / 合榜并各放一首，日志前缀 `YDEX`。

// MARK: - 面板内推页导航（MusicDock 读它画页、管右滑返回）

enum AggExploreRoute: Hashable {
    case square, charts, hot
    case list(YDAggList)

    var key: String {
        switch self {
        case .square: "square"
        case .charts: "charts"
        case .hot: "hot"
        case .list(let l): "list:\(l.id)"
        }
    }

    var title: String {
        switch self {
        case .square: "歌单广场"
        case .charts: "排行榜"
        case .hot: "热歌合榜"
        case .list(let l): l.name
        }
    }
}

@MainActor
final class AggExploreNav: ObservableObject {
    static let shared = AggExploreNav()
    @Published private(set) var stack: [AggExploreRoute] = []

    static let animation = Animation.spring(response: 0.38, dampingFraction: 0.9)

    private init() {
        switch AggDebug.screen {
        case "explore": stack = [.square]
        case "charts": stack = ProcessInfo.processInfo.environment["YD_EXPLORE_HOT"] == "1" ? [.charts, .hot] : [.charts]
        default: break
        }
    }

    func push(_ route: AggExploreRoute) {
        // 右滑返回起手按在卡片上时，松手那一下卡片也会收到点按：返回中 / 刚返回 0.4 秒内的推页一律不认。
        if let at = lastSwipe, Date().timeIntervalSince(at) < 0.4 { return }
        withAnimation(Self.animation) { stack.append(route) }
    }

    /// MusicDock 右滑跟手时每帧调用。
    func swiping() { lastSwipe = Date() }
    private var lastSwipe: Date?

    /// 不带动画：给 MusicDock 在自己的动画事务里用。
    func popLast() { _ = stack.popLast() }

    func pop() {
        withAnimation(Self.animation) { _ = stack.popLast() }
    }
}

/// 推进来的一页：顶上「‹ 标题」栏（同外观设置）+ 内容。
struct AggExplorePage: View {
    @ObservedObject var player: SongPlayer
    let route: AggExploreRoute
    let played: () -> Void
    let back: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: back) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold))
                        Text(route.title).font(.system(size: 17, weight: .bold)).lineLimit(1)
                    }
                    .frame(height: 44).padding(.trailing, 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("exploreBack")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            Group {
                switch route {
                case .square: AggSquareView(player: player, played: played)
                case .charts: AggChartsView(player: player, played: played)
                case .hot: ScrollView { AggHotList(player: player, played: played).padding(.horizontal, 16).padding(.bottom, 16) }
                case .list(let l):
                    ScrollView { AggTodayListDetail(player: player, list: l, played: played).padding(.horizontal, 16).padding(.bottom, 12) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
        .contentShape(Rectangle())
        .scrollIndicators(.hidden)
    }
}

// MARK: - 今天页最下面的两块入口

struct AggExploreEntries: View {
    @ObservedObject private var explore = YDAggExplore.shared
    @ObservedObject private var core = YDAggCore.shared

    /// 今天页最底下一行小链接（上面已经有混排歌单 / 热歌合榜，这里只留去「全部」的路）。
    var body: some View {
        HStack(spacing: 10) {
            entry(title: "歌单广场", icon: "square.grid.2x2.fill", tint: .teal,
                  detail: explore.categories.isEmpty ? nil : "\(explore.categories.count) 个分类") {
                AggExploreNav.shared.push(.square)
            }
            entry(title: "排行榜", icon: "chart.bar.fill", tint: .orange, detail: "各家官方榜") {
                AggExploreNav.shared.push(.charts)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 14)
        .task { await explore.loadCategories() }
    }

    private func entry(title: String, icon: String, tint: Color, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
                Text(title).font(.system(size: 13, weight: .bold))
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)) }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 14).frame(height: 34)
            .liquidGlass(Capsule(), interactive: true, tint: tint.opacity(0.14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("exploreEntry-\(title)")
    }
}

// MARK: - 歌单广场

private struct AggSquareView: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var explore = YDAggExplore.shared
    @State private var selected = ProcessInfo.processInfo.environment["YD_EXPLORE_CAT"] ?? ""

    private var current: YDAggExploreCategory? {
        explore.categories.first { $0.title == selected } ?? explore.categories.first
    }

    var body: some View {
        VStack(spacing: 0) {
            chips
            if let current {
                AggSquareGrid(feed: explore.feed(current.title), platforms: current.platforms)
                    .id(current.title)
            } else {
                AggExploreEmpty(text: "登录任一平台后，这里按分类混排各家歌单")
            }
        }
        .task { await explore.loadCategories() }
    }

    private var chips: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(explore.categories) { c in
                        let on = c.title == current?.title
                        Button { withAnimation(.snappy) { selected = c.title } } label: {
                            Text(c.title).font(.system(size: 14, weight: on ? .bold : .medium))
                                .foregroundStyle(on ? .white : .white.opacity(0.7))
                                .padding(.horizontal, 14).frame(height: 34)
                                .liquidGlass(Capsule(), interactive: true, tint: on ? .cyan.opacity(0.4) : nil)
                        }
                        .buttonStyle(.plain)
                        .id(c.title)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
            .onAppear { if !selected.isEmpty { proxy.scrollTo(selected, anchor: .center) } }
        }
        .padding(.bottom, 6)
    }
}

/// 一个分类的歌单：各家轮流混排，卡片左上角平台色点；滚到底自动加载下一页。
private struct AggSquareGrid: View {
    @ObservedObject var feed: YDAggExploreFeed
    let platforms: [String]
    @State private var width: CGFloat = 360

    private let spacing: CGFloat = 12
    private var columns: Int { max(3, Int((width + spacing) / 118)) }
    private var side: CGFloat { floor((width - spacing * CGFloat(columns - 1)) / CGFloat(columns)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("来自").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    ForEach(platforms, id: \.self) { p in
                        HStack(spacing: 3) {
                            Circle().fill(PlatformBrand.color(p)).frame(width: 7, height: 7)
                            Text(Platform(rawValue: p)?.name ?? p).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    Spacer()
                    if !feed.items.isEmpty {
                        Text("\(feed.items.count) 个").font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.white.opacity(0.45))
                    }
                }
                .padding(.vertical, 6)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: spacing, alignment: .top), count: columns),
                          alignment: .leading, spacing: 16) {
                    ForEach(feed.items) { item in
                        Button { AggExploreNav.shared.push(.list(item)) } label: { AggSquareCard(list: item, side: side) }
                            .buttonStyle(.plain)
                            .onAppear { if item.id == feed.items.last?.id { Task { await feed.loadMore() } } }
                    }
                }
                footer.padding(.top, 14)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
            .onGeometryChange(for: CGFloat.self) { $0.size.width - 32 } action: { width = max(200, $0) }
        }
        .refreshable { await feed.refresh(force: true) }
        .task {
            await feed.refresh()
        }
    }

    @ViewBuilder private var footer: some View {
        if feed.isLoading {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text(feed.items.isEmpty ? "正在拉各家歌单…" : "加载更多…").font(.system(size: 13)) }
                .foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity)
        } else if let error = feed.errorMessage {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(error).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                Spacer(minLength: 6)
                Button("重试") { Task { await feed.loadMore() } }.font(.system(size: 13, weight: .bold))
            }
            .padding(12)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if feed.isSettled && feed.items.isEmpty {
            AggExploreEmpty(text: "这个分类暂时没有歌单")
        } else if feed.isSettled && !feed.hasMore {
            Text("没有更多了").font(.system(size: 12)).foregroundStyle(.white.opacity(0.35)).frame(maxWidth: .infinity)
        }
    }
}

struct AggSquareCard: View {
    let list: YDAggList
    let side: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            CoverThumb(url: list.coverURL, size: side)
                .overlay(alignment: .topLeading) {
                    Circle().fill(PlatformBrand.color(list.platform)).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1))
                        .padding(7)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let c = list.caption, !c.isEmpty, c.count <= 8 {
                        HStack(spacing: 2) {
                            Image(systemName: "play.fill").font(.system(size: 7, weight: .bold))
                            Text(c).font(.system(size: 10, weight: .semibold).monospacedDigit())
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.45), in: Capsule()).padding(6)
                    }
                }
            Text(list.name).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                .frame(width: side, alignment: .leading)
        }
        .frame(width: side, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - 排行榜

private struct AggChartsView: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var explore = YDAggExplore.shared
    @ObservedObject private var core = YDAggCore.shared
    /// "" = 聚合；否则平台 id。
    @State private var scope = ProcessInfo.processInfo.environment["YD_EXPLORE_TAB"] ?? ""

    var body: some View {
        VStack(spacing: 0) {
            tabs
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if explore.chartPlatforms.isEmpty {
                        AggExploreEmpty(text: "登录任一平台后，这里列出各家官方榜")
                    } else if scope.isEmpty {
                        AggHotCard(player: player, played: played).padding(.top, 4)
                        ForEach(explore.chartPlatforms, id: \.self) { p in
                            AggChartGroup(platform: p, limit: 6, showHead: true, more: { scope = p })
                        }
                    } else {
                        AggChartGroup(platform: scope, limit: nil, showHead: false, more: {})
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
            .refreshable {
                await explore.loadCharts(force: true)
                if scope.isEmpty { await explore.loadHot(force: true) }
            }
        }
        .task { await explore.loadCharts() }
        .onChange(of: explore.chartPlatforms) { _, ps in if !scope.isEmpty, !ps.contains(scope) { scope = "" } }
    }

    private var tabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                tab("") {
                    Text("音多").font(.system(size: 14, weight: scope.isEmpty ? .bold : .medium))
                        .foregroundStyle(scope.isEmpty ? .white : .white.opacity(0.6))
                }
                ForEach(explore.chartPlatforms, id: \.self) { p in
                    tab(p) { AggPlatformLabel(platform: p, selected: scope == p) }
                }
            }
            .padding(.horizontal, 20).frame(height: 34)
        }
        .scrollIndicators(.hidden)
        .padding(.bottom, 6)
    }

    private func tab<L: View>(_ id: String, @ViewBuilder label: () -> L) -> some View {
        Button { withAnimation(.snappy) { scope = id } } label: {
            label().padding(.vertical, 6)
                .overlay(alignment: .bottom) { if scope == id { Capsule().fill(.white).frame(height: 2).offset(y: 4) } }
        }
        .buttonStyle(.plain)
    }
}

/// 一家的官方榜：每榜一行，封面 + 榜名 + 前 3 首。
private struct AggChartGroup: View {
    let platform: String
    /// 聚合 Tab 每家只列前几张，其余点「全部」去那家 Tab。
    let limit: Int?
    let showHead: Bool
    let more: () -> Void
    @ObservedObject private var explore = YDAggExplore.shared
    @State private var retrying = false

    private var all: [YDAggTopChart] { explore.charts[platform] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showHead {
                HStack(spacing: 8) {
                    Circle().fill(PlatformBrand.color(platform)).frame(width: 10, height: 10)
                    Text(YDAggCore.shared.name(platform)).font(.system(size: 18, weight: .heavy))
                    if explore.chartsLoading.contains(platform) { ProgressView().controlSize(.small) }
                    Spacer()
                    if let limit, all.count > limit {
                        Button(action: more) {
                            Text("全部 \(all.count) 个榜 ›").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.cyan)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 22).padding(.bottom, 6)
            }
            if let error = explore.chartErrors[platform], all.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("榜单没拉到：\(error)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                    Spacer(minLength: 6)
                    Button(retrying ? "重试中…" : "重试") {
                        retrying = true
                        Task { await explore.retryCharts(platform); retrying = false }
                    }
                    .font(.system(size: 13, weight: .bold)).disabled(retrying)
                }
                .padding(12)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if all.isEmpty, explore.chartsLoading.contains(platform) || !showHead {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("加载中…").font(.system(size: 13)) }
                    .foregroundStyle(.white.opacity(0.6)).padding(.vertical, 12)
            }
            ForEach(limit.map { Array(all.prefix($0)) } ?? all) { chart in
                Button { AggExploreNav.shared.push(.list(chart.list)) } label: { AggChartRow(chart: chart) }
                    .buttonStyle(.plain)
            }
        }
    }
}

struct AggChartRow: View {
    let chart: YDAggTopChart
    @ObservedObject private var explore = YDAggExplore.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CoverThumb(url: chart.coverURL, size: 84)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(chart.name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                    if let c = chart.caption, !c.isEmpty {
                        Text(c).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                    }
                }
                if let songs = explore.previews[chart.id] {
                    ForEach(Array(songs.enumerated()), id: \.offset) { i, s in
                        HStack(spacing: 6) {
                            Text("\(i + 1)").font(.system(size: 12, weight: .heavy).monospacedDigit())
                                .foregroundStyle(i == 0 ? PlatformBrand.color(chart.platform) : .white.opacity(0.5)).frame(width: 12)
                            Text(s.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            Text(s.artist).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                        }
                    }
                } else if explore.previewErrors.contains(chart.id) {
                    Text("前 3 首没拉到，点进去看全部").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.4))
                } else {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(.white.opacity(0.08)).frame(width: 140, height: 10).padding(.vertical, 3)
                    }
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.3))
                .padding(.top, 32)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .task { await explore.loadPreview(chart) }
    }
}

// MARK: - 热歌合榜

/// 聚合 Tab 顶上的大卡：前 5 首 + 「查看全部」。
struct AggHotCard: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var explore = YDAggExplore.shared
    static let name = "热歌合榜"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 22, weight: .heavy))
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                }
                Spacer()
                Button { play(0) } label: {
                    Image(systemName: playing ? "waveform" : "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .frame(width: 56, height: 56)
                        .liquidGlass(Circle(), interactive: true, tint: .orange.opacity(0.45))
                }
                .buttonStyle(.plain).disabled(explore.hot.isEmpty)
            }
            if !explore.hot.isEmpty {
                Divider().overlay(.white.opacity(0.12))
                VStack(spacing: 6) {
                    ForEach(Array(explore.hot.prefix(5).enumerated()), id: \.element.id) { i, e in
                        Button { play(i) } label: { AggHotRow(entry: e, index: i, playing: player.current?.id == e.song.id, compact: true) }
                            .buttonStyle(.plain)
                    }
                }
                Button { AggExploreNav.shared.push(.hot) } label: {
                    HStack {
                        Text("查看全部 \(explore.hot.count) 首").font(.system(size: 13, weight: .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.cyan).frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            } else if explore.hotLoading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在合并各家热歌榜…").font(.system(size: 13)) }
                    .foregroundStyle(.white.opacity(0.6))
            }
            if let e = explore.hotError {
                HStack(spacing: 8) {
                    Text(e).font(.system(size: 12)).foregroundStyle(.orange.opacity(0.9)).lineLimit(2)
                    Spacer()
                    Button("重试") { Task { await explore.loadHot(force: true) } }.font(.system(size: 12.5, weight: .bold))
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .liquidGlass(RoundedRectangle(cornerRadius: 26, style: .continuous), interactive: true, tint: .orange.opacity(0.14))
        .task { await explore.loadHot() }
    }

    private var title: String {
        let n = explore.hotSources.count
        return n >= 2 ? "\(Self.chinese(n))家\(Self.name)" : Self.name
    }

    private var subtitle: String {
        if explore.hotSources.isEmpty { return "各家热歌榜合并，同一首只留一行，色点标出它在哪几家榜上" }
        let names = YDAggCore.shared.platforms.compactMap { p in explore.hotSources[p].map { "\(Platform(rawValue: p)?.name ?? p)「\($0)」" } }
        return names.joined(separator: " · ") + " · 去重后 \(explore.hot.count) 首"
    }

    private var playing: Bool { player.sourceName == Self.name && player.hasQueue }

    private func play(_ i: Int) {
        let songs = explore.hot.map(\.song)
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: Self.name)
        played()
    }

    static func chinese(_ n: Int) -> String { ["零", "一", "两", "三", "四", "五", "六"][min(max(n, 0), 6)] }
}

/// 热歌合榜全部（推进来的一页）。
private struct AggHotList: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var explore = YDAggExplore.shared

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("上榜家数越多、名次越靠前排越前。色点旁的数字是那家榜上的名次。")
                    .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5))
                Spacer(minLength: 6)
                Button { play(0) } label: {
                    Label("全部播放", systemImage: "play.fill").font(.system(size: 13, weight: .bold))
                        .padding(.horizontal, 14).frame(height: 34)
                        .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                }
                .buttonStyle(.plain).disabled(explore.hot.isEmpty)
            }
            .padding(.vertical, 8)
            if explore.hot.isEmpty {
                if explore.hotLoading {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在合并各家热歌榜…").font(.system(size: 13)) }
                        .foregroundStyle(.white.opacity(0.6)).padding(.vertical, 12)
                } else if let e = explore.hotError {
                    Text(e).font(.system(size: 13)).foregroundStyle(.orange).padding(.vertical, 12)
                }
            }
            ForEach(Array(explore.hot.enumerated()), id: \.element.id) { i, e in
                Button { play(i) } label: { AggHotRow(entry: e, index: i, playing: player.current?.id == e.song.id, compact: false) }
                    .buttonStyle(.plain)
            }
        }
        .task { await explore.loadHot() }
    }

    private func play(_ i: Int) {
        let songs = explore.hot.map(\.song)
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: AggHotCard.name)
        played()
    }
}

private struct AggHotRow: View {
    let entry: YDAggHotEntry
    let index: Int
    let playing: Bool
    let compact: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index + 1)").font(.system(size: 14, weight: .heavy).monospacedDigit())
                .foregroundStyle(index < 3 ? .orange : .white.opacity(0.45)).frame(width: 24)
            CoverThumb(url: entry.song.coverURL, size: compact ? 34 : 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.song.title).font(.system(size: compact ? 14 : 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(playing ? .cyan : .white)
                Text(entry.song.artist).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                ForEach(Array(zip(entry.platforms, entry.ranks)), id: \.0) { p, r in
                    HStack(spacing: 2) {
                        Circle().fill(PlatformBrand.color(p)).frame(width: 7, height: 7)
                        if !compact { Text("\(r)").font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.6)) }
                    }
                }
            }
        }
        .padding(.vertical, compact ? 2 : 5)
        .contentShape(Rectangle())
    }
}

private struct AggExploreEmpty: View {
    let text: String
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.white.opacity(0.55))
            .frame(maxWidth: .infinity).padding(.vertical, 40)
    }
}
