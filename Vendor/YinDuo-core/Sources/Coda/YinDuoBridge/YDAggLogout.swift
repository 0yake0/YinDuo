import Combine
import Foundation

// 音多 bug：退出某平台后，聚合仍把它当音源 → 一直跳歌。
// 规则（本文件定，Song.swift / AggSourceSheet / 各列表行只调这里）：
// - 「亮着」= 已登录且开启（YDAggCore.platforms）。只有亮着的平台能当音源；歌自己的平台灭了也不例外。
// - 本家灭了：去亮着的平台找同一首；找到 → 改用它（界面提示「改用 X」）；找不到 → 置灰注明原因，不进播放队列。
// - 播放中取源失败：跳过已知放不了的，直接到下一首能放的；连续失败到上限就停下说明原因，不一首首地跳。
// - 平台重新亮起：所有判定清空重来。

// PURE BEGIN（scripts/test-agg-logout.sh 原样抽出来编译单测：只用 Foundation，别引用别的类型）

/// 一首歌在当前登录状态下的样子（行置灰 / 进不进队列 / 跳不跳都看它）。
public enum YDAggRowState: Hashable, Sendable {
    /// 本家亮着（或已下载 / 不是聚合平台的歌）：照常。
    case normal
    /// 本家灭了，改用这家放。
    case rerouted(String)
    /// 本家灭了，还没查别家（原因，如「汽水未登录」）。置灰，点了会去别家找。
    case offUnknown(String)
    /// 本家灭了，亮着的平台也都没有 / 放不了（原因）。置灰，不进队列。
    case blocked(String)
    /// 已下载的歌，来源平台退出 / 关掉了：本地文件照放，只标「来源已退出」（离线文件不删）。
    case localOnly(String)

    public var isGrey: Bool {
        switch self {
        case .normal, .rerouted, .localOnly: return false
        case .offUnknown, .blocked: return true
        }
    }

    /// 已下载、来源已退出：本地照放。
    public var isLocalOnly: Bool { if case .localOnly = self { return true } else { return false } }

    /// 行上的小字。
    public var note: String? {
        switch self {
        case .normal: return nil
        case .rerouted(let name): return "改用\(name)"
        case .offUnknown(let why), .blocked(let why): return why
        case .localOnly(let why): return why
        }
    }
}

/// 播放失败后下一步。
public enum YDAggSkipDecision: Equatable, Sendable {
    /// 去第 i 首（已跳过判死的）。
    case next(Int)
    /// 连续失败到上限：停下，不再往下跳。
    case stop
    /// 后面没有能放的了。
    case end
}

public enum YDAggPlayability {
    /// 连续几首放不了就停（不再一首首往下跳）。
    public static let maxFailStreak = 3

    /// 本家灭了的原因：登着但被关掉 =「已关闭」，否则「未登录」。
    public static func offReason(name: String, loggedIn: Bool) -> String {
        loggedIn ? "\(name)已关闭" : "\(name)未登录"
    }

    /// 已下载、来源平台已退出的歌行上那句。
    public static let localNote = "来源已退出"

    /// 平台能不能当音源：聚合平台要亮着；不是聚合平台的（本地 / 演示）不受登录影响。
    public static func usable(_ platform: String, lit: [String], aggregate: [String]) -> Bool {
        lit.contains(platform) || !aggregate.contains(platform)
    }

    /// 行状态。`probed` = 别家探测结果（平台, 能否放, 找没找到这首）；nil = 还没查完。`blocked` / `rerouted` = 播放时已经下的结论（优先）。
    public static func rowState(own: String, ownName: String, ownLoggedIn: Bool, lit: [String], aggregate: [String],
                                downloaded: Bool, blocked: String?, rerouted: String?,
                                probed: [(platform: String, playable: Bool, listed: Bool)]?, name: (String) -> String) -> YDAggRowState {
        if usable(own, lit: lit, aggregate: aggregate) { return .normal }
        if downloaded { return .localOnly(localNote) }
        if let rerouted, lit.contains(rerouted) { return .rerouted(name(rerouted)) }
        let why = offReason(name: ownName, loggedIn: ownLoggedIn)
        if let blocked { return .blocked(blocked) }
        if lit.isEmpty { return .blocked(why) }   // 一家都没亮：没有别家可找
        guard let probed else { return .offUnknown(why) }
        let mine = probed.filter { p in lit.contains(p.platform) }
        if let alt = lit.first(where: { p in mine.contains { $0.platform == p && $0.playable } }) { return .rerouted(name(alt)) }
        return .blocked(mine.contains(where: \.listed) ? "\(why)，别家也放不了" : "\(why)，别家没有这首")
    }

    /// 取源顺序（平台）：手动指定（亮着才算）→ 探测排好序的可播平台（只要亮着的）→ 本家（亮着才兜底）。
    /// `ranked` 已按「可播 → 音质 → 平台顺序」排好。返回空 = 一家都不能试。
    public static func tries(own: String, lit: [String], aggregate: [String],
                             ranked: [(platform: String, playable: Bool)], manual: String?) -> [String] {
        var out: [String] = []
        func add(_ p: String) { if usable(p, lit: lit, aggregate: aggregate), !out.contains(p) { out.append(p) } }
        if let manual, ranked.contains(where: { $0.platform == manual }) { add(manual) }
        for v in ranked where v.playable { add(v.platform) }
        add(own)
        return out
    }

    /// 第 i 首之后第一首没被判死的；没有 = nil。
    public static func nextIndex(after i: Int, count: Int, blocked: (Int) -> Bool) -> Int? {
        guard i + 1 < count else { return nil }
        return (i + 1 ..< count).first { !blocked($0) }
    }

    /// 第 i 首放不了（streak = 算上这首的连续失败次数）：到上限就停；否则跳到下一首能放的。
    public static func afterFailure(at i: Int, count: Int, streak: Int, blocked: (Int) -> Bool) -> YDAggSkipDecision {
        if streak >= maxFailStreak { return .stop }
        return nextIndex(after: i, count: count, blocked: blocked).map(YDAggSkipDecision.next) ?? .end
    }

    /// 放一组歌：判死的不进队列。返回留下的下标和新的起点；点的那首本身判死 = nil（不放，给提示）。
    public static func keepInQueue(_ states: [YDAggRowState], start: Int) -> (indices: [Int], start: Int)? {
        guard states.indices.contains(start) else { return nil }
        if case .blocked = states[start] { return nil }
        let kept = states.indices.filter { if case .blocked = states[$0] { return false } else { return true } }
        guard let at = kept.firstIndex(of: start) else { return nil }
        return (kept, at)
    }

    /// 退出后整理待播队列：正在放的那首（current）不动；判死的（别家也没有）移出；
    /// 其余留下，播放时按 tries() 换到亮着的平台。返回留下的下标和 current 的新位置。
    public static func pruneQueue(_ states: [YDAggRowState], current: Int) -> (indices: [Int], current: Int) {
        let kept = states.indices.filter { i in
            if i == current { return true }
            if case .blocked = states[i] { return false }
            return true
        }
        return (kept, kept.firstIndex(of: current) ?? 0)
    }
}

// PURE END

/// 取不到源的原因：本家灭了、亮着的平台也没有 / 放不了。Song.swift 据此不再一首首跳。
public struct YDAggUnavailable: LocalizedError, Sendable {
    public let reason: String
    public init(reason: String) { self.reason = reason }
    public var errorDescription: String? { reason }
}

/// 本家灭了的歌：播放 / 探测下的结论（判死 / 改用别家），各列表行观察它置灰。平台亮灭一变就全清。
@MainActor
public final class YDAggOffline: ObservableObject {
    public static let shared = YDAggOffline()

    /// song.id → 放不了的原因。
    @Published public private(set) var blocked: [String: String] = [:]
    /// song.id → 改用的平台 id。
    @Published public private(set) var rerouted: [String: String] = [:]

    /// 自动去别家查的配额（每次平台亮灭重置）：列表一屏几十首，别一口气把每首都搜一遍。
    private static let resolveBudget = 24
    private var budget = resolveBudget
    private var running = 0
    private var waiting: [YDSong] = []
    private var asked: Set<String> = []
    private var bag: Set<AnyCancellable> = []

    private init() {
        YDAggCore.shared.$platforms.dropFirst().removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in self?.reset() } }
            .store(in: &bag)
    }

    private func reset() {
        blocked = [:]; rerouted = [:]
        budget = Self.resolveBudget; waiting = []; asked = []
    }

    public func state(_ song: YDSong) -> YDAggRowState {
        let core = YDAggCore.shared
        let own = song.provider
        guard YDAggCore.allPlatforms.contains(own), !core.platforms.contains(own) else { return .normal }
        let source = YDAggSource.shared
        let done = source.table[song.id] != nil && (source.probing[song.id]?.isEmpty ?? true)
        let probed = done ? (source.table[song.id] ?? [:]).values.map { (platform: $0.platform, playable: $0.playable, listed: $0.song != nil) } : nil
        return YDAggPlayability.rowState(own: own, ownName: Self.short(own), ownLoggedIn: core.isLoggedIn(own),
                                         lit: core.platforms, aggregate: YDAggCore.allPlatforms,
                                         downloaded: YDDownload.shared.isDownloaded(song),
                                         blocked: blocked[song.id], rerouted: rerouted[song.id],
                                         probed: probed, name: Self.short)
    }

    /// 本家灭了的原因（「汽水未登录」/「汽水已关闭」）；本家亮着 = nil。
    public func offReason(_ song: YDSong) -> String? { offReasonFor(song.provider) }

    /// 某平台灭了的原因；亮着 / 不是聚合平台 = nil。
    public func offReasonFor(_ p: String) -> String? {
        let core = YDAggCore.shared
        guard YDAggCore.allPlatforms.contains(p), !core.platforms.contains(p) else { return nil }
        return YDAggPlayability.offReason(name: Self.short(p), loggedIn: core.isLoggedIn(p))
    }

    public func markBlocked(_ songID: String, _ reason: String) {
        rerouted[songID] = nil
        if blocked[songID] != reason { blocked[songID] = reason }
    }

    public func markRerouted(_ songID: String, _ platform: String) {
        blocked[songID] = nil
        if rerouted[songID] != platform { rerouted[songID] = platform }
    }

    /// 探测问完了：本家灭了的歌据此定「改用」还是「判死」。
    func settle(_ song: YDSong) {
        guard offReason(song) != nil, blocked[song.id] == nil else { return }
        switch state(song) {
        case .rerouted:
            let lit = YDAggCore.shared.platforms
            if let p = YDAggSource.shared.ranked(song.id).first(where: { $0.playable && lit.contains($0.platform) })?.platform {
                markRerouted(song.id, p)
            }
        case .blocked(let why): markBlocked(song.id, why)
        default: break
        }
    }

    /// 列表行出现时调：本家灭了、还没查过的，排队去亮着的平台找（最多同时 2 首，有配额）。
    public func resolve(_ song: YDSong) {
        guard case .offUnknown = state(song), asked.insert(song.id).inserted, budget > 0, !YDAggCore.shared.platforms.isEmpty else { return }
        budget -= 1
        waiting.append(song)
        pump()
    }

    private func pump() {
        while running < 2, !waiting.isEmpty {
            let song = waiting.removeFirst()
            running += 1
            Task { @MainActor in
                await YDAggSource.shared.probe(song).value
                self.running -= 1
                self.pump()
            }
        }
    }

    /// 播放时用：这几首里本家灭了、还没定论的，一起去别家查完（并发，最多等 `timeout`），定下「改用 / 判死」。
    /// 一首放不了时先把后面几首查清，判死的一次跳过，不再一首首试。
    public func settleAll(_ songs: [YDSong], timeout: TimeInterval = YDAggSource.offlineTimeout) async {
        let todo = songs.filter { if case .offUnknown = state($0) { return true } else { return false } }
        guard !todo.isEmpty else { return }
        let jobs = todo.map { YDAggSource.shared.probe($0) }
        _ = try? await UnblockResolver.withTimeout(timeout) {
            for job in jobs { await job.value }
        }
    }

    /// 「汽水音乐」→「汽水」。
    nonisolated static func short(_ p: String) -> String {
        switch p {
        case "qishui": "汽水"
        case "netease": "网易云"
        case "qq": "QQ"
        case "kugou": "酷狗"
        case "bodian": "波点"
        default: p
        }
    }
}

extension YDAggCore {
    /// 聚合里的「退出登录」统一走这里：汽水除了清 YDQishui，还要把核心账号表里存的汽水号删掉——
    /// 否则搜索 / 歌手 / 我的 一调 `restoreInactiveSessions()` 就把汽水会话又装回去（QishuiMusicAPI 已登录、YDQishui 未登录，两头不一致）。
    public func logout(_ p: String) async throws {
        if p == "qishui" {
            for item in MusicAccountManager.shared.accounts where item.provider == .qishui {
                try await MusicAccountManager.shared.remove(item)
            }
            try YDQishui.shared.logout()
        } else {
            try await YDPlatforms.shared.logout(p)
        }
    }
}
extension YDAggOffline {
    /// 退出清痕迹：改道 / 判死结论里指向这家的全丢。
    func purgeTraces(_ p: String) {
        rerouted = rerouted.filter { $0.value != p }
        blocked = [:]
        asked = []
    }
}
