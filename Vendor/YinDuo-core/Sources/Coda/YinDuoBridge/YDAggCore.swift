import Combine
import Foundation

/// 音多「多平台聚合」共享小件：平台顺序 / 开关 / 昵称 + 搜索历史。
/// 各功能卡的门面放各自的 `YDAgg<模块>.swift`，这里只放大家都要用的。
///
/// 平台一律用 String id（"qishui" / "netease" / "qq" / "kugou" / "bodian"），与 `YDSong.provider` 一致。
/// 顺序与开关直接读写上游 `AggregateMode`（同一份 UserDefaults），不另存一套。
/// 登录态：汽水看 `YDQishui`，其余四家看核心账号表（同 `YDPlatforms.nicknames`）。
@MainActor
public final class YDAggCore: ObservableObject {
    public static let shared = YDAggCore()
    public static let allPlatforms = ["qishui", "netease", "qq", "kugou", "bodian"]

    /// 全部 5 家，按用户排的顺序（AggregateMode.order）。
    @Published public private(set) var order: [String] = []
    /// 已登录且开启的平台，按顺序。各页的 Tab / 分区就按这个排。
    @Published public private(set) var platforms: [String] = []

    private var bag: Set<AnyCancellable> = []
    private var mode: AggregateMode { .shared }

    private init() {
        rebuild()
        mode.$order.sink { [weak self] _ in Task { @MainActor in self?.rebuild() } }.store(in: &bag)
        mode.$disabledProviders.sink { [weak self] _ in Task { @MainActor in self?.rebuild() } }.store(in: &bag)
        YDPlatforms.shared.$nicknames.sink { [weak self] _ in Task { @MainActor in self?.rebuild() } }.store(in: &bag)
        YDQishui.shared.$isLoggedIn.sink { [weak self] _ in Task { @MainActor in self?.rebuild() } }.store(in: &bag)
    }

    private func rebuild() {
        let next = mode.order.map(\.rawValue)
        let lit = next.filter { isLoggedIn($0) && isEnabled($0) }
        if next != order { order = next }
        if lit != platforms { platforms = lit }
    }

    // MARK: 登录 / 昵称

    public func isLoggedIn(_ p: String) -> Bool {
        p == "qishui" ? YDQishui.shared.isLoggedIn : YDPlatforms.shared.isLoggedIn(p)
    }

    /// 已登录返回账号昵称，否则 nil。
    public func nickname(_ p: String) -> String? {
        guard isLoggedIn(p) else { return nil }
        return p == "qishui" ? YDQishui.shared.nickname : YDPlatforms.shared.nicknames[p]
    }

    /// 平台中文全名（上游 MusicProvider.name）。
    public func name(_ p: String) -> String { MusicProvider(rawValue: p)?.name ?? p }

    // MARK: 顺序 / 开关（决定同音质时的播放先后和各页分区顺序）

    /// 在 order 里的位次，越小越靠前；不认识的排最后。
    public func rank(_ p: String) -> Int { order.firstIndex(of: p) ?? order.count }

    public func setOrder(_ ids: [String]) {
        mode.setOrder(ids.compactMap(MusicProvider.init(rawValue:)))
        rebuild()
    }

    /// 给 List.onMove 用（索引基于 `order` 全 5 家）。
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        mode.move(fromOffsets: source, toOffset: destination)
        rebuild()
    }

    public func isEnabled(_ p: String) -> Bool { MusicProvider(rawValue: p).map(mode.isEnabled) ?? false }

    public func setEnabled(_ p: String, _ on: Bool) {
        guard let provider = MusicProvider(rawValue: p) else { return }
        mode.setEnabled(on, provider: provider)
        rebuild()
    }
}

// MARK: 核心 Track ↔ App YDSong（所有聚合页共用，别各自写）

extension YDAggCore {
    /// 聚合接口拿到的核心 Track 转成 App 能直接播的 YDSong。
    /// 汽水：id = "qishui:<trackID>"（同 YDQishui 规则，走 QishuiSource 播）；
    /// 其余四家：登记进 YDPlatforms.tracks，id = "<provider>:<track.id>"，PlatformSources.load 才取得到。
    func song(_ track: Track) -> YDSong {
        if track.provider == .qishui, let ps = track.platformSong, let s = YDQishui.song(ps) { return s }
        return YDPlatforms.shared.remember(track, track.provider.rawValue)
    }

    func songs(_ tracks: [Track]) -> [YDSong] { tracks.map(song) }

    /// 反查：之前经 `song(_:)` / 平台搜索登记过的 YDSong → 核心 Track（换源 / 红心用）。
    func track(_ song: YDSong) -> Track? { YDPlatforms.shared.tracks[song.id] }
}

/// 搜索历史：所有 Tab 共用一份，UserDefaults，最多 20 条，最近在前、去重、可单删 / 清空。
@MainActor
public final class YDSearchHistory: ObservableObject {
    public static let shared = YDSearchHistory()
    public nonisolated static let limit = 20
    static let key = "yd.agg.searchHistory"

    @Published public private(set) var items: [String]
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.stringArray(forKey: Self.key) ?? []
    }

    public func add(_ keyword: String) {
        let k = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        save(Self.adding(k, to: items))
    }

    public func remove(_ keyword: String) { save(items.filter { $0 != keyword }) }
    public func clear() { save([]) }

    private func save(_ next: [String]) {
        items = next
        defaults.set(next, forKey: Self.key)
    }

    /// 纯函数，方便单测：放到最前、去重、截到 20 条。
    public nonisolated static func adding(_ keyword: String, to list: [String], limit: Int = limit) -> [String] {
        Array(([keyword] + list.filter { $0 != keyword }).prefix(limit))
    }
}
