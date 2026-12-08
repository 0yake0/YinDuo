import Combine
import Foundation

// 音多「多平台聚合」① 搜索门面。
// 只包上游现成件：AggregateSearch（多家合并去重）、SearchKeywords（热搜 / 联想）、
// NeteaseAPI.toplists / toplistPreviewTracks（各家榜单，按 id 自动路由到所属平台）。不改上游原文件。
// 出来的歌一律经 YDAggCore.song 转成 YDSong（登记进 YDPlatforms.tracks），App 直接能播。

/// 搜索范围：聚合（所有已登录且开启的平台）或只搜一家。
public enum YDAggScope: Hashable, Sendable {
    case all
    case platform(String)
}

/// 搜索结果 / 榜单里的一首歌：显示版本 + 哪几家有 + 已知最高音质。
public struct YDAggSong: Identifiable, Hashable, Sendable {
    public let song: YDSong
    /// 有这首歌的平台（显示版本在前）。单平台 Tab 只有一家。
    public var platforms: [String]
    /// 搜索接口自带的最高音质（网易云 maxbr / 酷狗各档 hash）；QQ / 汽水 / 波点搜索接口不带，为 nil。
    public var quality: YDAggQuality?
    public var id: String { song.id }
}

public struct YDAggQuality: Hashable, Sendable {
    /// 上游 AudioQuality 档位序号（standard=0 … hires=4），用来比高低。
    public let rank: Int
    /// 「Hi-Res」「无损」「极高」
    public let title: String
    /// 哪家给的这一档。
    public let platform: String
    /// 无损及以上（金色小标）。
    public var isLossless: Bool { rank >= 3 }
}

/// 热搜 / 联想词：聚合 Tab 下同一个词可能来自好几家。
public struct YDAggWord: Identifiable, Hashable, Sendable {
    public let text: String
    public var platforms: [String]
    public var id: String { text }
}

public struct YDAggChart: Identifiable, Hashable, Sendable {
    public let id: Int
    public let platform: String
    public let name: String
    public let coverURL: URL?
    public let updateFrequency: String?
}

public struct YDAggSearchPage: Sendable {
    public let songs: [YDAggSong]
    public let hasMore: Bool
    /// 这一页没拿到结果的平台（聚合时某家失败 / 超时）。
    public let failed: [String]
}

@MainActor
public final class YDAggSearch: ObservableObject {
    public static let shared = YDAggSearch()

    /// 聚合结果里每首歌（YDSong.id）→ 有它的平台。慢的平台晚到时会补色点，页面订阅这个刷新。
    @Published public private(set) var mergedPlatforms: [String: [String]] = [:]
    /// 聚合搜索里失败 / 超时的平台。
    @Published public private(set) var failedPlatforms: [String] = []

    private let aggregate: AggregateSearch
    private var bag: Set<AnyCancellable> = []
    /// 聚合搜索 Track.id → YDSong.id（Versions 按 Track.id 记）。
    private var songIDs: [Int: String] = [:]
    private var restored = false

    private init() {
        aggregate = AggregateSearch(providers: { YDAggCore.shared.platforms.compactMap(MusicProvider.init(rawValue:)) })
        aggregate.$versions.sink { [weak self] v in Task { @MainActor in self?.publish(v.songs) } }.store(in: &bag)
        aggregate.$failedProviders.sink { [weak self] f in
            Task { @MainActor in self?.failedPlatforms = YDAggSearch.sorted(f.map(\.rawValue)) }
        }.store(in: &bag)
    }

    /// 聚合要用到每家的会话（上游 AggregateMode.refresh 同样先做这一步）。
    private func prepare() {
        guard !restored else { return }
        restored = true
        MusicAccountManager.shared.restoreInactiveSessions()
    }

    private static func sorted(_ ids: [String]) -> [String] { ids.sorted { YDAggCore.shared.rank($0) < YDAggCore.shared.rank($1) } }

    // MARK: 搜歌

    /// 聚合：AggregateSearch 合并去重（同曲一行，显示版本优先挑能放的），`offset` 按合并后条数算；
    /// 单平台：只搜这一家，不合并。
    public func search(_ keyword: String, scope: YDAggScope, offset: Int = 0, limit: Int = 30) async throws -> YDAggSearchPage {
        prepare()
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        switch scope {
        case .all:
            if offset == 0 { aggregate.reset(); songIDs = [:]; mergedPlatforms = [:] }
            let result = try await aggregate.search(k, .songs, limit, offset)
            let tracks = result.songs ?? []
            let songs = tracks.map { t -> YDAggSong in
                let s = YDAggCore.shared.song(t)
                songIDs[t.id] = s.id
                return YDAggSong(song: s, platforms: [s.provider], quality: Self.quality(t))
            }
            publish(aggregate.versions.songs)
            let merged = songs.map { s in
                var s = s
                s.platforms = mergedPlatforms[s.id] ?? s.platforms
                s.quality = bestQuality[s.id] ?? s.quality
                return s
            }
            return .init(songs: merged, hasMore: !tracks.isEmpty && offset + tracks.count < (result.songCount ?? Int.max),
                         failed: failedPlatforms)
        case .platform(let p):
            guard let provider = MusicProvider(rawValue: p) else { throw YDPlatformError.unsupported }
            let result = try await AggregateSearch.request(provider, k, .songs, limit, offset)
            let tracks = result.songs ?? []
            let songs = tracks.map { t in
                let s = YDAggCore.shared.song(t)
                return YDAggSong(song: s, platforms: [p], quality: Self.quality(t))
            }
            return .init(songs: songs, hasMore: tracks.count >= limit && offset + tracks.count < (result.songCount ?? Int.max), failed: [])
        }
    }

    /// 合并后各首的最高音质（跨平台取最高）。
    @Published public private(set) var bestQuality: [String: YDAggQuality] = [:]

    private func publish(_ versions: [Int: [AggregateSearch.Hit<Track>]]) {
        var dots: [String: [String]] = [:], best: [String: YDAggQuality] = [:]
        for (trackID, hits) in versions {
            guard let id = songIDs[trackID] else { continue }
            var seen: [String] = []
            for hit in hits where !seen.contains(hit.provider.rawValue) { seen.append(hit.provider.rawValue) }
            dots[id] = seen
            // 别家版本也登记一下，换源时取得到。
            for hit in hits.dropFirst() { _ = YDAggCore.shared.song(hit.item) }
            best[id] = hits.compactMap { Self.quality($0.item) }.max { $0.rank < $1.rank }
        }
        if dots != mergedPlatforms { mergedPlatforms = dots }
        if best != bestQuality { bestQuality = best }
    }

    /// 搜索接口自带的音质线索：网易云 privilege.maxbr；酷狗各档 hash。其余平台不带，返回 nil。
    static func quality(_ t: Track) -> YDAggQuality? {
        let p = t.provider.rawValue
        func make(_ q: AudioQuality) -> YDAggQuality {
            .init(rank: AudioQuality.allCases.firstIndex(of: q) ?? 0, title: q.displayName, platform: p)
        }
        if let br = t.embeddedPrivilege?.maxbr {
            if br >= 1_999_000 { return make(.hires) }
            if br >= 999_000 { return make(.lossless) }
            if br >= 320_000 { return make(.exhigh) }
            return nil
        }
        if let h = t.platformSong?.kugouQualityHashes {
            if h["hires"] != nil { return make(.hires) }
            if h["lossless"] != nil { return make(.lossless) }
            if h["exhigh"] != nil { return make(.exhigh) }
        }
        return nil
    }

    // MARK: 热搜 / 联想（SearchKeywords）

    /// 空搜索框的热门搜索。聚合：各家按名次交错、同词合并色点。网易云上游只有一个默认搜索词。
    public func hotWords(scope: YDAggScope, limit: Int = 10) async -> [YDAggWord] {
        await words("", scope: scope, limit: limit)
    }

    /// 输入中联想。聚合：各家合并。
    public func suggest(_ keyword: String, scope: YDAggScope, limit: Int = 8) async -> [YDAggWord] {
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return [] }
        return await words(k, scope: scope, limit: limit)
    }

    private func words(_ keyword: String, scope: YDAggScope, limit: Int) async -> [YDAggWord] {
        prepare()
        let targets: [String]
        switch scope {
        case .all: targets = YDAggCore.shared.platforms
        case .platform(let p): targets = [p]
        }
        var lists: [Int: (String, [String])] = [:]
        await withTaskGroup(of: (Int, String, [String]).self) { group in
            for (n, p) in targets.enumerated() {
                guard let provider = MusicProvider(rawValue: p) else { continue }
                group.addTask { @MainActor in
                    let words = (try? await MusicProviderContext.scope(provider) {
                        try await SearchKeywords.load(provider: provider, keyword: keyword, limit: limit)
                    }) ?? []
                    return (n, p, words)
                }
            }
            for await (n, p, w) in group { lists[n] = (p, w) }
        }
        let merged = Self.interleave(lists.keys.sorted().compactMap { lists[$0] })
        return Array(merged.prefix(scope == .all ? limit * 2 : limit))
    }

    /// 各家按名次交错（第 1 名们在前）；同一个词合并成一项、色点累加。纯函数，单测直接调。
    public nonisolated static func interleave(_ lists: [(platform: String, words: [String])]) -> [YDAggWord] {
        var out: [YDAggWord] = [], index: [String: Int] = [:]
        let longest = lists.map(\.words.count).max() ?? 0
        for i in 0..<longest {
            for (p, words) in lists where i < words.count {
                let w = words[i].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !w.isEmpty else { continue }
                if let at = index[w] {
                    if !out[at].platforms.contains(p) { out[at].platforms.append(p) }
                } else {
                    index[w] = out.count
                    out.append(.init(text: w, platforms: [p]))
                }
            }
        }
        return out
    }

    // MARK: 热歌榜（NeteaseAPI.toplists → 非网易云自动转 PlatformMusicAPI.topLists）

    /// 这一家的榜单，热歌 / 飙升 / 新歌排前面。
    public func hotCharts(_ p: String) async throws -> [YDAggChart] {
        prepare()
        guard let provider = MusicProvider(rawValue: p) else { throw YDPlatformError.unsupported }
        let items = try await MusicProviderContext.scope(provider) { try await NeteaseAPI.toplists() }
        let charts = items.map {
            YDAggChart(id: $0.id, platform: p, name: $0.name, coverURL: $0.coverImgUrl.flatMap(URL.init(string:)),
                       updateFrequency: $0.updateFrequency)
        }
        return Self.ranked(charts)
    }

    /// 热歌 > 飙升 > 新歌 > 其余（保持平台原顺序）。
    public nonisolated static func ranked(_ charts: [YDAggChart]) -> [YDAggChart] {
        func weight(_ name: String) -> Int {
            if name.contains("热歌") || name.contains("热门") { return 0 }
            if name.contains("飙升") { return 1 }
            if name.contains("新歌") { return 2 }
            return 3
        }
        return charts.enumerated().sorted { a, b in
            let (wa, wb) = (weight(a.element.name), weight(b.element.name))
            return wa != wb ? wa < wb : a.offset < b.offset
        }.map(\.element)
    }

    /// 榜单前 N 首（上游预览接口最多 10 首），点歌即播。
    public func chartTracks(_ chart: YDAggChart, limit: Int = 10) async throws -> [YDAggSong] {
        guard let provider = MusicProvider(rawValue: chart.platform) else { throw YDPlatformError.unsupported }
        let tracks = try await MusicProviderContext.scope(provider) { try await NeteaseAPI.toplistPreviewTracks(id: chart.id) }.tracks
        return tracks.prefix(limit).map { t in
            YDAggSong(song: YDAggCore.shared.song(t), platforms: [chart.platform], quality: Self.quality(t))
        }
    }
}

extension YDAggSearch {
    /// 退出清痕迹：搜索会话作废、色点里去掉这家，下次搜重新建会话。
    func purgeTraces(_ p: String) {
        aggregate.reset()
        songIDs = [:]
        mergedPlatforms = mergedPlatforms.mapValues { $0.filter { $0 != p } }
        failedPlatforms.removeAll { $0 == p }
        bestQuality = [:]
        restored = false
    }
}
