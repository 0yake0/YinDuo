import Combine
import Foundation

// 音多「多平台聚合」② 我的页门面。
// 只包上游现成件，不改上游原文件：
// - 每家歌单 / 我喜欢：AggregateMode.playlists(of:) / likedIDs(of:)（基础平台的库在 AccountStore）
// - 收藏专辑 / 关注歌手：AggregateCollections（跨平台合并）
// - 最近播放：LocalPlaybackHistory（本机，不分平台）；本机还没记录时先拿各家云端记录按时间合并兜底
// 平台顺序 / 开关一律走 YDAggCore，这里不另存。

/// 「我的」页里一条可点开播放的列表：我喜欢 / 自建歌单 / 收藏歌单 / 收藏专辑 / 关注歌手。
public struct YDAggMineList: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case liked, created, collected, album, artist }
    /// "<平台>:<种类>:<核心 id>"，全局唯一。
    public let id: String
    /// 领头的平台（收藏专辑 / 歌手合并后显示的那一家）。
    public let platform: String
    public let kind: Kind
    public let name: String
    public let subtitle: String
    public let coverURL: URL?
    public let trackCount: Int
    /// 收藏专辑 / 歌手：收藏在哪几家（按平台顺序）；歌单只有自己一家。
    public let platforms: [String]
    let coreID: Int
}

/// 一个平台分区：色点 + 昵称，里面「我喜欢的音乐」+ 创建的歌单 + 收藏的歌单。
public struct YDAggMineSection: Identifiable, Hashable, Sendable {
    public var id: String { platform }
    public let platform: String
    public let nickname: String
    public let liked: YDAggMineList?
    public let likedCount: Int
    public let created: [YDAggMineList]
    public let collected: [YDAggMineList]
    public let loading: Bool
    public let error: String?
}

@MainActor
public final class YDAggMine: ObservableObject {
    public static let shared = YDAggMine()

    /// 已登录且开启的平台，按 YDAggCore 顺序，一家一个分区。
    @Published public private(set) var sections: [YDAggMineSection] = []
    /// 最近播放（新的在前，不分平台）。
    @Published public private(set) var recent: [YDSong] = []
    /// true = 本机播放记录（LocalPlaybackHistory）；false = 本机还没记录，暂用各家云端记录兜底。
    @Published public private(set) var recentIsLocal = true
    /// 收藏的专辑 / 关注的歌手（多家合并去重）。
    @Published public private(set) var albums: [YDAggMineList] = []
    @Published public private(set) var artists: [YDAggMineList] = []
    @Published public private(set) var collectionsLoading = false
    @Published public private(set) var isRefreshing = false

    private var mode: AggregateMode { .shared }
    private var account: AccountStore { .shared }
    /// 没进核心账号表的平台（老版汽水扫码只登在 YDQishui）：直接按平台拉歌单兜底。
    private var extraPlaylists: [String: [PlaylistSummary]] = [:]
    private var extraErrors: [String: String] = [:]
    private var extraLoading: Set<String> = []
    private var cloudRecent: [YDSong] = []
    private var refreshTask: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []

    private init() {
        let changes: [AnyPublisher<Void, Never>] = [
            mode.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            account.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            AggregateCollections.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            LocalPlaybackHistory.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
            YDAggCore.shared.objectWillChange.map { _ in }.eraseToAnyPublisher(),
        ]
        // objectWillChange 在改动前发；稍等一拍再重算，顺便把一串连发并成一次。
        Publishers.MergeMany(changes)
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] in self?.rebuild() }
            .store(in: &bag)
        rebuild()
    }

    // MARK: 刷新

    /// 进页面调一次；下拉 / 点重试传 force。上游各家都有 5 分钟节流门，频繁调不会重复打接口。
    public func refresh(force: Bool = false) async {
        if let refreshTask { return await refreshTask.value }
        let task = Task { await load(force: force) }
        refreshTask = task
        isRefreshing = true
        await task.value
        refreshTask = nil
        isRefreshing = false
        rebuild()
    }

    private func load(force: Bool) async {
        async let history: Void = LocalPlaybackHistory.shared.load()
        // 音多不走上游主窗口启动流程，AccountStore 从没 bootstrap 过：补上这一步，
        // 基础平台的资料 / 歌单才会加载，AggregateMode 的其余平台也在其中一并刷新。
        if !account.isBootstrapped { await account.bootstrap() } else { await account.refreshLibrary(force: force) }
        rebuild()
        async let extras: Void = loadExtras(force: force)
        collectionsLoading = true
        await AggregateCollections.shared.refresh(force: force)
        collectionsLoading = false
        await extras
        await history
        if LocalPlaybackHistory.shared.records.isEmpty { await loadCloudRecent() }
    }

    private func loadExtras(force: Bool) async {
        let missing = YDAggCore.shared.platforms.filter { p in
            MusicProvider(rawValue: p).map { mode.userID(of: $0) == nil } ?? false
        }
        for p in extraPlaylists.keys where !missing.contains(p) { extraPlaylists[p] = nil }
        await withTaskGroup(of: Void.self) { group in
            for p in missing where force || extraPlaylists[p] == nil {
                group.addTask { await self.loadExtra(p) }
            }
        }
    }

    private func loadExtra(_ p: String) async {
        guard let provider = MusicProvider(rawValue: p) else { return }
        extraLoading.insert(p); rebuild()
        defer { extraLoading.remove(p); rebuild() }
        do {
            extraPlaylists[p] = try await MusicProviderContext.scope(provider) { try await PlatformMusicAPI.shared.userPlaylists() }
            extraErrors[p] = nil
        } catch is CancellationError {
        } catch { extraErrors[p] = error.localizedDescription }
    }

    /// 本机还没播放记录时：各家云端「最近播放」按时间合并（不分平台），一首只留最近一次。
    private func loadCloudRecent() async {
        let providers = YDAggCore.shared.platforms.compactMap(MusicProvider.init(rawValue:))
        var records: [RecentSongPlayRecord] = []
        await withTaskGroup(of: [RecentSongPlayRecord].self) { group in
            for provider in providers {
                group.addTask { @MainActor in
                    (try? await MusicProviderContext.scope(provider) { try await NeteaseAPI.recentSongs(limit: 50) }) ?? []
                }
            }
            for await list in group { records += list }
        }
        var seen: Set<String> = []
        cloudRecent = records.sorted { $0.playedAt > $1.playedAt }
            .map { YDAggCore.shared.song($0.song) }
            .filter { seen.insert($0.id).inserted }
            .prefix(100).map { $0 }
        rebuild()
    }

    // MARK: 重算

    private func rebuild() {
        let core = YDAggCore.shared
        let next = core.platforms.compactMap(section)
        if next != sections { sections = next }

        let local = LocalPlaybackHistory.shared.records
        let songs = local.isEmpty ? cloudRecent : local.map { YDAggCore.shared.song($0.song) }
        if songs != recent { recent = songs }
        let isLocal = !local.isEmpty || cloudRecent.isEmpty
        if isLocal != recentIsLocal { recentIsLocal = isLocal }

        let collections = AggregateCollections.shared
        let a = collections.albums.map { item in
            Self.list(item.hits[0].provider, kind: .album, id: item.shown.id, name: item.shown.name,
                      subtitle: item.shown.artistName, cover: item.shown.picUrl, count: item.shown.size,
                      platforms: item.providers)
        }
        let r = collections.artists.map { item in
            Self.list(item.hits[0].provider, kind: .artist, id: item.shown.id, name: item.shown.name,
                      subtitle: item.shown.musicSize > 0 ? "\(item.shown.musicSize) 首" : "", cover: item.shown.picUrl,
                      count: item.shown.musicSize, platforms: item.providers)
        }
        if a != albums { albums = a }
        if r != artists { artists = r }
    }

    private func section(_ p: String) -> YDAggMineSection? {
        guard let provider = MusicProvider(rawValue: p) else { return nil }
        let inMode = mode.userID(of: provider) != nil
        let lists = inMode ? mode.playlists(of: provider) : extraPlaylists[p] ?? []
        let likedID = provider == account.provider && inMode
            ? account.likedSongsPlaylist?.id : lists.first(where: \.isLikedSongsList)?.id
        let liked = lists.first { $0.id == likedID }
        let rest = lists.filter { $0.id != likedID }
        let created = rest.filter { inMode ? mode.isCreated($0, on: provider) : !$0.subscribed }
        let collected = rest.filter { inMode ? !mode.isCreated($0, on: provider) : $0.subscribed }
        let ids = inMode ? mode.likedIDs(of: provider).count : 0
        let loading = inMode
            ? mode.loadingProviders.contains(provider) || (provider == account.provider && !account.isBootstrapped)
              || (isRefreshing && lists.isEmpty)
            : extraLoading.contains(p)
        let error = inMode ? (provider == account.provider ? nil : mode.libraries[provider]?.error) : extraErrors[p]
        return YDAggMineSection(
            platform: p, nickname: YDAggCore.shared.nickname(p) ?? provider.name,
            liked: liked.map { Self.playlist($0, provider, .liked, name: "我喜欢的音乐") },
            likedCount: max(ids, liked?.trackCount ?? 0),
            created: created.map { Self.playlist($0, provider, .created) },
            collected: collected.map { Self.playlist($0, provider, .collected) },
            loading: loading, error: error)
    }

    private static func playlist(_ s: PlaylistSummary, _ provider: MusicProvider, _ kind: YDAggMineList.Kind,
                                 name: String? = nil) -> YDAggMineList {
        let by = kind == .collected ? s.creator?.nickname ?? "" : ""
        return list(provider, kind: kind, id: s.id, name: name ?? s.name, subtitle: by, cover: s.coverURL,
                    count: s.trackCount, platforms: [provider])
    }

    private static func list(_ provider: MusicProvider, kind: YDAggMineList.Kind, id: Int, name: String, subtitle: String,
                             cover: String?, count: Int, platforms: [MusicProvider]) -> YDAggMineList {
        YDAggMineList(id: "\(provider.rawValue):\(kind.rawValue):\(id)", platform: provider.rawValue, kind: kind,
                      name: name, subtitle: subtitle, coverURL: cover.flatMap { $0.isEmpty ? nil : URL(string: $0) },
                      trackCount: count, platforms: platforms.map(\.rawValue), coreID: id)
    }

    // MARK: 点开 → 歌曲（全部经 YDAggCore.song 转成能直接播的 YDSong）

    public func songs(_ list: YDAggMineList) async throws -> [YDSong] {
        guard let provider = MusicProvider(rawValue: list.platform) else { return [] }
        let tracks: [Track] = try await MusicProviderContext.scope(provider) {
            switch list.kind {
            case .album: return try await NeteaseAPI.album(id: list.coreID).songs
            case .artist: return try await NeteaseAPI.artist(id: list.coreID).hotSongs
            case .liked where provider == .qq: return try await PlatformMusicAPI.shared.favorites()
            case .liked, .created, .collected: return try await Self.playlistTracks(list.coreID)
            }
        }
        var seen: Set<String> = []
        return YDAggCore.shared.songs(tracks).filter { seen.insert($0.id).inserted }
    }

    /// 同上游 PlayerService 的歌单解析：网易云详情只带第一页，剩下的按 trackIds 分批补齐。
    private static func playlistTracks(_ id: Int) async throws -> [Track] {
        let response = try await NeteaseAPI.playlistDetail(id: id)
        var tracks = response.playlist.tracks
        let remaining = Array(response.playlist.trackIds.map(\.id).dropFirst(tracks.count))
        for start in stride(from: 0, to: remaining.count, by: 500) {
            guard let more = try? await NeteaseAPI.songDetails(ids: Array(remaining[start..<min(start + 500, remaining.count)]))
            else { break }
            tracks += more.songs
        }
        return tracks
    }

    // MARK: 最近播放记录

    /// 记一首「在本机播过」的歌（进 LocalPlaybackHistory，同上游一首只留最近一次）。
    public func recordPlay(_ song: YDSong) {
        guard let track = track(for: song) else { return }
        LocalPlaybackHistory.shared.record(track)
    }

    public func clearRecent() {
        LocalPlaybackHistory.shared.clear()
        cloudRecent = []
        rebuild()
    }

    private func track(for song: YDSong) -> Track? {
        if let track = YDAggCore.shared.track(song) { return track }
        // 汽水歌走 YDQishui 规则（id = qishui:<trackID>），没登记在 YDPlatforms：按上游目录登记一份。
        guard song.provider == "qishui", !song.trackID.isEmpty else { return nil }
        let item = ProviderSong(id: PlatformMusicAPI.identifier(provider: .qishui, kind: "song", value: song.trackID),
                                name: song.title, artists: song.artist, album: song.album, coverURL: song.coverURL,
                                duration: song.duration, source: .qishui, qishui: QishuiTrackReference(trackID: song.trackID))
        return try? PlatformMusicAPI.shared.register(item)
    }
}

extension YDAggMine {
    /// 退出清痕迹：这家的歌单 / 专辑 / 歌手 / 云端最近播放丢掉；本地播放记录保留。
    func purgeTraces(_ p: String) {
        extraPlaylists[p] = nil; extraErrors[p] = nil
        albums.removeAll { $0.platform == p }
        artists.removeAll { $0.platform == p }
        cloudRecent.removeAll { $0.provider == p }
        rebuild()
    }
}
