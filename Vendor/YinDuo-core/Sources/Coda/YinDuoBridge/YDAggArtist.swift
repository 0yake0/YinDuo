// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: 聚合⑤ 歌手页门面。只调上游现成件：
//   热门歌手  NeteaseAPI.topArtists（网易云 /toplist/artist；QQ → qqSingers；酷狗 → kugouSingers）
//   我关注的  NeteaseAPI.likedArtists（五家各自分发）+ CollectedItem.merge(artists:)（AggregateCollections 的合并去重）
//   搜歌手    AggregateSearch.request（单家）/ AggregateSearch（聚合）
//   歌手详情  NeteaseAPI.artist / artistAlbums / similarArtists / album；跨平台 PlatformPages
//   关注      NeteaseAPI.subscribeArtist（五家各自分发）
// 唯一额外的是「筛选 + 翻页」：上游热门榜写死了全部 / 第一页，这里用同一接口带上地区 / 性别 / 页码参数
// （网易云 /toplist/artist type、QQ GetSingerListIndex area/sex/cur_page、酷狗 /ocean/v6/singer/list sextype/type），
// 解析出来的歌手打开详情前用该平台的歌手搜索登记进核心目录（同一 mid / singerid 算出的是同一个 ID）。
import Foundation

/// 一位歌手。聚合列表里同一人在多家出现时合成一个，`hits` 记着每家的 ID（领头那家在前）。
public struct YDAggArtistItem: Identifiable, Hashable, Sendable {
    public let id: String                 // "<provider>:<artistID>"
    public let provider: String
    public let artistID: Int
    public let name: String
    public let coverURL: URL?
    /// 出现在哪几家（领头在前）。单平台列表就是 [provider]。
    public let platforms: [String]
    let hits: [String: Int]

    init(provider: String, artistID: Int, name: String, coverURL: URL?, hits: [String: Int]? = nil, platforms: [String]? = nil) {
        self.id = "\(provider):\(artistID)"
        self.provider = provider
        self.artistID = artistID
        self.name = name
        self.coverURL = coverURL
        self.platforms = platforms ?? [provider]
        self.hits = hits ?? [provider: artistID]
    }

    init(_ summary: ArtistSummary, _ provider: MusicProvider) {
        self.init(provider: provider.rawValue, artistID: summary.id, name: summary.name, coverURL: YDAggArtist.url(summary.picUrl))
    }

    init(_ collected: CollectedItem<ArtistSummary>) {
        let lead = collected.hits[0]
        var hits: [String: Int] = [:]
        for hit in collected.hits { hits[hit.provider.rawValue] = hit.item.id }
        self.init(provider: lead.provider.rawValue, artistID: lead.item.id, name: lead.item.name,
                  coverURL: YDAggArtist.url(lead.item.picUrl), hits: hits, platforms: collected.providers.map(\.rawValue))
    }

    /// 这位歌手在某家的 ID（聚合项才可能有多家）。
    public func artistID(on platform: String) -> Int? { hits[platform] }
}

public struct YDAggAlbumItem: Identifiable, Hashable, Sendable {
    public let id: Int
    public let provider: String
    public let name: String
    public let coverURL: URL?
    public let year: String
    public let size: Int
}

/// 热门榜筛选项（id 是各平台接口自己的取值）。
public struct YDAggFilterOption: Identifiable, Hashable, Sendable {
    public let id: Int
    public let name: String
}

public struct YDAggArtistFilters: Sendable {
    public let areas: [YDAggFilterOption]
    public let sexes: [YDAggFilterOption]
    public var isEmpty: Bool { areas.isEmpty && sexes.isEmpty }
}

/// 一页热门歌手。`more` 为 false 时到底了。
public struct YDAggArtistPage: Sendable {
    public let artists: [YDAggArtistItem]
    public let more: Bool
}

public struct YDAggArtistDetail: Sendable {
    public let artist: YDAggArtistItem
    public let brief: String
    public let songs: [YDSong]
}

@MainActor
public final class YDAggArtist: ObservableObject {
    public static let shared = YDAggArtist()

    /// 有热门歌手榜的平台（上游 MusicServiceFeature.topArtists）。汽水、波点没有。
    public static let hotPlatforms = ["netease", "qq", "kugou"]

    /// provider → 我关注的歌手（各家原样顺序）。
    @Published public private(set) var followed: [String: [YDAggArtistItem]] = [:]
    /// provider → 拉关注列表失败的原因。
    @Published public private(set) var followErrors: [String: String] = [:]

    private let aggregateSearch = AggregateSearch()
    private var followedRaw: [MusicProvider: [ArtistSummary]] = [:]

    private init() {}

    nonisolated static func url(_ raw: String?) -> URL? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
        return URL(string: s)
    }

    private static func provider(_ raw: String) throws -> MusicProvider {
        guard let p = MusicProvider(rawValue: raw) else { throw MusicProviderError.unsupported }
        return p
    }

    public func hasHotList(_ platform: String) -> Bool {
        MusicProvider(rawValue: platform)?.supports(.topArtists) ?? false
    }

    /// 能关注 / 取关歌手的平台（五家都有，按上游 .collectionArtists）。
    public func canFollow(_ platform: String) -> Bool {
        MusicProvider(rawValue: platform)?.supports(.collectionArtists) ?? false
    }

    public func hasSimilar(_ platform: String) -> Bool {
        MusicProvider(rawValue: platform)?.supports(.similarArtists) ?? false
    }

    /// 各家会话都要在（聚合同时用五家）。上游 AggregateCollections.refresh 也是先做这一步。
    private func prepareSessions() {
        MusicAccountManager.shared.restoreInactiveSessions()
    }

    // MARK: 热门歌手

    public func filters(_ platform: String) -> YDAggArtistFilters {
        switch platform {
        case "netease":
            return .init(areas: [.init(id: 1, name: "华语"), .init(id: 2, name: "欧美"), .init(id: 3, name: "韩国"), .init(id: 4, name: "日本")], sexes: [])
        case "qq":
            return .init(areas: [.init(id: -100, name: "全部"), .init(id: 200, name: "内地"), .init(id: 2, name: "港台"),
                                 .init(id: 5, name: "欧美"), .init(id: 3, name: "韩国"), .init(id: 4, name: "日本")],
                         sexes: [.init(id: -100, name: "全部"), .init(id: 0, name: "男"), .init(id: 1, name: "女"), .init(id: 2, name: "组合")])
        case "kugou":
            return .init(areas: [.init(id: 0, name: "全部"), .init(id: 1, name: "华语"), .init(id: 2, name: "欧美"),
                                 .init(id: 3, name: "日本"), .init(id: 4, name: "韩国")],
                         sexes: [.init(id: 0, name: "全部"), .init(id: 1, name: "男"), .init(id: 2, name: "女"), .init(id: 3, name: "组合")])
        default:
            return .init(areas: [], sexes: [])
        }
    }

    /// 某家热门歌手一页。`area`/`sex` 取 `filters(_:)` 里的 id，nil = 该平台默认（第一项）。
    /// 默认筛选的第一页直接用上游 `NeteaseAPI.topArtists`；换筛选 / 翻页才带参数调同一接口。
    public func hotArtists(_ platform: String, area: Int? = nil, sex: Int? = nil, page: Int = 1) async throws -> YDAggArtistPage {
        let p = try Self.provider(platform)
        guard p.supports(.topArtists) else { return .init(artists: [], more: false) }
        prepareSessions()
        let f = filters(platform)
        let area = area ?? f.areas.first?.id
        let sex = sex ?? f.sexes.first?.id
        let isDefault = area == f.areas.first?.id && sex == f.sexes.first?.id
        switch p {
        case .netease:
            // 网易云榜单固定 100 位，一次拿完，不翻页。
            guard page == 1 else { return .init(artists: [], more: false) }
            let list: [ArtistSummary]
            if isDefault {
                list = try await MusicProviderContext.scope(.netease) { try await NeteaseAPI.topArtists(limit: 100) }
            } else {
                let client = NeteaseClient.shared
                let data = try await client.eapi("/toplist/artist", ["type": area ?? 1, "limit": 100, "offset": 0, "total": true])
                list = try client.decoded(NeteaseAPI.ToplistArtistResponse.self, from: data).list.artists
            }
            return .init(artists: list.map { YDAggArtistItem($0, .netease) }, more: false)
        case .qq:
            if isDefault && page == 1 {
                let list = try await MusicProviderContext.scope(.qq) { try await PlatformMusicAPI.shared.qqSingers(limit: 80) }
                return .init(artists: list.map { YDAggArtistItem($0, .qq) }, more: true)
            }
            return try await qqSingerPage(area: area ?? -100, sex: sex ?? -100, page: page)
        case .kugou:
            // 酷狗热门分组最多 100 位，一次拿完。
            guard page == 1 else { return .init(artists: [], more: false) }
            if isDefault {
                let list = try await MusicProviderContext.scope(.kugou) { try await PlatformMusicAPI.shared.kugouSingers(limit: 100) }
                return .init(artists: list.map { YDAggArtistItem($0, .kugou) }, more: false)
            }
            return try await kugouSingerPage(type: area ?? 0, sex: sex ?? 0)
        default:
            return .init(artists: [], more: false)
        }
    }

    /// QQ 歌手库：与上游 `QQMusicAPI.singers` 同一个 SingerList.GetSingerListIndex，带地区 / 性别 / 页码（每页 80）。
    private func qqSingerPage(area: Int, sex: Int, page: Int) async throws -> YDAggArtistPage {
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "req_1": ["module": "music.musichallSinger.SingerList", "method": "GetSingerListIndex",
                      "param": ["area": area, "sex": sex, "genre": -100, "index": -100, "sin": (page - 1) * 80, "cur_page": page]],
        ]
        var request = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let block = json["req_1"] as? [String: Any], let body = block["data"] as? [String: Any] else {
            throw YDPlatformError.unavailable("QQ 歌手列表格式异常")
        }
        let rows = body["singerlist"] as? [[String: Any]] ?? []
        let total = (body["total"] as? NSNumber)?.intValue ?? 0
        let artists = rows.compactMap { row -> YDAggArtistItem? in
            guard let mid = row["singer_mid"] as? String, !mid.isEmpty, let name = row["singer_name"] as? String else { return nil }
            let pic = (row["singer_pic"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "https://y.gtimg.cn/music/photo_new/T001R300x300M000\(mid).jpg"
            return YDAggArtistItem(provider: "qq", artistID: PlatformMusicAPI.identifier(provider: .qq, kind: "artist", value: mid),
                                   name: name, coverURL: Self.url(pic.replacingOccurrences(of: ".webp", with: ".jpg")))
        }
        return .init(artists: artists, more: !rows.isEmpty && page * 80 < total)
    }

    /// 酷狗歌手库：与上游 `KugouMusicAPI.hotSingers` 同一个 /ocean/v6/singer/list，带 type（地区）/ sextype（性别）。
    private func kugouSingerPage(type: Int, sex: Int) async throws -> YDAggArtistPage {
        let response = try await KugouMusicAPI.shared.upstreamRequest(
            "/ocean/v6/singer/list",
            params: ["musician": "0", "sextype": "\(sex)", "showtype": "2", "type": "\(type)",
                     "hotsize": "100", "sort": "1", "filtrate": "0", "pagesize": "30", "page": "1"],
            anonymous: true)
        guard let data = response.json["data"] as? [String: Any], let groups = data["info"] as? [[String: Any]],
              let hot = groups.first?["singer"] as? [[String: Any]] else {
            throw YDPlatformError.unavailable("酷狗歌手列表格式异常")
        }
        func text(_ v: Any?) -> String {
            if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            return (v as? NSNumber)?.stringValue ?? ""
        }
        var seen = Set<String>()
        let artists = hot.compactMap { row -> YDAggArtistItem? in
            let id = text(row["singerid"]), name = text(row["singername"])
            guard Int(id) ?? 0 > 0, !name.isEmpty, seen.insert(id).inserted else { return nil }
            return YDAggArtistItem(provider: "kugou", artistID: PlatformMusicAPI.identifier(provider: .kugou, kind: "artist", value: id),
                                   name: name, coverURL: Self.url(text(row["imgurl"]).replacingOccurrences(of: "{size}", with: "400")))
        }
        return .init(artists: artists, more: false)
    }

    /// 聚合 Tab 热门：网易云 / QQ / 酷狗三榜（默认筛选第一页）按名次交错，同一人合并（上游 CollectedItem.merge）。
    public func mergedHotArtists() async -> (artists: [YDAggArtistItem], failed: [String]) {
        let order = AggregateMode.shared.order.filter { $0.supports(.topArtists) && AggregateMode.shared.isEnabled($0) }
        var results: [MusicProvider: [ArtistSummary]] = [:]
        var failed: [String] = []
        await withTaskGroup(of: (MusicProvider, [ArtistSummary]?).self) { group in
            for p in order {
                group.addTask { @MainActor in
                    let page = try? await self.hotArtists(p.rawValue)
                    // 合并要核心 ArtistSummary；默认第一页本就来自上游，这里取回原件。
                    return (p, page.map { $0.artists.map { Self.summary($0) } }?.compactMap { $0 })
                }
            }
            for await (p, list) in group {
                if let list { results[p] = list } else { failed.append(p.rawValue) }
            }
        }
        let sources = order.compactMap { p in results[p].map { (provider: p, items: $0) } }
        let merged = CollectedItem.merge(artists: sources).map(YDAggArtistItem.init)
        return (merged, failed)
    }

    private static func summary(_ item: YDAggArtistItem) -> ArtistSummary? {
        try? PlatformMusicAPI.decode(ArtistSummary.self, ["id": item.artistID, "name": item.name, "picUrl": item.coverURL?.absoluteString ?? ""])
    }

    // MARK: 我关注的

    /// 拉某家关注列表（上游 likedArtists 按平台分发）。
    public func loadFollowed(_ platform: String) async {
        guard let p = MusicProvider(rawValue: platform), p.supports(.collectionArtists) else { return }
        prepareSessions()
        do {
            let list = try await MusicProviderContext.scope(p) { try await NeteaseAPI.likedArtists() }
            followedRaw[p] = list
            followed[platform] = list.map { YDAggArtistItem($0, p) }
            followErrors[platform] = nil
        } catch is CancellationError {
        } catch {
            followErrors[platform] = error.localizedDescription
        }
    }

    public func loadFollowed(_ platforms: [String]) async {
        await withTaskGroup(of: Void.self) { group in
            for p in platforms { group.addTask { @MainActor in await self.loadFollowed(p) } }
        }
    }

    /// 聚合「我关注的」：各家已拉到的关注列表按 AggregateMode.order 合并去重（同名一人，platforms = 在哪几家关注）。
    public func mergedFollowed(_ platforms: [String]) -> [YDAggArtistItem] {
        let sources = AggregateMode.shared.order.filter { platforms.contains($0.rawValue) }
            .compactMap { p in followedRaw[p].map { (provider: p, items: $0) } }
        return CollectedItem.merge(artists: sources).map(YDAggArtistItem.init)
    }

    /// 某位歌手（任一家的 ID）是否在该平台已关注。
    public func isFollowed(_ artistID: Int, on platform: String) -> Bool {
        followed[platform]?.contains { $0.artistID == artistID } ?? false
    }

    // MARK: 搜歌手

    public func searchArtists(_ keyword: String, on platform: String, offset: Int = 0, limit: Int = 30) async throws -> [YDAggArtistItem] {
        let p = try Self.provider(platform)
        prepareSessions()
        let result = try await AggregateSearch.request(p, keyword, .artists, limit, offset)
        return (result.artists ?? []).map { YDAggArtistItem($0, p) }
    }

    /// 聚合搜歌手（上游 AggregateSearch：各家合并去重，offset 按合并后的条数算）。
    public func searchArtistsMerged(_ keyword: String, offset: Int = 0, limit: Int = 30) async throws -> [YDAggArtistItem] {
        prepareSessions()
        let result = try await aggregateSearch.search(keyword, .artists, limit, offset)
        return (result.artists ?? []).map { a in
            let hits = aggregateSearch.versions.artists[a.id] ?? []
            guard let lead = hits.first else { return YDAggArtistItem(a, MusicProvider(rawValue: Self.owner(a.id)) ?? .netease) }
            var ids: [String: Int] = [:]
            for h in hits { ids[h.provider.rawValue] = h.item.id }
            return YDAggArtistItem(provider: lead.provider.rawValue, artistID: a.id, name: a.name, coverURL: Self.url(a.picUrl),
                                   hits: ids, platforms: hits.map(\.provider.rawValue))
        }
    }

    private static func owner(_ id: Int) -> String {
        PlatformMusicAPI.shared.provider(ofID: id)?.rawValue ?? "netease"
    }

    // MARK: 详情

    /// 筛选 / 翻页拿到的 QQ、酷狗歌手还没进核心目录：用该平台歌手搜索登记（同 mid / singerid → 同 ID）。
    private func ensureRegistered(_ item: YDAggArtistItem) async throws -> Int {
        guard item.artistID < 0, PlatformMusicAPI.shared.provider(ofID: item.artistID) == nil else { return item.artistID }
        let p = try Self.provider(item.provider)
        let found = try await AggregateSearch.request(p, item.name, .artists, 20, 0).artists ?? []
        if found.contains(where: { $0.id == item.artistID }) { return item.artistID }
        if let same = found.first(where: { $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame }) { return same.id }
        throw YDPlatformError.unavailable("\(p.name)没找到这位歌手")
    }

    /// 热门歌 + 简介。歌已登记好，直接给 SongPlayer 播。
    public func detail(_ item: YDAggArtistItem) async throws -> YDAggArtistDetail {
        prepareSessions()
        let p = try Self.provider(item.provider)
        let id = try await ensureRegistered(item)
        let response = try await MusicProviderContext.scope(p) { try await NeteaseAPI.artist(id: id) }
        let a = response.artist
        let shown = YDAggArtistItem(provider: item.provider, artistID: id, name: a.name.isEmpty ? item.name : a.name,
                                    coverURL: Self.url(a.picUrl) ?? item.coverURL, hits: item.hits.merging([item.provider: id]) { _, n in n },
                                    platforms: item.platforms)
        if a.followed, !isFollowed(id, on: item.provider) {
            followed[item.provider, default: []].insert(shown, at: 0)
        }
        return .init(artist: shown, brief: a.briefDesc ?? "", songs: YDAggCore.shared.songs(response.hotSongs))
    }

    public func albums(_ item: YDAggArtistItem, limit: Int = 30) async throws -> [YDAggAlbumItem] {
        let p = try Self.provider(item.provider)
        guard p.supports(.artistAlbums) else { return [] }
        let id = try await ensureRegistered(item)
        let response = try await MusicProviderContext.scope(p) { try await NeteaseAPI.artistAlbums(id: id, limit: limit, offset: 0) }
        return response.hotAlbums.map {
            YDAggAlbumItem(id: $0.id, provider: item.provider, name: $0.name, coverURL: Self.url($0.picUrl),
                           year: $0.publishTime > 0 ? String(Calendar.current.component(.year, from: Date(timeIntervalSince1970: TimeInterval($0.publishTime) / 1000))) : "",
                           size: $0.size)
        }
    }

    public func albumSongs(_ album: YDAggAlbumItem) async throws -> [YDSong] {
        let p = try Self.provider(album.provider)
        let response = try await MusicProviderContext.scope(p) { try await NeteaseAPI.album(id: album.id) }
        return YDAggCore.shared.songs(response.songs)
    }

    /// 相似歌手（上游只有网易云、QQ 有）。
    public func similar(_ item: YDAggArtistItem) async throws -> [YDAggArtistItem] {
        let p = try Self.provider(item.provider)
        guard p.supports(.similarArtists) else { return [] }
        let id = try await ensureRegistered(item)
        let list = try await MusicProviderContext.scope(p) { try await NeteaseAPI.similarArtists(id: id) }
        return list.map { YDAggArtistItem($0, p) }
    }

    // MARK: 跨平台（上游 PlatformPages）

    private func page(_ item: YDAggArtistItem) -> PlatformPage? {
        guard let p = MusicProvider(rawValue: item.provider), let s = Self.summary(item) else { return nil }
        return .artist(s, id: item.artistID, provider: p)
    }

    /// 这位歌手可能在的平台（按用户顺序）。先返回全部候选，`prepare` 查完后 `isMissing` 才准。
    public func candidatePlatforms(_ item: YDAggArtistItem) -> [String] {
        guard let page = page(item) else { return [item.provider] }
        return PlatformPages.shared.providers(for: page).map(\.rawValue)
    }

    /// 预先在各家搜一遍；返回确认有这位歌手的平台。
    public func availablePlatforms(_ item: YDAggArtistItem) async -> [String] {
        guard let page = page(item) else { return [item.provider] }
        prepareSessions()
        // 各家并行搜（PlatformPages.prepare），之后 isMissing 就准了；网络失败的不算缺。
        await PlatformPages.shared.prepare(page)
        return PlatformPages.shared.providers(for: page).filter { p in
            item.hits[p.rawValue] != nil || !PlatformPages.shared.isMissing(page, on: p)
        }.map(\.rawValue)
    }

    /// 同一位歌手在另一家的那一页。
    public func version(_ item: YDAggArtistItem, on platform: String) async throws -> YDAggArtistItem {
        if platform == item.provider { return item }
        if let id = item.hits[platform] {
            return YDAggArtistItem(provider: platform, artistID: id, name: item.name, coverURL: item.coverURL, hits: item.hits, platforms: item.platforms)
        }
        guard let page = page(item) else { throw YDPlatformError.unsupported }
        let p = try Self.provider(platform)
        let id: Int
        do { id = try await PlatformPages.shared.version(of: page, on: p) }
        catch { throw YDPlatformError.unavailable("\(p.name)没有找到这位歌手") }
        var hits = item.hits
        hits[platform] = id
        return YDAggArtistItem(provider: platform, artistID: id, name: item.name, coverURL: item.coverURL, hits: hits, platforms: item.platforms)
    }

    // MARK: 关注

    /// 在一家关注 / 取关（上游 subscribeArtist 按 ID 所属平台分发）。
    public func setFollowed(_ item: YDAggArtistItem, follow: Bool) async throws {
        let p = try Self.provider(item.provider)
        guard p.supports(.collectionArtists) else { throw YDPlatformError.unsupported }
        prepareSessions()
        let id = try await ensureRegistered(item)
        try await MusicProviderContext.scope(p) { try await NeteaseAPI.subscribeArtist(id: id, subscribe: follow) }
        if follow {
            if !isFollowed(id, on: item.provider) {
                followed[item.provider, default: []].insert(YDAggArtistItem(provider: item.provider, artistID: id, name: item.name, coverURL: item.coverURL), at: 0)
            }
        } else {
            followed[item.provider]?.removeAll { $0.artistID == id }
        }
        followedRaw[p] = nil
        Task { await loadFollowed(item.provider) }
    }

    /// 关注同步到给定的各家（找不到这位歌手 / 接口失败都记进返回值，platform → 原因）。
    public func setFollowedEverywhere(_ item: YDAggArtistItem, follow: Bool, on platforms: [String]) async -> [String: String] {
        var failures: [String: String] = [:]
        for platform in platforms {
            do {
                let local = try await version(item, on: platform)
                try await setFollowed(local, follow: follow)
            } catch {
                failures[platform] = error.localizedDescription
            }
        }
        return failures
    }
}

extension YDAggArtist {
    /// 退出清痕迹：这家的关注歌手丢掉。
    func purgeTraces(_ p: String) {
        followed[p] = nil; followErrors[p] = nil
        if let m = MusicProvider(rawValue: p) { followedRaw[m] = nil }
    }
}
