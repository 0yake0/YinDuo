import Combine
import Foundation

/// 音多「多平台聚合」③ 今天页门面。
///
/// 全部调上游现成件，不重写：
/// - 每家首页 = 上游 `AggregateProviderHome`（日推 / 私人雷达 / 推荐歌单 / 歌曲货架 / 汽水场景，自带刷新闸门）；
/// - 榜单 = `NeteaseAPI.toplists()`（非网易云自动转 `PlatformMusicAPI.topLists`）；
/// - 歌单 / 榜单 / 雷达点开 = `NeteaseAPI.playlistDetail`（非网易云自动转 `PlatformMusicAPI.playlistDetail`）。
/// 每家都在 `MusicProviderContext.scope(该平台)` 里请求，互不串号；某家失败只记在那一家，不拖累别家。
///
/// 为什么不直接用 `AggregateHomeModel.shared.sync()`：它按 `AggregateMode.userID` 判断登录，
/// 而当前激活平台要等 `AccountStore.bootstrap()` 拉完资料才算登录——音多不跑那套启动流程。
/// 所以这里按 `YDAggCore.platforms`（已登录 + 开启，按用户顺序）自己建各家的 `AggregateProviderHome`。

/// 今天页上一张可点开的歌单卡（推荐歌单 / 私人雷达 / 榜单 / 汽水电台）。
public struct YDAggList: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case playlist, radar, chart }
    public let id: String
    public let platform: String
    public let kind: Kind
    public let name: String
    public let coverURL: URL?
    /// 卡片下的小字（雷达副标题 / 榜单更新频率 / 歌单推荐语）。
    public let caption: String?
    let playlistID: Int
}

/// 一排歌曲货架（近期热播 / 新歌速递 / 偶遇心动单曲 …）或歌单货架（推荐歌单 / 宝藏歌单库 …）。
public struct YDAggShelf: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let lists: [YDAggList]
    public let songs: [YDSong]
}

/// 一家平台在今天页的分组。
public struct YDAggTodayBlock: Identifiable, Sendable {
    public var id: String { platform }
    public let platform: String
    public let name: String
    public let nickname: String?
    /// 日推标题：每日推荐 / 每日 30 首 / 潮趣日推 / 汽水推荐。
    public let dailyTitle: String
    public let daily: [YDSong]
    /// 汽水：点日推卡走无限推荐流（这个场景），而不是只放这一批。
    public let dailyFeed: YDScene?
    public let radars: [YDAggList]
    /// 汽水听歌场景（默认推荐 / 熟悉 / 新鲜 …），点了走 `SongPlayer.playFeed`。
    public let scenes: [YDScene]
    public let shelves: [YDAggShelf]
    public let charts: [YDAggList]
    public let isLoading: Bool
    /// 这家哪部分没拉到（nil = 都好）。有值时页面给这家单独一个「重试」。
    public let error: String?

    public var isEmpty: Bool {
        daily.isEmpty && radars.isEmpty && scenes.isEmpty && charts.isEmpty && shelves.isEmpty
    }
}

@MainActor
public final class YDAggToday: ObservableObject {
    public static let shared = YDAggToday()

    /// 按 `YDAggCore.platforms` 的顺序（已登录 + 开启）。
    @Published public private(set) var blocks: [YDAggTodayBlock] = []
    /// 融合日推：各家每日推荐按名次交错（各家第 1 首在最前），同一首歌（歌名 + 首位歌手）只留先到的那家。
    @Published public private(set) var mergedDaily: [YDSong] = []

    private var homes: [String: AggregateProviderHome] = [:]
    private var watches: [String: AnyCancellable] = [:]
    private var charts: [String: [YDAggList]] = [:]
    private var chartErrors: [String: String] = [:]
    private var chartsLoadedAt: [String: Date] = [:]
    private var qishuiDaily: [YDSong] = []
    private var qishuiDailyAt: Date?
    private var loading: Set<String> = []
    private var platformWatch: AnyCancellable?

    private init() {
        platformWatch = YDAggCore.shared.$platforms.dropFirst().removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in self?.syncHomes(); self?.rebuild() } }
    }

    // MARK: 加载

    /// 全部平台并行拉；`force` = 下拉刷新（越过各家的刷新闸门）。
    public func load(force: Bool) async {
        syncHomes()
        rebuild()
        let platforms = YDAggCore.shared.platforms
        await withTaskGroup(of: Void.self) { group in
            for p in platforms { group.addTask { await self.load(p, force: force) } }
        }
    }

    /// 单家重试，不动别家。
    public func retry(_ platform: String) async { await load(platform, force: true) }

    private func load(_ p: String, force: Bool) async {
        guard let provider = MusicProvider(rawValue: p), !loading.contains(p) else { return }
        loading.insert(p)
        rebuild()
        defer { loading.remove(p); rebuild() }
        prepareSession(provider)
        if provider == .qq, await QQMusicAuth.shared.refreshCredentialIfNeeded() {
            MusicAccountManager.shared.syncLiveSession(of: .qq)
        }
        guard let home = homes[p] else { return }
        async let page: Void = home.load(force: force)
        async let tops: Void = loadCharts(provider, force: force)
        async let feed: Void = provider == .qishui ? loadQishuiDaily(force: force) : ()
        _ = await (page, tops, feed)
    }

    /// 各家请求走核心共享会话（NeteaseClient.shared / QQMusicAuth.shared …）。音多没跑 AccountStore 启动流程，
    /// 这里把已存账号的会话放进去（同上游 `restoreInactiveSessions`，但也包括当前基准平台）。
    private func prepareSession(_ provider: MusicProvider) {
        guard provider != .qishui, let item = Self.savedAccount(provider) else { return }
        try? MusicAccountManager.shared.useSession(of: item)
    }

    private static func savedAccount(_ provider: MusicProvider) -> MusicAccount? {
        MusicAccountManager.shared.accounts.last { $0.provider == provider && !$0.credentials.isEmpty }
    }

    private static func userID(_ provider: MusicProvider) -> String? {
        if provider == .qishui { return QishuiMusicAPI.shared.isLoggedIn ? QishuiMusicAPI.shared.userID : nil }
        return savedAccount(provider)?.userID
    }

    /// 平台增减 / 换号：留下没变的那家已加载内容，换了号的从头来。
    private func syncHomes() {
        let platforms = YDAggCore.shared.platforms
        var next: [String: AggregateProviderHome] = [:]
        for p in platforms {
            guard let provider = MusicProvider(rawValue: p), let uid = Self.userID(provider) else { continue }
            if let old = homes[p], old.userID == uid { next[p] = old; continue }
            next[p] = AggregateProviderHome(provider: provider, userID: uid)
            charts[p] = nil; chartErrors[p] = nil; chartsLoadedAt[p] = nil
            if p == "qishui" { qishuiDaily = []; qishuiDailyAt = nil }
        }
        homes = next
        watches = watches.filter { next[$0.key] != nil }
        for (p, home) in next {
            // 同一家几个货架一起回来时只重画一次。
            watches[p] = Publishers.Merge3(home.objectWillChange, home.discovery.objectWillChange, home.suggestions.objectWillChange)
                .throttle(for: .milliseconds(150), scheduler: DispatchQueue.main, latest: true)
                .sink { [weak self] _ in self?.rebuild() }
        }
    }

    private func loadCharts(_ provider: MusicProvider, force: Bool) async {
        let p = provider.rawValue
        guard provider.supports(.toplists) else { return }
        if !force, chartErrors[p] == nil, let at = chartsLoadedAt[p], Date().timeIntervalSince(at) < 1800 { return }
        do {
            let items = try await MusicProviderContext.scope(provider) { try await NeteaseAPI.toplists() }
            charts[p] = items.prefix(16).map {
                YDAggList(id: "\(p):chart:\($0.id)", platform: p, kind: .chart, name: $0.name,
                          coverURL: $0.coverImgUrl.flatMap { $0.resizedImageURL(300) ?? URL(string: $0) },
                          caption: $0.updateFrequency, playlistID: $0.id)
            }
            chartErrors[p] = nil
            chartsLoadedAt[p] = Date()
        } catch {
            chartErrors[p] = error.localizedDescription
        }
    }

    /// 汽水没有「每日推荐」接口，拿默认推荐流的第一批当它的日推（点卡片走无限续播）。
    private func loadQishuiDaily(force: Bool) async {
        if !force, !qishuiDaily.isEmpty, let at = qishuiDailyAt, Date().timeIntervalSince(at) < 1800 { return }
        do {
            let cursor = YDQishui.shared.startFeed(YDQishui.defaultScene)
            qishuiDaily = try await YDQishui.shared.nextFeed(cursor, excluding: []).songs
            qishuiDailyAt = Date()
        } catch {
            if qishuiDaily.isEmpty { chartErrors["qishui.daily"] = error.localizedDescription }
            return
        }
        chartErrors["qishui.daily"] = nil
    }

    // MARK: 歌单内容

    /// 点开一张卡：拉整张歌单 / 榜单 / 雷达的歌（在该平台作用域里请求）。
    public func songs(of list: YDAggList) async throws -> [YDSong] {
        guard let provider = MusicProvider(rawValue: list.platform) else { throw YDPlatformError.unsupported }
        prepareSession(provider)
        let tracks: [Track] = try await MusicProviderContext.scope(provider) {
            let detail = try await NeteaseAPI.playlistDetail(id: list.playlistID).playlist
            if !detail.tracks.isEmpty { return detail.tracks }
            let ids = Array(detail.trackIds.prefix(300).map(\.id))
            return ids.isEmpty ? [] : try await NeteaseAPI.songDetails(ids: ids).songs
        }
        return YDAggCore.shared.songs(tracks)
    }

    // MARK: 拼页面数据

    private func rebuild() {
        let core = YDAggCore.shared
        var next: [YDAggTodayBlock] = []
        for p in core.platforms {
            guard let home = homes[p] else { continue }
            next.append(block(p, home, core))
        }
        blocks = next
        mergedDaily = Self.interleave(next.map(\.daily), key: { Self.songKey(title: $0.title, artist: $0.artist) })
    }

    private func block(_ p: String, _ home: AggregateProviderHome, _ core: YDAggCore) -> YDAggTodayBlock {
        let qishui = p == "qishui"
        let radars = home.radars.map {
            YDAggList(id: "\(p):radar:\($0.id)", platform: p, kind: .radar, name: $0.title,
                      coverURL: $0.coverURL.flatMap { $0.resizedImageURL(300) ?? URL(string: $0) },
                      caption: $0.subtitle ?? "专属雷达", playlistID: $0.id)
        }
        var shelves: [YDAggShelf] = []
        var seen = Set(home.radars.map(\.id))
        for slot in home.provider.homeDiscoverySlots {
            if slot.showsSongRows {
                guard home.songSlots.contains(slot), case .songs(let tracks)? = home.discovery.contents[slot], !tracks.isEmpty else { continue }
                shelves.append(.init(id: "\(p):\(slot.rawValue)", title: slot.title, lists: [], songs: core.songs(Array(tracks.prefix(30)))))
            } else {
                let lists = home.playlists(in: slot).filter { seen.insert($0.id).inserted }.prefix(20).map {
                    YDAggList(id: "\(p):pl:\($0.id)", platform: p, kind: .playlist, name: $0.name,
                              coverURL: $0.coverURL.flatMap { $0.resizedImageURL(300) ?? URL(string: $0) },
                              caption: $0.copywriter, playlistID: $0.id)
                }
                guard !lists.isEmpty else { continue }
                shelves.append(.init(id: "\(p):\(slot.rawValue)", title: qishui && slot == .radios ? "推荐电台" : slot.title,
                                     lists: Array(lists), songs: []))
            }
        }
        var problems: [String] = []
        if let e = home.dailyError { problems.append("日推：\(e)") }
        if let e = qishui ? chartErrors["qishui.daily"] : nil { problems.append("推荐：\(e)") }
        if let e = chartErrors[p] { problems.append("榜单：\(e)") }
        if !home.discovery.failedSlots.isEmpty { problems.append("部分推荐货架没拉到") }
        let isLoading = loading.contains(p)
        return YDAggTodayBlock(
            platform: p, name: core.name(p), nickname: core.nickname(p),
            dailyTitle: qishui ? "汽水推荐" : home.dailyTitle,
            daily: qishui ? qishuiDaily : core.songs(home.daily),
            dailyFeed: qishui ? YDQishui.defaultScene : nil,
            radars: radars,
            scenes: home.scenes.map { YDScene(scene: $0) },
            shelves: shelves,
            charts: charts[p] ?? [],
            isLoading: isLoading,
            error: isLoading || problems.isEmpty ? nil : problems.joined(separator: "；"))
    }

    // MARK: 融合日推（纯函数，scripts/test-agg-today.sh 抽出来单测）

    /// 按名次交错：先放各家第 1 首，再各家第 2 首 …；key 相同的只留第一次出现的。
    public nonisolated static func interleave<T>(_ lists: [[T]], key: (T) -> String) -> [T] {
        var seen = Set<String>()
        var out: [T] = []
        let longest = lists.map(\.count).max() ?? 0
        for rank in 0..<longest {
            for list in lists where rank < list.count {
                let item = list[rank]
                if seen.insert(key(item)).inserted { out.append(item) }
            }
        }
        return out
    }

    /// 跨平台认同一首歌：歌名 + 首位歌手，忽略大小写、空白和标点（「晴天」与「晴天 (Live)」仍算两首）。
    public nonisolated static func songKey(title: String, artist: String) -> String {
        func squash(_ s: String) -> String {
            String(s.lowercased().unicodeScalars.filter {
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "()（）[]【】")).contains($0)
            }.map(Character.init))
        }
        let first = artist.components(separatedBy: CharacterSet(charactersIn: "/、,，&")).first ?? artist
        return squash(title) + "|" + squash(first)
    }
    // END 融合日推
}

extension YDAggToday {
    /// 退出清痕迹：这家的首页 / 榜单 / 每日推荐缓存全丢。
    func purgeTraces(_ p: String) {
        homes[p] = nil; watches[p] = nil
        charts[p] = nil; chartErrors[p] = nil; chartsLoadedAt[p] = nil
        if p == "qishui" { qishuiDaily = [] }
        rebuild()
    }
}
