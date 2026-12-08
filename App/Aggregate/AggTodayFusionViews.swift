import SwiftUI
import CodaCore

// 今天页「聚合」Tab 的混排货架（数据见 YDAggFusion.swift）。卡片复用歌单广场 / 排行榜现成件。

/// 为你推荐歌单：各家歌单交错，方形封面横滑，左上色点标出处（复用歌单广场的 AggSquareCard）。
struct AggFusionPlaylists: View {
    let lists: [YDAggList]
    let open: (YDAggList) -> Void
    @Environment(\.panelColumns) private var columns

    var body: some View {
        if !lists.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                AggTodaySubhead(title: "为你推荐歌单", detail: platformsLine)
                    .padding(.top, 8)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(lists) { l in
                            Button { open(l) } label: { AggSquareCard(list: l, side: columns >= 2 ? 118 : 112) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .accessibilityIdentifier("aggFusionPlaylists")
        }
    }

    private var platformsLine: String {
        let n = Set(lists.map(\.platform)).count
        return n >= 2 ? "\(n) 家混排" : ""
    }
}

/// 模式探索：大卡网格，封面铺满 + 主色渐变 + 标题 / 副标题（汽水「发现」页那种）。内屏三列、外屏两列。
struct AggModeGrid: View {
    let cards: [YDAggModeCard]
    let open: (YDAggList) -> Void
    @Environment(\.panelColumns) private var columns
    @State private var expanded = false

    private var cols: Int { columns >= 2 ? 3 : 2 }
    private var shown: [YDAggModeCard] { expanded ? cards : Array(cards.prefix(cols * 3)) }

    var body: some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                AggTodaySubhead(title: "模式探索", detail: "\(cards.count) 个电台 · 点开即听")
                    .padding(.top, 14)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: cols), spacing: 10) {
                    ForEach(shown) { c in
                        Button { open(c.list) } label: { AggModeCardView(card: c) }.buttonStyle(.plain)
                    }
                }
                if cards.count > cols * 3 {
                    Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                        HStack(spacing: 4) {
                            Text(expanded ? "收起" : "展开全部 \(cards.count) 个").font(.system(size: 12.5, weight: .semibold))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(.cyan).frame(maxWidth: .infinity).padding(.top, 10)
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityIdentifier("aggModeGrid")
        }
    }
}

private struct AggModeCardView: View {
    let card: YDAggModeCard

    private var tint: Color {
        if let hex = card.tint, let v = UInt32(hex, radix: 16) {
            return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
        }
        return PlatformBrand.color(card.platform).opacity(0.6)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            tint
            AsyncImage(url: card.list.coverURL) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .mask(LinearGradient(colors: [.black, .black.opacity(0.2)], startPoint: .topTrailing, endPoint: .bottomLeading))
            LinearGradient(colors: [.clear, tint.opacity(0.95)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).font(.system(size: 15, weight: .heavy)).lineLimit(1)
                if let d = card.desc, !d.isEmpty {
                    Text(d).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
            }
            .padding(10)
        }
        .overlay(alignment: .topLeading) {
            Circle().fill(PlatformBrand.color(card.platform)).frame(width: 8, height: 8)
                .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1)).padding(8)
        }
        .aspectRatio(1.55, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 各家榜单：每家挑热歌榜 + 一张别的榜，竖排露前 3 首。复用排行榜页的 AggChartRow。
struct AggFusionCharts: View {
    let open: (YDAggList) -> Void
    @ObservedObject private var explore = YDAggExplore.shared
    @ObservedObject private var core = YDAggCore.shared

    private var picked: [YDAggTopChart] {
        core.platforms.flatMap { p -> [YDAggTopChart] in
            let all = explore.charts[p] ?? []
            guard !all.isEmpty else { return [] }
            let hot = YDAggExploreRules.hotChartIndex(all.map(\.name)) ?? 0
            let other = all.indices.first { $0 != hot }
            return [all[hot]] + (other.map { [all[$0]] } ?? [])
        }
    }

    var body: some View {
        let charts = picked
        VStack(alignment: .leading, spacing: 0) {
            if !charts.isEmpty {
                AggTodaySubhead(title: "各家榜单", detail: "前 3 首速览").padding(.top, 12)
                ForEach(charts) { c in
                    Button { open(c.list) } label: {
                        AggChartRow(chart: c)
                            .overlay(alignment: .topLeading) {
                                Circle().fill(PlatformBrand.color(c.platform)).frame(width: 9, height: 9)
                                    .overlay(Circle().stroke(.black.opacity(0.35), lineWidth: 1)).padding(.top, 13).padding(.leading, 6)
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .task { await explore.loadCharts() }
        .accessibilityIdentifier("aggFusionCharts")
    }
}

/// 新歌热播：各家歌曲货架交错去重（跟融合日推不重复），一列歌行，带平台色点。复用 SongRow。
struct AggFusionSongs: View {
    @ObservedObject var player: SongPlayer
    let songs: [YDSong]
    let played: () -> Void
    @State private var expanded = false
    private let name = "新歌热播"

    var body: some View {
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    AggTodaySubhead(title: name, detail: "各家新歌 / 热播混排")
                    Button { play(0) } label: {
                        Label("播放", systemImage: "play.fill").font(.system(size: 12.5, weight: .bold))
                            .padding(.horizontal, 12).frame(height: 28)
                            .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.3))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 12)
                ForEach(Array(songs.prefix(expanded ? 40 : 8).enumerated()), id: \.element.id) { i, s in
                    Button { play(i) } label: { SongRow(song: s, playing: player.current?.id == s.id) }
                        .buttonStyle(.plain)
                        .songRowMenu(s, player: player)
                }
                if songs.count > 8 {
                    Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                        Text(expanded ? "收起" : "再看 \(min(songs.count, 40) - 8) 首").font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.cyan).frame(maxWidth: .infinity).padding(.top, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .accessibilityIdentifier("aggFusionSongs")
        }
    }

    private func play(_ i: Int) {
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: name)
        played()
    }
}
