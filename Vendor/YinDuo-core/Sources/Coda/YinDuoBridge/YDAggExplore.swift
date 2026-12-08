import Combine
import Foundation

/// 音多「歌单广场 + 排行榜」门面。全部复用上游现成件，不重写：
/// - 分类 = 上游 `ExploreCategory.all`（网易云风格 / 酷狗排序 / 波点分类 / QQ 服务器分类，按名字合并去重，别名「国语→华语」「电音→电子」…）；
/// - 某分类的歌单 = 上游 `ExploreCategoryModel`（各家并发分页、平台轮流混排、去重、某家失败不拖累别家）；
/// - 榜单 = `NeteaseAPI.toplists()`（非网易云自动转 `PlatformMusicAPI.topLists`），预览 = `NeteaseAPI.toplistPreviewTracks`；
/// - 点开歌单 / 榜单 = `YDAggToday.songs(of:)`（今天页同一条路）。
/// 平台集合 = `YDAggCore.platforms`（已登录 + 开启，按用户顺序）；不走上游 `ExploreCatalog.providers`，
/// 因为那套按 `AccountStore` 判断登录，音多不跑那套启动流程（同 YDAggToday 的说明）。

/// 广场顶部一个分类 chip。
public struct YDAggExploreCategory: Identifiable, Hashable, Sendable {
    public var id: String { title }
    public let title: String
    /// 提供这个分类的平台（按用户顺序）。
    public let platforms: [String]
}

/// 一张官方榜。
public struct YDAggTopChart: Identifiable, Hashable, Sendable {
    public var id: String { list.id }
    public var platform: String { list.platform }
    public var name: String { list.name }
    public var coverURL: URL? { list.coverURL }
    /// 更新频率（「每天更新」…），没有为 nil。
    public var caption: String? { list.caption }
    /// 点开走今天页同一个详情页。
    public let list: YDAggList
}

/// 热歌合榜的一行：同一首歌只留一行，标出在哪几家热歌榜上、各排第几。
public struct YDAggHotEntry: Identifiable, Sendable {
    public var id: String { song.id }
    public let song: YDSong
    /// 上榜的平台（按用户顺序），与 `ranks` 一一对应（名次从 1 起）。
    public let platforms: [String]
    public let ranks: [Int]
}

@MainActor
public final class YDAggExplore: ObservableObject {
    public static let shared = YDAggExplore()

    // MARK: 分类

    @Published public private(set) var categories: [YDAggExploreCategory] = []
    private var qqCategories: [QQMusicCatalogOption] = []
    private var qqCategoriesAt: Date?
    private var feeds: [String: YDAggExploreFeed] = [:]
    private var platformWatch: AnyCancellable?

    // MARK: 榜单

    /// 平台 → 官方榜（顺序同平台返回）。
    @Published public private(set) var charts: [String: [YDAggTopChart]] = [:]
    @Published public private(set) var chartErrors: [String: String] = [:]
    @Published public private(set) var chartsLoading: Set<String> = []
    /// 榜单 id → 前 3 首。
    @Published public private(set) var previews: [String: [YDSong]] = [:]
    @Published public private(set) var previewErrors: Set<String> = []
    private var chartsAt: [String: Date] = [:]
    private var chartTasks: [String: Task<Void, Never>] = [:]
    private var previewLoading: Set<String> = []

    // MARK: 热歌合榜

    @Published public private(set) var hot: [YDAggHotEntry] = []
    /// 平台 → 参与合榜的那张榜名。
    @Published public private(set) var hotSources: [String: String] = [:]
    @Published public private(set) var hotLoading = false
    @Published public private(set) var hotError: String?
    private var hotAt: Date?
    private var hotKey = ""
    /// 每家热歌榜取前多少首参与合并。
    public nonisolated static let hotDepth = 50

    private init() {
        rebuildCategories()
        platformWatch = YDAggCore.shared.$platforms.dropFirst().removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in self?.rebuildCategories() } }
    }

    private var providers: [MusicProvider] { YDAggCore.shared.platforms.compactMap(MusicProvider.init(rawValue:)) }

    // MARK: 会话（同 YDAggToday.prepareSession：音多没跑 AccountStore 启动流程，手动放进已存账号会话）

    private func prepare(_ provider: MusicProvider) async {
        if provider != .qishui, let item = MusicAccountManager.shared.accounts.last(where: { $0.provider == provider && !$0.credentials.isEmpty }) {
            try? MusicAccountManager.shared.useSession(of: item)
        }
        if provider == .qq, await QQMusicAuth.shared.refreshCredentialIfNeeded() {
            MusicAccountManager.shared.syncLiveSession(of: .qq)
        }
    }

    // MARK: - 歌单广场

    private func rebuildCategories() {
        let all = ExploreCategory.all(of: providers, qqCategories: qqCategories)
        let ordered = YDAggExploreRules.orderChips(all.map { ($0.title, $0.sources.count) })
        let byTitle = Dictionary(all.map { ($0.title, $0) }, uniquingKeysWith: { a, _ in a })
        categories = ordered.compactMap { title in
            byTitle[title].map { .init(title: title, platforms: $0.sources.map(\.provider.rawValue)) }
        }
    }

    /// QQ 的分类要问服务器（1 小时内不重问）；其余平台的分类是写死的。
    public func loadCategories(force: Bool = false) async {
        rebuildCategories()
        guard providers.contains(.qq) else { return }
        if !force, !qqCategories.isEmpty, let at = qqCategoriesAt, Date().timeIntervalSince(at) < 3600 { return }
        await prepare(.qq)
        let fresh = await Task { try? await MusicProviderContext.scope(.qq, { try await QQMusicAPI.shared.playlistCategories() }) }.value
        guard let fresh else { return }
        qqCategories = fresh
        qqCategoriesAt = Date()
        rebuildCategories()
    }

    func category(_ title: String) -> ExploreCategory? {
        ExploreCategory.all(of: providers, qqCategories: qqCategories).first { $0.title == title }
    }

    /// 某分类的歌单流（同一分类共用一份，切 chip 回来还在）。
    public func feed(_ title: String) -> YDAggExploreFeed {
        if let f = feeds[title] { return f }
        let f = YDAggExploreFeed(title: title)
        feeds[title] = f
        return f
    }

    func prepareAll(_ platforms: [MusicProvider]) async {
        for p in platforms { await prepare(p) }
    }

    // MARK: - 排行榜

    /// 有官方榜的平台（已登录 + 开启，按用户顺序）。
    public var chartPlatforms: [String] { providers.filter { $0.supports(.toplists) }.map(\.rawValue) }

    /// 各家并发拉官方榜；`force` = 下拉刷新。30 分钟内不重拉，失败的下次再拉。
    public func loadCharts(force: Bool = false) async {
        let ps = providers.filter { $0.supports(.toplists) }
        await withTaskGroup(of: Void.self) { group in
            for p in ps { group.addTask { await self.loadCharts(p, force: force) } }
        }
    }

    public func retryCharts(_ platform: String) async {
        guard let p = MusicProvider(rawValue: platform) else { return }
        await loadCharts(p, force: true)
    }

    private func loadCharts(_ provider: MusicProvider, force: Bool) async {
        let p = provider.rawValue
        // 已经在拉：等那一趟拉完（热歌合榜和榜单页会同时要），不另发、也不空手返回。
        if let running = chartTasks[p] { await running.value; return }
        if !force, chartErrors[p] == nil, charts[p] != nil, let at = chartsAt[p], Date().timeIntervalSince(at) < 1800 { return }
        let task = Task { await self.fetchCharts(provider) }
        chartTasks[p] = task
        await task.value
        chartTasks[p] = nil
    }

    private func fetchCharts(_ provider: MusicProvider) async {
        let p = provider.rawValue
        chartsLoading.insert(p)
        defer { chartsLoading.remove(p) }
        await prepare(provider)
        do {
            let items = try await MusicProviderContext.scope(provider) { try await NeteaseAPI.toplists() }
            let fresh = items.map {
                YDAggTopChart(list: YDAggList(id: "\(p):chart:\($0.id)", platform: p, kind: .chart, name: $0.name,
                                           coverURL: $0.coverImgUrl.flatMap { $0.resizedImageURL(300) ?? URL(string: $0) },
                                           caption: $0.updateFrequency, playlistID: $0.id))
            }
            if charts[p] != nil { for c in fresh { previews[c.id] = nil } }
            charts[p] = fresh
            chartErrors[p] = nil
            chartsAt[p] = Date()
        } catch {
            chartErrors[p] = error.localizedDescription
        }
    }

    /// 某张榜的前 3 首（滚到才拉，拉过不重拉；失败可再拉）。
    /// 放进独立 Task：行滚出屏幕取消了 .task 也照样拉完，回来不白等。
    public func loadPreview(_ chart: YDAggTopChart) async {
        guard previews[chart.id] == nil, !previewLoading.contains(chart.id),
              let provider = MusicProvider(rawValue: chart.platform) else { return }
        previewLoading.insert(chart.id)
        await Task {
            defer { previewLoading.remove(chart.id) }
            await prepare(provider)
            do {
                let tracks = try await MusicProviderContext.scope(provider) {
                    try await NeteaseAPI.toplistPreviewTracks(id: chart.list.playlistID).tracks
                }
                previews[chart.id] = YDAggCore.shared.songs(Array(tracks.prefix(3)))
                previewErrors.remove(chart.id)
            } catch {
                previewErrors.insert(chart.id)
            }
        }.value
    }

    // MARK: - 五家热歌合榜

    private var hotTask: Task<Void, Never>?

    /// 每家挑一张「热歌」榜，各取前 `hotDepth` 首，同一首歌合并成一行，上榜家数多、名次靠前的排前面。
    /// 合榜卡和「查看全部」页会同时要：已经在合就等那一趟；放进独立 Task，页面切走不会把请求一起取消。
    public func loadHot(force: Bool = false) async {
        if let running = hotTask { await running.value; return }
        let key = YDAggCore.shared.platforms.joined(separator: ",")
        if !force, key == hotKey, !hot.isEmpty, let at = hotAt, Date().timeIntervalSince(at) < 1800 { return }
        let task = Task { await self.fetchHot(key: key) }
        hotTask = task
        await task.value
        hotTask = nil
    }

    private func fetchHot(key: String) async {
        hotLoading = true
        hotError = nil
        defer { hotLoading = false }
        await loadCharts(force: false)
        var picked: [(platform: String, chart: YDAggTopChart)] = []
        for p in YDAggCore.shared.platforms {
            let list = charts[p] ?? []
            if let i = YDAggExploreRules.hotChartIndex(list.map(\.name)) { picked.append((p, list[i])) }
        }
        guard !picked.isEmpty else {
            hotError = chartErrors.isEmpty ? "各家都没有热歌榜" : "榜单没拉到"
            return
        }
        var lists: [String: [YDSong]] = [:]
        var failures: [String] = []
        await withTaskGroup(of: (String, [YDSong]?).self) { group in
            for (p, chart) in picked {
                group.addTask { @MainActor in
                    do { return (p, try await YDAggToday.shared.songs(of: chart.list)) }
                    catch { NSLog("YDAggExplore 热歌榜 %@ %@ 没拉到：%@", p, chart.name, error.localizedDescription); return (p, nil) }
                }
            }
            for await (p, songs) in group {
                if let songs, !songs.isEmpty { lists[p] = Array(songs.prefix(Self.hotDepth)) } else { failures.append(p) }
            }
        }
        let ordered = picked.compactMap { item in lists[item.platform].map { (platform: item.platform, items: $0) } }
        let merged = YDAggExploreRules.mergeHot(ordered, key: { YDAggToday.songKey(title: $0.title, artist: $0.artist) })
        hot = merged.map { YDAggHotEntry(song: $0.item, platforms: $0.platforms, ranks: $0.ranks) }
        hotSources = Dictionary(picked.filter { lists[$0.platform] != nil }.map { ($0.platform, $0.chart.name) }, uniquingKeysWith: { a, _ in a })
        if hot.isEmpty {
            hotError = "热歌榜没拉到"
        } else {
            hotKey = key
            hotAt = Date()
            if !failures.isEmpty {
                hotError = "\(failures.map(YDAggCore.shared.name).joined(separator: "、")) 的热歌榜没拉到"
            }
        }
    }
}

// MARK: - 某分类的歌单流（包一层上游 ExploreCategoryModel）

@MainActor
public final class YDAggExploreFeed: ObservableObject {
    public let title: String
    private let model: ExploreCategoryModel
    private var watch: AnyCancellable?

    init(title: String) {
        self.title = title
        model = ExploreCategoryModel.shared(title)
        watch = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// 各家轮流混排、去重后的歌单卡（kind = .playlist，带平台）。
    public var items: [YDAggList] {
        model.items.map { item in
            let p = item.provider.rawValue
            let pl = item.playlist
            return YDAggList(id: "\(p):pl:\(pl.id)", platform: p, kind: .playlist, name: pl.name,
                             coverURL: pl.coverURL.flatMap { $0.resizedImageURL(300) ?? URL(string: $0) },
                             caption: pl.playCount > 0 ? YDAggExploreRules.playCountText(pl.playCount) : pl.copywriter,
                             playlistID: pl.id)
        }
    }

    public var isLoading: Bool { model.isLoading }
    public var isSettled: Bool { model.isSettled }
    public var hasMore: Bool { model.hasMore }
    public var errorMessage: String? { model.errorMessage }

    public func refresh(force: Bool = false) async {
        let explore = YDAggExplore.shared
        guard let category = explore.category(title) else { return }
        await explore.prepareAll(category.sources.map(\.provider))
        await model.refresh(category, force: force)
    }

    public func loadMore() async { await model.loadMore() }
}

// MARK: - 纯函数（scripts/test-agg-explore.sh 抽出来单测）

public enum YDAggExploreRules {
    /// chip 顺序：「推荐歌单」「热门歌单」钉在最前，其余按提供的平台数从多到少（同数保持上游顺序）。
    /// 这样「华语 / 流行 / 摇滚 / 民谣 / 电子 / 轻音乐」这类几家都有的分类排在单家独有的前面。
    public nonisolated static func orderChips(_ items: [(title: String, count: Int)]) -> [String] {
        let pinned = ["推荐歌单", "热门歌单"]
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0.title).inserted }
        let head = pinned.filter { t in unique.contains { $0.title == t } }
        let rest = unique.enumerated().filter { !pinned.contains($0.element.title) }
            .sorted { a, b in a.element.count != b.element.count ? a.element.count > b.element.count : a.offset < b.offset }
            .map(\.element.title)
        return head + rest
    }

    /// 从一家的榜单名里挑「热歌榜」：按关键字优先级找，找不到返回 nil（不拿飙升 / 新歌榜凑数）。
    /// 渠道榜 / 语种榜（视频号热歌、抖音热歌、欧美热歌、粤语…）不算这家的总热歌榜。
    public nonisolated static func hotChartIndex(_ names: [String]) -> Int? {
        let keys = ["热歌", "top500", "热门", "巅峰", "热榜", "流行指数"]
        let narrow = ["视频", "抖音", "快手", "k歌", "dj", "欧美", "韩", "日语", "日本", "粤语", "英文", "网络", "儿歌", "古典", "电音", "说唱"]
        let wide = names.indices.filter { i in !narrow.contains { names[i].lowercased().contains($0) } }
        for k in keys {
            if let i = wide.first(where: { names[$0].lowercased().contains(k) }) { return i }
        }
        return nil
    }

    /// 合榜：同一首歌（key 相同）合成一行。得分 = Σ(depth + 1 − 名次)，上榜家数多、名次靠前的分高；
    /// 同分时最好名次靠前，再同就按先出现的顺序。歌本身用第一家（用户顺序最靠前）那份。
    public nonisolated static func mergeHot<T>(_ lists: [(platform: String, items: [T])], key: (T) -> String,
                                               depth: Int = 50) -> [(item: T, platforms: [String], ranks: [Int])] {
        var rows: [HotRow<T>] = []
        var index: [String: Int] = [:]
        var order = 0
        for (platform, items) in lists {
            for (i, item) in items.prefix(depth).enumerated() {
                let k = key(item)
                let rank = i + 1
                if let at = index[k] {
                    guard !rows[at].platforms.contains(platform) else { continue }
                    rows[at].platforms.append(platform)
                    rows[at].ranks.append(rank)
                    rows[at].score += depth + 1 - rank
                } else {
                    index[k] = rows.count
                    rows.append(HotRow(item: item, platforms: [platform], ranks: [rank], score: depth + 1 - rank, first: order))
                    order += 1
                }
            }
        }
        rows.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            let ba = a.ranks.min() ?? .max, bb = b.ranks.min() ?? .max
            return ba != bb ? ba < bb : a.first < b.first
        }
        return rows.map { ($0.item, $0.platforms, $0.ranks) }
    }

    private struct HotRow<T> { var item: T; var platforms: [String]; var ranks: [Int]; var score: Int; var first: Int }

    /// 播放量小字：1.2万 / 3.4亿。
    public nonisolated static func playCountText(_ n: Int) -> String {
        if n >= 100_000_000 { return String(format: "%.1f亿", Double(n) / 100_000_000).replacingOccurrences(of: ".0亿", with: "亿") }
        if n >= 10_000 { return String(format: "%.1f万", Double(n) / 10_000).replacingOccurrences(of: ".0万", with: "万") }
        return "\(n)"
    }
    // END 纯函数
}

extension YDAggExplore {
    /// 退出清痕迹：这家的榜单 / 预览 / 热歌合并结果丢掉，分类重建。
    func purgeTraces(_ p: String) {
        chartTasks[p]?.cancel(); chartTasks[p] = nil
        charts[p] = nil; chartErrors[p] = nil; chartsAt[p] = nil; chartsLoading.remove(p)
        previews = [:]; previewErrors = []
        hot = []; hotSources = [:]
        feeds = [:]
        rebuildCategories()
    }
}
