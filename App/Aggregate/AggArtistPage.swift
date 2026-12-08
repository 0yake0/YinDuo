import CodaCore
import SwiftUI

// 歌手页（聚合⑤）。
// 顶部 Tab：聚合 + 各已登录平台（AggregateMode.order）。数据全走 YDAggArtist（上游现成歌手接口）。
// 平台 Tab：搜索框 / 我关注的（横排）/ 热门歌手网格（有筛选就出筛选条，QQ 无限滚动）。汽水、波点没有热门榜，只有关注 + 搜索。
// 聚合 Tab：关注五家合并去重（角标=在哪几家关注）；热门 = 网易云/QQ/酷狗三榜交错去重；搜索五家合并。
// 详情：大头像 + 名字 + 平台胶囊（PlatformPages 跨平台）+ 关注（同步到已登录各家，失败标红）+ 热门歌 / 专辑 / 相似歌手。
//
// 调试直达（截图用）：YD_AGG=artist 进本页；YD_AGG_TAB=qq 选 Tab；YD_AGG_ARTIST=周杰伦 自动搜并打开第一个；
// YD_AGG_PLAY=1 打开后自动播第一首。

struct AggArtistPage: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var bridge = YDAggArtist.shared

    /// "" = 聚合；否则平台 id。
    @State private var scope = ProcessInfo.processInfo.environment["YD_AGG_TAB"] ?? ""
    @State private var keyword = ""
    @State private var results: [YDAggArtistItem]?
    @State private var searchStatus = ""
    @State private var stack: [AggArtistRoute] = []
    @State private var debugDone = false
    /// 长按菜单「去歌手页 / 去专辑页」送来的路由。
    @ObservedObject private var songMenu = SongMenuCenter.shared

    var body: some View {
        VStack(spacing: 0) {
            if let top = stack.last {
                AggBackBar(title: top.title) { _ = stack.popLast() }
                ScrollView {
                    Group {
                        switch top {
                        case .artist(let item):
                            AggArtistDetailView(player: player, item: item, played: played, open: { stack.append($0) })
                                .id(item.id)
                        case .album(let album):
                            AggArtistAlbumView(player: player, album: album, played: played).id(album.id)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
            } else {
                tabs
                GlassField(text: $keyword, prompt: scope.isEmpty ? "搜歌手（全部平台）" : "在\(core.name(scope))搜歌手", onSubmit: search)
                    .padding(.horizontal, 16).padding(.bottom, 4)
                    .onChange(of: keyword) { _, v in if v.isEmpty { results = nil; searchStatus = "" } }
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let results {
                            searchBlock(results)
                        } else {
                            AggArtistHome(scope: scope, open: { stack.append(.artist($0)) })
                                .id(scope)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
            }
        }
        .animation(.snappy, value: stack.count)
        .task { await bridge.loadFollowed(core.platforms) }
        .task { await debugOpen() }
        .onAppear(perform: takeMenuRoute)
        .onChange(of: songMenu.pendingRoute) { _, _ in takeMenuRoute() }
        .onChange(of: core.platforms) { _, ps in
            if !scope.isEmpty, !ps.contains(scope) { scope = "" }
            Task { await bridge.loadFollowed(ps) }
        }
    }

    // MARK: Tab

    private var tabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 18) {
                tabButton("") {
                    Text("音多").font(.system(size: 14, weight: scope.isEmpty ? .bold : .medium))
                        .foregroundStyle(scope.isEmpty ? .white : .white.opacity(0.6))
                }
                ForEach(core.platforms, id: \.self) { p in
                    tabButton(p) { AggPlatformLabel(platform: p, selected: scope == p) }
                }
            }
            .padding(.horizontal, 20).frame(height: 34)
        }
        .scrollIndicators(.hidden)
    }

    private func tabButton<L: View>(_ id: String, @ViewBuilder label: () -> L) -> some View {
        Button {
            scope = id
            if !keyword.isEmpty { search() }
        } label: {
            label().padding(.vertical, 6)
                .overlay(alignment: .bottom) { if scope == id { Capsule().fill(.white).frame(height: 2).offset(y: 4) } }
        }
        .buttonStyle(.plain)
    }

    // MARK: 搜索

    private func search() {
        let k = keyword.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        let target = scope
        searchStatus = "搜索中…"
        Task {
            do {
                let found = target.isEmpty ? try await bridge.searchArtistsMerged(k) : try await bridge.searchArtists(k, on: target)
                guard target == scope else { return }
                results = found
                searchStatus = found.isEmpty ? "没搜到这位歌手" : ""
            } catch {
                searchStatus = "搜索失败：\(error.localizedDescription)"
            }
        }
    }

    @ViewBuilder private func searchBlock(_ items: [YDAggArtistItem]) -> some View {
        if !searchStatus.isEmpty { Text(searchStatus).font(.footnote).foregroundStyle(.white.opacity(0.6)).padding(.top, 10) }
        AggArtistGrid(items: items, showDots: scope.isEmpty, open: { stack.append(.artist($0)) })
            .padding(.top, 12)
    }

    private func takeMenuRoute() {
        guard let r = songMenu.pendingRoute else { return }
        songMenu.pendingRoute = nil
        if stack.last != r { stack.append(r) }
    }

    // MARK: 调试直达

    private func debugOpen() async {
        guard !debugDone, AggDebug.screen == "artist", let name = ProcessInfo.processInfo.environment["YD_AGG_ARTIST"], !name.isEmpty else { return }
        debugDone = true
        keyword = name
        let found = scope.isEmpty ? try? await bridge.searchArtistsMerged(name) : try? await bridge.searchArtists(name, on: scope)
        results = found
        if let first = found?.first(where: { $0.name == name }) ?? found?.first { stack = [.artist(first)] }
    }
}

enum AggArtistRoute: Equatable {
    case artist(YDAggArtistItem)
    case album(YDAggAlbumItem)

    var title: String {
        switch self {
        case .artist(let a): a.name
        case .album(let a): a.name
        }
    }
}

// MARK: - 首页（关注 + 热门）

private struct AggArtistHome: View {
    let scope: String
    let open: (YDAggArtistItem) -> Void
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var bridge = YDAggArtist.shared

    @State private var hot: [YDAggArtistItem] = []
    @State private var hotStatus = "加载中…"
    @State private var page = 1
    @State private var more = false
    @State private var loadingMore = false
    @State private var area: Int?
    @State private var sex: Int?

    private var isAggregate: Bool { scope.isEmpty }
    private var followed: [YDAggArtistItem] {
        isAggregate ? bridge.mergedFollowed(core.platforms) : bridge.followed[scope] ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            followedBlock
            hotBlock
        }
        .task { await reload() }
    }

    // MARK: 我关注的

    @ViewBuilder private var followedBlock: some View {
        SectionHeader(title: followed.isEmpty ? "我关注的" : "我关注的 · \(followed.count)")
        let errors = (isAggregate ? core.platforms : [scope]).compactMap { p in bridge.followErrors[p].map { (p, $0) } }
        if followed.isEmpty {
            Text(errors.isEmpty ? (bridge.followed.isEmpty ? "加载中…" : "还没关注歌手") : "关注列表没拉到")
                .font(.footnote).foregroundStyle(.white.opacity(0.6))
        } else {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(followed) { a in
                        Button { open(a) } label: { AggArtistBubble(item: a, size: 64, dots: isAggregate ? a.platforms : []) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
        ForEach(errors, id: \.0) { p, e in
            Text("\(core.name(p))：\(e)").font(.caption).foregroundStyle(.red.opacity(0.85)).lineLimit(1).padding(.top, 4)
        }
    }

    // MARK: 热门歌手

    @ViewBuilder private var hotBlock: some View {
        if !isAggregate && !bridge.hasHotList(scope) {
            SectionHeader(title: "热门歌手")
            Text("\(core.name(scope))没有热门歌手榜接口，在上面搜歌手，或看你关注的。")
                .font(.footnote).foregroundStyle(.white.opacity(0.6))
        } else {
            SectionHeader(title: isAggregate ? "热门歌手 · 网易云 / QQ / 酷狗" : "热门歌手")
            if !isAggregate { filterBar }
            if hot.isEmpty {
                Text(hotStatus).font(.footnote).foregroundStyle(.white.opacity(0.6))
            } else {
                if isAggregate, !hotStatus.isEmpty {
                    Text(hotStatus).font(.caption).foregroundStyle(.red.opacity(0.85)).padding(.bottom, 6)
                }
                AggArtistGrid(items: hot, showDots: isAggregate, open: open, onLast: loadMore)
                if loadingMore { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 10) }
            }
        }
    }

    @ViewBuilder private var filterBar: some View {
        let f = bridge.filters(scope)
        if !f.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !f.areas.isEmpty { chips(f.areas, selected: area ?? f.areas[0].id) { area = $0; Task { await reload() } } }
                if !f.sexes.isEmpty { chips(f.sexes, selected: sex ?? f.sexes[0].id) { sex = $0; Task { await reload() } } }
            }
            .padding(.bottom, 12)
        }
    }

    private func chips(_ options: [YDAggFilterOption], selected: Int, pick: @escaping (Int) -> Void) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(options) { o in
                    Button { pick(o.id) } label: {
                        Text(o.name).font(.system(size: 13, weight: o.id == selected ? .bold : .medium))
                            .foregroundStyle(o.id == selected ? .white : .white.opacity(0.65))
                            .padding(.horizontal, 13).frame(height: 30)
                            .background(Capsule().fill(.white.opacity(o.id == selected ? 0.22 : 0.07)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
        .zIndex(1)
    }

    private func reload() async {
        page = 1; more = false; hot = []
        hotStatus = "加载中…"
        if isAggregate {
            let r = await bridge.mergedHotArtists()
            hot = r.artists
            hotStatus = hot.isEmpty ? "热门歌手没拉到" : (r.failed.isEmpty ? "" : "没拉到：" + r.failed.map(core.name).joined(separator: "、"))
            return
        }
        guard bridge.hasHotList(scope) else { return }
        let target = scope, a = area, s = sex
        do {
            let r = try await bridge.hotArtists(target, area: a, sex: s, page: 1)
            guard target == scope, a == area, s == sex else { return }
            hot = r.artists; more = r.more
            hotStatus = hot.isEmpty ? "这个分类没有歌手" : ""
        } catch {
            hotStatus = "加载失败：\(error.localizedDescription)"
        }
    }

    private func loadMore() {
        guard more, !loadingMore, !isAggregate else { return }
        loadingMore = true
        let target = scope, a = area, s = sex, next = page + 1
        Task {
            defer { loadingMore = false }
            guard let r = try? await bridge.hotArtists(target, area: a, sex: s, page: next),
                  target == scope, a == area, s == sex else { more = false; return }
            let known = Set(hot.map(\.id))
            hot += r.artists.filter { !known.contains($0.id) }
            page = next; more = r.more && !r.artists.isEmpty
        }
    }
}

// MARK: - 网格 / 头像

struct AggArtistGrid: View {
    let items: [YDAggArtistItem]
    var showDots = false
    let open: (YDAggArtistItem) -> Void
    var onLast: (() -> Void)?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 12)], spacing: 16) {
            ForEach(items) { a in
                Button { open(a) } label: { AggArtistBubble(item: a, size: 72, dots: showDots ? a.platforms : []) }
                    .buttonStyle(.plain)
                    .onAppear { if a.id == items.last?.id { onLast?() } }
            }
        }
    }
}

struct AggArtistBubble: View {
    let item: YDAggArtistItem
    var size: CGFloat = 72
    /// 角标：在哪几家（聚合时显示）。
    var dots: [String] = []

    var body: some View {
        VStack(spacing: 6) {
            CoverThumb(url: item.coverURL, size: size, round: true)
                .overlay(alignment: .bottomTrailing) {
                    if !dots.isEmpty {
                        HStack(spacing: 2) {
                            ForEach(dots, id: \.self) { p in Circle().fill(PlatformBrand.color(p)).frame(width: 7, height: 7) }
                        }
                        .padding(.horizontal, 4).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.55)))
                    }
                }
            Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).frame(width: size + 10)
        }
    }
}

// MARK: - 歌手详情

struct AggArtistDetailView: View {
    @ObservedObject var player: SongPlayer
    let played: () -> Void
    let open: (AggArtistRoute) -> Void
    @ObservedObject private var core = YDAggCore.shared
    @ObservedObject private var bridge = YDAggArtist.shared

    @State private var item: YDAggArtistItem
    @State private var detail: YDAggArtistDetail?
    @State private var albums: [YDAggAlbumItem] = []
    @State private var similar: [YDAggArtistItem] = []
    @State private var status = "加载中…"
    @State private var platforms: [String] = []
    @State private var switching: String?
    @State private var following = false
    @State private var followResult: [String: String] = [:]   // platform → "" 成功 / 原因
    @State private var autoPlayed = false

    init(player: SongPlayer, item: YDAggArtistItem, played: @escaping () -> Void, open: @escaping (AggArtistRoute) -> Void) {
        self.player = player
        self.played = played
        self.open = open
        _item = State(initialValue: item)
    }

    private var songs: [YDSong] { detail?.songs ?? [] }

    /// 已登录且能关注歌手的平台。
    private var followPlatforms: [String] {
        core.platforms.filter(bridge.canFollow)
    }

    /// 在哪几家已关注（按 ID 或同名判断）。
    private var followedOn: [String] {
        followPlatforms.filter { p in
            if let id = item.artistID(on: p), bridge.isFollowed(id, on: p) { return true }
            return bridge.followed[p]?.contains { $0.name.caseInsensitiveCompare(item.name) == .orderedSame } ?? false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            platformCapsules
            songsBlock
            if !albums.isEmpty { albumsBlock }
            if !similar.isEmpty { similarBlock }
        }
        .task(id: item.id) { await load() }
        .task { platforms = await bridge.availablePlatforms(item) }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 16) {
            CoverThumb(url: detail?.artist.coverURL ?? item.coverURL, size: 112, round: true)
            VStack(alignment: .leading, spacing: 8) {
                Text(detail?.artist.name ?? item.name).font(.system(size: 24, weight: .heavy)).lineLimit(2)
                if let brief = detail?.brief, !brief.isEmpty {
                    Text(brief).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6)).lineLimit(2)
                }
                HStack(spacing: 8) {
                    Button { play(0) } label: {
                        Label("播放", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 14).frame(height: 36)
                            .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                    }
                    .buttonStyle(.plain).disabled(songs.isEmpty)
                    followButton
                }
            }
        }
        .padding(.vertical, 8)
    }

    private var followButton: some View {
        let on = !followedOn.isEmpty
        return Button { toggleFollow(!on) } label: {
            HStack(spacing: 5) {
                if following { ProgressView().controlSize(.mini) } else { Image(systemName: on ? "checkmark" : "plus") }
                Text(on ? "已关注" : "关注")
            }
            .font(.system(size: 14, weight: .bold))
            .padding(.horizontal, 14).frame(height: 36)
            .liquidGlass(Capsule(), interactive: true, tint: on ? .white.opacity(0.12) : .pink.opacity(0.35))
        }
        .buttonStyle(.plain).disabled(following || followPlatforms.isEmpty)
    }

    // MARK: 平台胶囊

    @ViewBuilder private var platformCapsules: some View {
        let shown = platforms.isEmpty ? [item.provider] : platforms
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(shown, id: \.self) { p in
                    Button { switchTo(p) } label: {
                        HStack(spacing: 5) {
                            if switching == p { ProgressView().controlSize(.mini) }
                            else { Circle().fill(PlatformBrand.color(p)).frame(width: 8, height: 8) }
                            Text(Platform(rawValue: p)?.name ?? p).font(.system(size: 13, weight: p == item.provider ? .bold : .medium))
                            if followedOn.contains(p) { Image(systemName: "heart.fill").font(.system(size: 9)).foregroundStyle(.pink) }
                        }
                        .foregroundStyle(p == item.provider ? .white : .white.opacity(0.65))
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Capsule().fill(.white.opacity(p == item.provider ? 0.22 : 0.07)))
                        .overlay(Capsule().stroke(followResult[p].map { $0.isEmpty ? Color.clear : Color.red } ?? .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
        .zIndex(1)
        let failed = followResult.filter { !$0.value.isEmpty }.sorted { core.rank($0.key) < core.rank($1.key) }
        ForEach(failed, id: \.key) { p, why in
            Text("\(core.name(p))关注失败：\(why)").font(.caption).foregroundStyle(.red).lineLimit(2).padding(.top, 4)
        }
    }

    // MARK: 热门歌

    @ViewBuilder private var songsBlock: some View {
        SectionHeader(title: songs.isEmpty ? "热门歌曲" : "热门歌曲 · \(songs.count)")
        if songs.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)) }
        ForEach(Array(songs.prefix(50).enumerated()), id: \.element.id) { i, s in
            Button { play(i) } label: { SongRow(song: s, index: i, playing: player.current?.id == s.id) }
                .buttonStyle(.plain)
                .songRowMenu(s, player: player)
        }
    }

    private var albumsBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "专辑 · \(albums.count)")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(albums) { a in
                        Button { open(.album(a)) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                CoverThumb(url: a.coverURL, size: 104)
                                Text(a.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).frame(width: 104, alignment: .leading)
                                Text([a.year, a.size > 0 ? "\(a.size) 首" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var similarBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "相似歌手")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(similar) { a in
                        Button { open(.artist(a)) } label: { AggArtistBubble(item: a, size: 64) }.buttonStyle(.plain)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: 动作

    private func load() async {
        detail = nil; albums = []; similar = []; status = "加载中…"
        let current = item
        do {
            let d = try await bridge.detail(current)
            guard current.id == item.id else { return }
            detail = d
            status = d.songs.isEmpty ? "这位歌手在\(core.name(current.provider))没有可播的歌" : ""
            if !autoPlayed, ProcessInfo.processInfo.environment["YD_AGG_PLAY"] == "1", !d.songs.isEmpty {
                autoPlayed = true
                play(0)
            }
        } catch {
            status = "加载失败：\(error.localizedDescription)"
        }
        async let a = try? bridge.albums(current)
        async let s = try? bridge.similar(current)
        let (albumList, similarList) = await (a, s)
        guard current.id == item.id else { return }
        albums = albumList ?? []
        similar = similarList ?? []
    }

    /// 点即播。音质优先的跨平台选源（bestSource）还没并进来，先用当前平台直接播：
    /// 非汽水的歌走 YDPlatforms.playableFile，官方拿不到会自动跨平台（PlaybackSourceResolver）。
    private func play(_ index: Int) {
        guard songs.indices.contains(index) else { return }
        player.playList(songs, start: index, name: detail?.artist.name ?? item.name)
        played()
    }

    private func switchTo(_ p: String) {
        guard p != item.provider, switching == nil else { return }
        switching = p
        Task {
            defer { switching = nil }
            do { item = try await bridge.version(item, on: p) }
            catch { status = error.localizedDescription }
        }
    }

    /// 关注：同步到所有已登录、能关注的平台；取关：已关注的几家 + 本页刚关注成功的几家。失败的平台胶囊描红 + 下方写原因。
    private func toggleFollow(_ follow: Bool) {
        let justFollowed = followResult.filter { $0.value.isEmpty }.map(\.key)
        let targets = follow
            ? followPlatforms.filter { !followedOn.contains($0) }
            : core.platforms.filter { followedOn.contains($0) || justFollowed.contains($0) }
        guard !targets.isEmpty else { return }
        following = true
        followResult = [:]
        let shown = detail?.artist ?? item
        Task {
            let failures = await bridge.setFollowedEverywhere(shown, follow: follow, on: targets)
            var result: [String: String] = [:]
            for p in targets { result[p] = failures[p] ?? "" }
            followResult = result
            following = false
        }
    }
}

// MARK: - 专辑（详情里点开）

struct AggArtistAlbumView: View {
    @ObservedObject var player: SongPlayer
    let album: YDAggAlbumItem
    let played: () -> Void
    @State private var songs: [YDSong] = []
    @State private var status = "加载中…"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                CoverThumb(url: album.coverURL, size: 104)
                VStack(alignment: .leading, spacing: 8) {
                    Text(album.name).font(.system(size: 20, weight: .heavy)).lineLimit(2)
                    HStack(spacing: 5) {
                        Circle().fill(PlatformBrand.color(album.provider)).frame(width: 7, height: 7)
                        Text([Platform(rawValue: album.provider)?.name ?? "", album.year].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                    }
                    Button { if !songs.isEmpty { player.playList(songs, start: 0, name: album.name); played() } } label: {
                        Label("播放", systemImage: "play.fill").font(.system(size: 14, weight: .bold))
                            .padding(.horizontal, 14).frame(height: 36)
                            .liquidGlass(Capsule(), interactive: true, tint: .cyan.opacity(0.4))
                    }
                    .buttonStyle(.plain).disabled(songs.isEmpty)
                }
            }
            .padding(.vertical, 8)
            SectionHeader(title: "曲目")
            if songs.isEmpty { Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)) }
            ForEach(Array(songs.enumerated()), id: \.element.id) { i, s in
                Button { player.playList(songs, start: i, name: album.name); played() } label: {
                    SongRow(song: s, index: i, playing: player.current?.id == s.id)
                }
                .buttonStyle(.plain)
                .songRowMenu(s, player: player)
            }
        }
        .task {
            do { songs = try await YDAggArtist.shared.albumSongs(album); status = songs.isEmpty ? "没有可播的歌" : "" }
            catch { status = "加载失败：\(error.localizedDescription)" }
        }
    }
}
