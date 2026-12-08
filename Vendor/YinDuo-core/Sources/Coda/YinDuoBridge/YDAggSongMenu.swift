// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: 长按播放钮菜单。只调上游现成件，不改上游原文件：
//   建歌单    NeteaseAPI.createPlaylist —— scope 到平台后上游五家各自分发
//             （网易云 /playlist/create · QQ AddPlaylist · 酷狗 v5/add_list · 汽水 luna/pc/me/playlist · 波点 service/playlist）
//   加歌      NeteaseAPI.playlistTracks(op: "add") —— 按歌单 ID 归属分发（同上游 NowPlayingAddToPlaylistColumn）
//   删歌单    NeteaseAPI.deletePlaylist（真账号测完清理用）
//   能力表    MusicServiceCatalog：.playlistCreation / .playlistTrackAddition（不支持的平台置灰写原因）
// 歌只能进它自己那家的歌单（上游同规矩）。别家有没有同一首，看换源探测 YDAggSource.table 匹配到的那首。
// 去歌手 / 专辑：Track 自带的 ArtistRef / AlbumRef；没有 ID（汽水等）就在该平台按名字搜。
import Foundation

/// 某平台能不能收下这首歌。
public enum YDSongMenuAvailability: Hashable, Sendable {
    /// 能加：用这首（本家 = 原歌；别家 = 探测到的同一首）。
    case ready(YDSong)
    /// 还在别家找同一首。
    case searching
    /// 置灰原因。
    case unavailable(String)

    public var song: YDSong? { if case .ready(let s) = self { return s }; return nil }
    public var reason: String? {
        switch self {
        case .ready: return nil
        case .searching: return "正在查这家有没有这首…"
        case .unavailable(let why): return why
        }
    }
}

@MainActor
public final class YDAggSongMenu: ObservableObject {
    public static let shared = YDAggSongMenu()
    private init() {}

    // MARK: 能力

    /// 已登录且开启的平台（按聚合顺序）。
    public var platforms: [String] { YDAggCore.shared.platforms }

    /// 这家能不能建歌单；nil = 能，否则是置灰原因。
    public func createBlocker(_ platform: String) -> String? {
        guard let p = MusicProvider(rawValue: platform) else { return "不认识的平台" }
        guard YDAggCore.shared.isLoggedIn(platform) else { return "\(p.name)还没登录" }
        guard p.supports(.playlistCreation) else { return "\(p.name)没有建歌单接口" }
        return nil
    }

    /// 这首歌能不能进这家的歌单。`probe: false` = 只读不发起探测（给 View body 用，避免渲染中改 @Published）。
    public func availability(_ song: YDSong, on platform: String, probe: Bool = true) -> YDSongMenuAvailability {
        guard let p = MusicProvider(rawValue: platform) else { return .unavailable("不认识的平台") }
        guard YDAggCore.shared.isLoggedIn(platform) else { return .unavailable("\(p.name)还没登录") }
        guard p.supports(.playlistTrackAddition) else { return .unavailable("\(p.name)不支持往歌单加歌") }
        if song.provider == platform { return .ready(song) }
        let source = YDAggSource.shared
        if let v = source.table[song.id]?[platform] {
            if let match = v.song { return .ready(match) }
            return .unavailable("\(p.name)没有这首")
        }
        if source.probing[song.id]?.contains(platform) == true { return .searching }
        if probe { _ = source.probe(song) }
        return .searching
    }

    /// 这家「我创建的歌单」（不含我喜欢、不含收藏的别人的歌单）。
    public func playlists(on platform: String) -> [YDAggMineList] {
        YDAggMine.shared.sections.first { $0.platform == platform }?.created ?? []
    }

    public func refreshPlaylists() async { await YDAggMine.shared.refresh(force: false) }

    // MARK: 写操作

    /// 把歌加进歌单。`song` 必须是该歌单那家的歌（用 availability 拿到的那首）。
    public func add(_ song: YDSong, to list: YDAggMineList) async throws {
        guard song.provider == list.platform else {
            throw YDPlatformError.unavailable("这首在\(YDAggCore.shared.name(song.provider))，加不进\(YDAggCore.shared.name(list.platform))的歌单")
        }
        try await add(song, toPlaylist: list.coreID)
        Task { await YDAggMine.shared.refresh(force: true) }
    }

    /// 在某家新建歌单，返回核心歌单 ID。
    public func createPlaylist(_ name: String, on platform: String) async throws -> Int {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw YDPlatformError.unavailable("歌单名不能为空") }
        if let why = createBlocker(platform) { throw YDPlatformError.unavailable(why) }
        guard let p = MusicProvider(rawValue: platform) else { throw YDPlatformError.unsupported }
        MusicAccountManager.shared.restoreInactiveSessions()
        guard let id = try await MusicProviderContext.scope(p, { try await NeteaseAPI.createPlaylist(name: name, isPrivate: false) })
        else { throw YDPlatformError.unavailable("\(p.name)没返回新歌单") }
        return id
    }

    /// 新建歌单并把歌放进去；歌不在这家就先拦下（不白建一个空歌单）。
    @discardableResult
    public func create(_ name: String, on platform: String, adding song: YDSong) async throws -> Int {
        guard song.provider == platform else {
            throw YDPlatformError.unavailable("这首在\(YDAggCore.shared.name(song.provider))，不能放进\(YDAggCore.shared.name(platform))的歌单")
        }
        let id = try await createPlaylist(name, on: platform)
        try await add(song, toPlaylist: id)
        await YDAggMine.shared.refresh(force: true)
        return id
    }

    /// 删自己建的歌单（真账号测试收尾用）。
    public func deletePlaylist(id: Int, on platform: String) async throws {
        guard let p = MusicProvider(rawValue: platform) else { throw YDPlatformError.unsupported }
        MusicAccountManager.shared.restoreInactiveSessions()
        try await MusicProviderContext.scope(p) { try await NeteaseAPI.deletePlaylist(id: id) }
        await YDAggMine.shared.refresh(force: true)
    }

    /// 删「我创建的」某个歌单（按列表条目）。
    public func deletePlaylist(_ list: YDAggMineList) async throws {
        guard list.kind == .created else { throw YDPlatformError.unavailable("只能删自己建的歌单") }
        try await deletePlaylist(id: list.coreID, on: list.platform)
    }

    /// 某家里叫这个名字的自建歌单（真账号测试清理用）。
    public func createdPlaylists(named name: String) -> [YDAggMineList] {
        YDAggMine.shared.sections.flatMap(\.created).filter { $0.name == name }
    }

    /// 列表条目版：歌单里有没有这首。
    public func playlist(_ list: YDAggMineList, contains song: YDSong) async throws -> Bool {
        try await playlist(list.coreID, on: list.platform, contains: song)
    }

    /// 歌单里有没有这首（验证用：读回平台的歌单详情）。
    public func playlist(_ id: Int, on platform: String, contains song: YDSong) async throws -> Bool {
        guard let p = MusicProvider(rawValue: platform), let track = track(for: song) else { return false }
        let detail = try await MusicProviderContext.scope(p) { try await NeteaseAPI.playlistDetail(id: id) }
        return detail.playlist.trackIds.contains { $0.id == track.id } || detail.playlist.tracks.contains { $0.id == track.id }
    }

    private func add(_ song: YDSong, toPlaylist id: Int) async throws {
        guard let p = MusicProvider(rawValue: song.provider) else { throw YDPlatformError.unsupported }
        guard let track = track(for: song) else { throw YDPlatformError.unavailable("这首歌还没登记，换一首试试") }
        MusicAccountManager.shared.restoreInactiveSessions()
        try await MusicProviderContext.scope(p) { try await NeteaseAPI.playlistTracks(op: "add", playlistID: id, trackIDs: [track.id]) }
    }

    /// 同 YDAggMine.track(for:)：汽水歌按上游目录登记一份，其余走 YDPlatforms.tracks。
    private func track(for song: YDSong) -> Track? {
        if let track = YDAggCore.shared.track(song) { return track }
        guard song.provider == "qishui", !song.trackID.isEmpty else { return nil }
        let item = ProviderSong(id: PlatformMusicAPI.identifier(provider: .qishui, kind: "song", value: song.trackID),
                                name: song.title, artists: song.artist, album: song.album, coverURL: song.coverURL,
                                duration: song.duration, source: .qishui, qishui: QishuiTrackReference(trackID: song.trackID))
        return try? PlatformMusicAPI.shared.register(item)
    }

    // MARK: 去歌手页 / 去专辑页

    /// 这首的歌手名（多位分开列）。
    public func artistNames(_ song: YDSong) -> [String] {
        let names = (track(for: song)?.artists ?? []).map(\.name).filter { !$0.isEmpty }
        return names.isEmpty ? YDAggSource.artists(song.artist) : names
    }

    /// 找到这位歌手在歌所在平台的条目；Track 带了 ID 直接用，没有就按名字搜（同平台优先，再聚合）。
    public func artist(_ name: String, of song: YDSong) async throws -> YDAggArtistItem {
        if let ref = track(for: song)?.artists.first(where: { $0.name == name }), ref.id != 0 {
            return YDAggArtistItem(provider: song.provider, artistID: ref.id, name: name, coverURL: nil)
        }
        let exact = { (list: [YDAggArtistItem]) in
            list.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        }
        if song.provider != "qishui" || YDAggCore.shared.isLoggedIn("qishui"),
           let list = try? await YDAggArtist.shared.searchArtists(name, on: song.provider, limit: 10), let hit = exact(list) ?? list.first {
            return hit
        }
        let merged = try await YDAggArtist.shared.searchArtistsMerged(name, limit: 10)
        guard let hit = exact(merged) ?? merged.first else { throw YDPlatformError.unavailable("没找到歌手「\(name)」") }
        return hit
    }

    /// 这首的专辑：Track 带了专辑 ID 直接用，没有就在该平台搜「专辑名 歌手」按名字对上。
    public func album(of song: YDSong) async throws -> YDAggAlbumItem {
        let ref = track(for: song)?.album
        let name = (ref?.name).flatMap { $0.isEmpty ? nil : $0 } ?? song.album
        guard !name.isEmpty else { throw YDPlatformError.unavailable("这首没有专辑信息") }
        if let ref, ref.id != 0 {
            return YDAggAlbumItem(id: ref.id, provider: song.provider, name: name,
                                  coverURL: YDAggArtist.url(ref.picUrl) ?? song.coverURL, year: "", size: 0)
        }
        guard let p = MusicProvider(rawValue: song.provider), p.supports(.searchAlbums) else {
            throw YDPlatformError.unavailable("\(YDAggCore.shared.name(song.provider))不能按名字找专辑")
        }
        let first = YDAggSource.artists(song.artist).first ?? ""
        let found = try await AggregateSearch.request(p, "\(name) \(first)", .albums, 10, 0).albums ?? []
        guard let a = found.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) ?? found.first
        else { throw YDPlatformError.unavailable("没找到专辑「\(name)」") }
        return YDAggAlbumItem(id: a.id, provider: song.provider, name: a.name, coverURL: YDAggArtist.url(a.picUrl) ?? song.coverURL,
                              year: "", size: a.size)
    }
}
