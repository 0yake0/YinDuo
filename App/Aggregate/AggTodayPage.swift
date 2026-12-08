import CodaCore
import SwiftUI

// 今天页（聚合③）：顶部融合日推（各家每日推荐交错去重，一键播放），
// 下面按用户平台顺序每家一组横排：日推 / 私人雷达·场景 / 推荐歌单等货架 / 榜单。
// 未登录或关掉的平台不出现；某家没拉到只在那家显示「重试」，不拖累别家；下拉刷新全部。
// 数据全走 YinDuoBridge/YDAggToday.swift。

struct AggTodayPage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var today = YDAggToday.shared
    @ObservedObject private var styles = YDAggModeStyles.shared
    @AppStorage("panelTab") private var panelTab: PanelTab = .today
    @State private var detail: YDAggList?
    @Environment(\.panelColumns) private var columns
    /// "" = 聚合（今天）；否则平台 id。跟搜索页同一条 Tab。
    @State private var scope = ""

    var body: some View {
        VStack(spacing: 0) {
            if let detail {
                AggBackBar(title: detail.name) { self.detail = nil }
                ScrollView { AggTodayListDetail(player: player, list: detail, played: played).padding(.horizontal, 16).padding(.bottom, 12) }
            } else {
                AggScopeTabs(scope: scope) { scope = $0 }
                Group {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if core.platforms.isEmpty {
                                AggLoginHint { panelTab = .mine }
                            } else if scope.isEmpty {
                                // 聚合 Tab：融合日推 → 为你推荐歌单 → 模式探索 → 热歌合榜 + 新歌热播 → 底部小入口
                                PanelColumns {
                                    AggTodayFusion(player: player, songs: today.mergedDaily, blocks: today.blocks, played: played)
                                        .padding(.top, 2)
                                    if columns < 2 { listening }
                                } right: {
                                    if columns >= 2 { listening }
                                    AggFusionPlaylists(lists: today.fusionPlaylists, open: { detail = $0 })
                                }
                                AggModeGrid(cards: today.fusionModes(styles.qishui), open: { detail = $0 })
                                PanelColumns {
                                    AggHotCard(player: player, played: played).padding(.top, 26)
                                } right: {
                                    AggFusionCharts(open: { detail = $0 })
                                    AggFusionSongs(player: player, songs: today.fusionSongs, played: played)
                                }
                                offPlatforms
                                exploreEntries
                            } else if let block = today.blocks.first(where: { $0.platform == scope }) {
                                // 平台 Tab：只看这一家的日推 / 雷达 / 货架 / 榜单
                                AggTodayBlockView(player: player, block: block, open: { detail = $0 }, played: played)
                                    .id(block.platform)
                            }
                        }
                        .padding(.horizontal, 16).padding(.bottom, 16)
                    }
                    .refreshable { await today.load(force: true); await YDListeningModes.shared.load(force: true); await styles.load(force: true) }
                    .task {
                        await today.load(force: false)
                        await styles.load()
                    }
                }
            }
        }
        .animation(.snappy, value: detail)
        // 开着的歌单属于刚退出 / 关掉的平台：收起回列表
        .onChange(of: core.platforms) { _, ps in
            if let d = detail, !ps.contains(d.platform) { detail = nil }
            if !scope.isEmpty, !ps.contains(scope) { scope = "" }
        }
    }

    private var exploreEntries: some View {
        AggExploreEntries()   // 歌单广场 › / 排行榜 ›，点进去在面板内左推（AggExplorePage.swift）
            .id("exploreEntries")
    }

    private var listening: some View {
        AggListeningModeRow(player: player, played: played)   // 汽水听歌模式（没登录汽水自动隐藏）
            .fixedSize(horizontal: false, vertical: true)       // 两列时别被左列撑高（卡片会掉到中间）
            .id("listeningModes")
    }

    /// 没登录 / 已关闭的平台：一排灰色小标，点了去「我的」登录。
    @ViewBuilder private var offPlatforms: some View {
        let off = core.order.filter { !core.platforms.contains($0) }
        if !off.isEmpty {
            Button { panelTab = .mine } label: {
                HStack(spacing: 10) {
                    ForEach(off, id: \.self) { p in
                        HStack(spacing: 4) {
                            Circle().strokeBorder(PlatformBrand.color(p).opacity(0.7), lineWidth: 1.5).frame(width: 8, height: 8)
                            Text(core.name(p)).font(.system(size: 11.5, weight: .medium))
                        }
                    }
                    Text("未登录 ›").font(.system(size: 11.5))
                }
                .foregroundStyle(.white.opacity(0.4))
            }
            .buttonStyle(.plain).padding(.top, 24)
        }
    }
}

// MARK: - 融合日推大卡

private struct AggTodayFusion: View {
    @ObservedObject var player: SongPlayer
    let songs: [YDSong]
    let blocks: [YDAggTodayBlock]
    let played: () -> Void
    @Environment(\.panelColumns) private var columns
    private let name = "融合日推"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(name).font(.system(size: 24, weight: .heavy))
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 10) {
                        ForEach(blocks) { b in
                            HStack(spacing: 3) {
                                Circle().fill(PlatformBrand.color(b.platform)).frame(width: 7, height: 7)
                                Text("\(Platform(rawValue: b.platform)?.name ?? b.name) \(b.daily.count)")
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                            }
                            .opacity(b.daily.isEmpty ? 0.35 : 1)
                        }
                    }
                    .padding(.top, 2)
                }
                Spacer()
                Button { play(0) } label: {
                    Image(systemName: playing ? "waveform" : "play.fill")
                        .font(.system(size: 24, weight: .bold))
                        .frame(width: 62, height: 62)
                        .liquidGlass(Circle(), interactive: true, tint: .cyan.opacity(0.45))
                }
                .buttonStyle(.plain).disabled(songs.isEmpty)
            }
            if !songs.isEmpty {
                Divider().overlay(.white.opacity(0.12))
                Text("前几首").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                VStack(spacing: 8) {
                    ForEach(Array(songs.prefix(columns >= 2 ? 6 : 4).enumerated()), id: \.element.id) { i, s in
                        Button { play(i) } label: {
                            HStack(spacing: 10) {
                                CoverThumb(url: s.coverURL, size: 30)
                                Text(s.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                    .foregroundStyle(player.current?.id == s.id ? .cyan : .white)
                                Text(s.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                                Spacer(minLength: 6)
                                Circle().fill(PlatformBrand.color(s.provider)).frame(width: 6, height: 6)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if blocks.contains(where: \.isLoading) {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在拉各家日推…").font(.system(size: 13)) }
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(alignment: .topTrailing) { collage }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .liquidGlass(RoundedRectangle(cornerRadius: 26, style: .continuous), interactive: true, tint: .teal.opacity(0.18))
    }

    /// 各家日推前几首的封面斜铺在卡片右上，淡出到左下（不抢字）。
    private var collage: some View {
        let covers = Array(songs.prefix(8).compactMap(\.coverURL))
        return HStack(spacing: 6) {
            ForEach(Array(covers.enumerated()), id: \.offset) { _, u in CoverThumb(url: u, size: 64, cornerRadius: 12) }
        }
        .rotationEffect(.degrees(-12))
        .offset(x: 40, y: -18)
        .opacity(0.32)
        .mask(LinearGradient(colors: [.black, .clear], startPoint: .topTrailing, endPoint: .bottomLeading))
        .allowsHitTesting(false)
    }

    private var playing: Bool { player.sourceName == name && player.hasQueue }

    private var subtitle: String {
        let lit = blocks.filter { !$0.daily.isEmpty }.count
        return songs.isEmpty ? "各家每日推荐交错合并" : "\(lit) 家每日推荐交错合并 · 去重后 \(songs.count) 首"
    }

    private func play(_ i: Int) {
        guard songs.indices.contains(i) else { return }
        player.playList(songs, start: i, name: name)
        played()
    }
}

// MARK: - 单个平台分组

private struct AggTodayBlockView: View {
    @ObservedObject var player: SongPlayer
    let block: YDAggTodayBlock
    let open: (YDAggList) -> Void
    let played: () -> Void
    @State private var retrying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head.padding(.top, 22).padding(.bottom, 2)
            if let error = block.error { failure(error) }
            if block.isEmpty, block.isLoading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("加载中…").font(.system(size: 13)) }
                    .foregroundStyle(.white.opacity(0.6)).padding(.vertical, 12)
            }
            if !block.daily.isEmpty { dailyRow }
            if !block.radars.isEmpty || !block.scenes.isEmpty { radarRow }
            ForEach(block.shelves) { shelf in
                AggTodaySubhead(title: shelf.title)
                if shelf.lists.isEmpty { songCards(shelf.songs, name: "\(block.name) · \(shelf.title)") }
                else { listCards(shelf.lists) }
            }
            if !block.charts.isEmpty {
                AggTodaySubhead(title: "榜单")
                listCards(block.charts)
            }
        }
    }

    private var head: some View {
        HStack(spacing: 8) {
            Circle().fill(PlatformBrand.color(block.platform)).frame(width: 10, height: 10)
            Text(block.name).font(.system(size: 19, weight: .heavy))
            if let nick = block.nickname, nick != block.name {
                Text(nick).font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            }
            Spacer()
            if block.isLoading { ProgressView().controlSize(.small) }
        }
    }

    private func failure(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(error).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(3)
            Spacer(minLength: 6)
            Button {
                retrying = true
                Task { await YDAggToday.shared.retry(block.platform); retrying = false }
            } label: {
                Text(retrying ? "重试中…" : "重试").font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 14).frame(height: 30)
                    .liquidGlass(Capsule(), interactive: true, tint: .orange.opacity(0.35))
            }
            .buttonStyle(.plain).disabled(retrying)
        }
        .padding(12)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.top, 8)
    }

    /// 日推：第一张是「播放全部」卡，后面每首一张。
    private var dailyRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            AggTodaySubhead(title: block.dailyTitle, detail: "\(block.daily.count) 首")
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    Button { playDaily(0) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack(alignment: .bottomLeading) {
                                LinearGradient(colors: [PlatformBrand.color(block.platform).opacity(0.85), .black.opacity(0.55)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                                VStack(alignment: .leading, spacing: 2) {
                                    Image(systemName: "play.fill").font(.system(size: 22, weight: .bold))
                                    Text(block.dailyTitle).font(.system(size: 14, weight: .heavy)).lineLimit(1)
                                }
                                .padding(10)
                            }
                            .frame(width: 104, height: 104)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            Text(block.dailyFeed == nil ? "播放全部" : "连续推荐").font(.system(size: 12.5, weight: .medium))
                        }
                    }
                    .buttonStyle(.plain)
                    ForEach(Array(block.daily.prefix(20).enumerated()), id: \.element.id) { i, s in
                        Button { playDaily(i) } label: { AggTodaySongCard(song: s, playing: player.current?.id == s.id) }
                            .buttonStyle(.plain)
                            .songRowMenu(s, player: player)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func playDaily(_ i: Int) {
        // 汽水「连续推荐」卡走无限推荐流（播完自动续）；点某一首则只放这一批。
        if i == 0, let feed = block.dailyFeed { player.playFeed(feed) }
        else { player.playList(block.daily, start: i, name: "\(block.name) · \(block.dailyTitle)") }
        played()
    }

    /// 私人雷达（网易云）/ 听歌场景（汽水）。
    private var radarRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            AggTodaySubhead(title: block.radars.isEmpty ? "听歌场景" : "私人雷达")
            if !block.radars.isEmpty { listCards(block.radars) }
            if !block.scenes.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(block.scenes) { s in
                            Button { player.playFeed(s); played() } label: {
                                HStack(spacing: 6) {
                                    if player.sourceName == s.title { Image(systemName: "waveform").font(.caption) }
                                    Text(s.title).font(.system(size: 14, weight: .semibold))
                                }
                                .padding(.horizontal, 16).frame(height: 38)
                                .liquidGlass(Capsule(), interactive: true, tint: player.sourceName == s.title ? .cyan.opacity(0.35) : nil)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .padding(.top, block.radars.isEmpty ? 0 : 10)
            }
        }
    }

    private func listCards(_ lists: [YDAggList]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(lists) { l in
                    Button { open(l) } label: { AggTodayListCard(list: l) }.buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func songCards(_ songs: [YDSong], name: String) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                    Button { player.playList(songs, start: i, name: name); played() } label: {
                        AggTodaySongCard(song: s, playing: player.current?.id == s.id)
                    }
                    .buttonStyle(.plain)
                    .songRowMenu(s, player: player)
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - 小件

struct AggTodaySubhead: View {
    let title: String
    var detail: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.system(size: 15, weight: .bold))
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.45)) }
            Spacer()
        }
        .padding(.top, 14).padding(.bottom, 8)
    }
}

private struct AggTodaySongCard: View {
    let song: YDSong
    var playing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CoverThumb(url: song.coverURL, size: 104)
                .overlay(alignment: .bottomTrailing) {
                    if playing {
                        Image(systemName: "waveform").font(.system(size: 13, weight: .bold)).foregroundStyle(.cyan)
                            .padding(6).background(.black.opacity(0.45), in: Circle()).padding(6)
                    }
                }
            Text(song.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                .foregroundStyle(playing ? .cyan : .white)
            Text(song.artist).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
        }
        .frame(width: 104, alignment: .leading)
    }
}

private struct AggTodayListCard: View {
    let list: YDAggList
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CoverThumb(url: list.coverURL, size: 104)
                .overlay(alignment: .topLeading) {
                    if list.kind != .playlist {
                        Text(list.kind == .chart ? "榜" : "雷达").font(.system(size: 9.5, weight: .heavy))
                            .foregroundStyle(.black.opacity(0.8))
                            .padding(.horizontal, 6).padding(.vertical, 2.5)
                            .background(PlatformBrand.color(list.platform).opacity(0.92), in: Capsule()).padding(6)
                    }
                }
            Text(list.name).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
            if let caption = list.caption, !caption.isEmpty {
                Text(caption).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            }
        }
        .frame(width: 104, alignment: .leading)
    }
}

/// 点开歌单 / 雷达 / 榜单：整张歌单的歌，播放全部或从某首开始。歌单广场 / 排行榜也复用它（AggExplorePage.swift）。
struct AggTodayListDetail: View {
    @ObservedObject var player: SongPlayer
    let list: YDAggList
    let played: () -> Void
    @State private var songs: [YDSong] = []
    @State private var status = "加载中…"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverThumb(url: list.coverURL, size: 100)
                VStack(alignment: .leading, spacing: 8) {
                    Text(list.name).font(.system(size: 20, weight: .heavy)).lineLimit(2)
                    HStack(spacing: 6) {
                        AggPlatformLabel(platform: list.platform)
                        if !songs.isEmpty { Text("· \(songs.count) 首").font(.caption).foregroundStyle(.white.opacity(0.6)) }
                    }
                    Button { player.playList(songs, start: 0, name: list.name); played() } label: {
                        Label("全部播放", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 16).frame(height: 38)
                            .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                    }
                    .buttonStyle(.plain).disabled(songs.isEmpty)
                }
            }
            .padding(.vertical, 8)
            if songs.isEmpty {
                HStack(spacing: 10) {
                    Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6))
                    if status.hasPrefix("加载失败") { Button("重试") { Task { await load() } }.font(.footnote.bold()) }
                }
                .padding(.top, 12)
            }
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                Button { player.playList(songs, start: i, name: list.name); played() } label: {
                    SongRow(song: s, index: i, playing: player.current?.id == s.id)
                }
                .buttonStyle(.plain)
                .songRowMenu(s, player: player)
            }
        }
        .task { await load() }
    }

    private func load() async {
        status = "加载中…"
        do { songs = try await YDAggToday.shared.songs(of: list); status = songs.isEmpty ? "这个歌单是空的" : "" }
        catch { status = "加载失败：\(error.localizedDescription)" }
    }
}
