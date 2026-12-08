import Combine
import Foundation

/// 音多聚合④：播放源音质优先 / 换源 / 红心同步 的门面。
/// 规则：同一首歌并发问已登录各平台「这首能给的最高可播音质」，取最高档；
/// 同档按 AggregateMode.order（YDAggCore.rank）先后；最多等 2.5s（PlaybackPlatforms.preferenceTimeout），
/// 超时用已拿到的最好的；播不了由调用方按 `bestSource` 给的顺序换下一家。
/// 全部调上游现成件：跨平台匹配 AudioSourceTrackMatcher，音质探测走各家官方 playback（自带降档，
/// 返回实际给的档位），汽水走 playbackQualityOptions，档名用 AudioQualityOption.unifiedTitle。不改上游原文件。

/// 某一平台上的同一首歌：能不能播、最高给到哪一档。
public struct YDSourceVersion: Identifiable, Hashable, Sendable {
    public let platform: String
    /// 该平台上匹配到的那首（已登记，可直接交给 PlatformSources / QishuiSource 播）；没找到 = nil。
    public let song: YDSong?
    /// 0 未知/不可播 · 1 标准 · 2 高品质 · 3 无损 · 4 Hi-Res
    public let tier: Int
    /// 短档名：Hi-Res / 无损 / 高品质 / 标准
    public let quality: String
    /// 平台给的完整档名（统一命名，可能带码率）
    public let detail: String
    public let playable: Bool
    /// 不可播原因（没有这首 / VIP / 仅试听…）
    public let reason: String?
    public var id: String { platform }
}

/// 红心同步结果：成功的平台 + 失败的平台及原因 + 该平台根本没这首（不算失败，不用重试）。
public struct YDLikeSync: Hashable, Sendable {
    public var liked: Bool
    public var ok: [String]
    public var failed: [String: String]
    public var missing: [String]
    public init(liked: Bool, ok: [String] = [], failed: [String: String] = [:], missing: [String] = []) {
        self.liked = liked; self.ok = ok; self.failed = failed; self.missing = missing
    }
}

@MainActor
public final class YDAggSource: ObservableObject {
    public static let shared = YDAggSource()
    /// 自动选源最多等多久（同上游 PlaybackPlatforms.preferenceTimeout = 2.5s）。
    public static var timeout: TimeInterval { PlaybackPlatforms.preferenceTimeout }
    /// 歌自己的平台已退出时，等别家的上限。
    public static let offlineTimeout: TimeInterval = 8
    private static let lifetime: TimeInterval = 10 * 60

    /// song.id → platform → 版本。探测结果陆续写进来，换源面板直接观察它。
    @Published public private(set) var table: [String: [String: YDSourceVersion]] = [:]
    /// song.id → 还在问的平台。
    @Published public private(set) var probing: [String: Set<String>] = [:]
    /// 某平台实际会播到的最高档（如汽水未开「高音质」只取极高 = 2）。排序与显示都按封顶后的档。
    public var tierCap: [String: Int] = [:]

    private var jobs: [String: (date: Date, token: UUID, task: Task<Void, Never>)] = [:]
    private var platformWatch: AnyCancellable?

    private init() {
        // 平台退出 / 关掉 / 重新登录：之前探到的版本全部作废（退出的汽水版本还排第一、10 分钟内一直复用）。
        platformWatch = YDAggCore.shared.$platforms.dropFirst().removeDuplicates()
            .sink { [weak self] _ in Task { @MainActor in self?.invalidateAll() } }
    }

    private func invalidateAll() {
        for job in jobs.values { job.task.cancel() }
        jobs = [:]; table = [:]; probing = [:]
    }

    // MARK: versions：各平台版本 / 音质 / 是否可播

    /// 要问的平台：已登录且开启的（按顺序）；歌自己的平台只有亮着才问（不是聚合平台的歌照旧问本家）。
    /// 退出 / 关掉的平台不再当音源。
    public func platforms(for song: YDSong) -> [String] {
        var ps = YDAggCore.shared.platforms
        if !ps.contains(song.provider), !YDAggCore.allPlatforms.contains(song.provider) { ps.append(song.provider) }
        return ps
    }

    /// 并发问所有平台（不限时），结果陆续写进 `table`。10 分钟内重复调用复用同一次。
    @discardableResult
    public func probe(_ song: YDSong, force: Bool = false) -> Task<Void, Never> {
        if !force, let job = jobs[song.id], Date().timeIntervalSince(job.date) < Self.lifetime { return job.task }
        jobs[song.id]?.task.cancel()
        let ps = platforms(for: song)
        let token = UUID()
        table[song.id] = [:]
        probing[song.id] = Set(ps)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: YDSourceVersion.self) { group in
                for p in ps { group.addTask { await self.probeOne(song, on: p) } }
                for await v in group {
                    guard self.jobs[song.id]?.token == token else { continue }
                    self.table[song.id, default: [:]][v.platform] = v
                    self.probing[song.id]?.remove(v.platform)
                }
            }
            if self.jobs[song.id]?.token == token { YDAggOffline.shared.settle(song) }
        }
        jobs[song.id] = (Date(), token, task)
        return task
    }

    /// 当前已知版本，按「可播 → 音质高 → 平台顺序」排好。
    public func versions(_ song: YDSong) -> [YDSourceVersion] { ranked(song.id) }

    public func ranked(_ songID: String) -> [YDSourceVersion] {
        let core = YDAggCore.shared
        // 只留还亮着的平台（退出 / 关掉的那家哪怕探到过也不算）。
        let vs = (table[songID] ?? [:]).values.filter {
            YDAggPlayability.usable($0.platform, lit: core.platforms, aggregate: YDAggCore.allPlatforms)
        }
        let items: [(platform: String, tier: Int, playable: Bool)] = vs.map {
            (platform: $0.platform, tier: effectiveTier($0), playable: $0.playable)
        }
        let idx = Self.order(items) { core.rank($0) }
        return idx.map { vs[$0] }
    }

    /// 封顶后的档位（显示和排序都用它）。
    public func effectiveTier(_ v: YDSourceVersion) -> Int { min(v.tier, tierCap[v.platform] ?? Int.max) }

    // MARK: bestSource：自动选源

    /// 最多等 `timeout`（默认 2.5s）：超时就用已拿到的结果。返回排好序的版本，第一个可播的就是该播的；
    /// 播不了按顺序换下一家。一个结果都没有 = 空数组（调用方回退到歌曲自己的平台）。
    public func bestSource(_ song: YDSong, timeout: TimeInterval? = nil) async -> [YDSourceVersion] {
        let job = probe(song)
        // 本家灭了就没有「原平台兜底」：多等别家一会儿（找同一首要先搜），否则 2.5s 一到只剩空手 → 跳歌。
        let ownOff = YDAggOffline.shared.offReason(song) != nil
        let wait = timeout ?? (ownOff ? Self.offlineTimeout : Self.timeout)
        _ = try? await UnblockResolver.withTimeout(wait) { await job.value }
        return ranked(song.id)
    }

    // MARK: like：红心同步到所有已登录平台

    /// 点一次同步到 `platforms`（默认所有已登录平台）；各平台并发，返回成功 / 失败明细。
    public func like(_ song: YDSong, liked: Bool, on platforms: [String]? = nil) async -> YDLikeSync {
        let ps = platforms ?? YDAggCore.shared.platforms
        let jobs = ps.map { p in (p, Task { @MainActor in await self.likeOne(song, liked: liked, on: p) }) }
        var out = YDLikeSync(liked: liked)
        for (p, job) in jobs {
            switch await job.value {
            case .ok: out.ok.append(p)
            case .missing: out.missing.append(p)
            case .failed(let why): out.failed[p] = why
            }
        }
        // 上游 Library.likedIDs（「我的 › 喜欢」读它）：有平台改成功就让核心重拉一次。
        if !out.ok.isEmpty, !AggregateMode.shared.libraries.isEmpty {
            Task { await AggregateMode.shared.refresh(force: true) }
        }
        return out
    }

    private enum LikeOne { case ok, missing, failed(String) }

    private func likeOne(_ song: YDSong, liked: Bool, on p: String) async -> LikeOne {
        let target: YDSong
        do { target = try await match(song, on: p) } catch Miss.notFound { return .missing } catch { return .failed(Self.reason(error)) }
        do {
            if p == "qishui" { try await YDQishui.shared.setLiked(target, liked: liked) }
            else { try await YDPlatforms.shared.setLiked(target, liked: liked, on: p) }
            return .ok
        } catch {
            return .failed(Self.reason(error))
        }
    }

    // MARK: 单平台探测

    private enum Miss: LocalizedError {
        case notFound, noStream
        var errorDescription: String? { self == .notFound ? "该平台没有这首" : "没给出可播地址" }
    }

    private func probeOne(_ song: YDSong, on p: String) async -> YDSourceVersion {
        var target: YDSong?
        do {
            let t = try await match(song, on: p)
            target = t
            let (raw, detail) = try await bestTier(t, on: p)
            let tier = Self.tier(raw)
            return .init(platform: p, song: t, tier: tier, quality: Self.label(tier), detail: detail, playable: tier > 0, reason: nil)
        } catch {
            return .init(platform: p, song: target, tier: 0, quality: "—", detail: "", playable: false, reason: Self.reason(error))
        }
    }

    /// 同一首在平台 p 上的版本：自己平台直接用；别家搜「歌名 + 主唱」再用核心匹配器严格比对。
    func match(_ song: YDSong, on p: String) async throws -> YDSong {
        if song.provider == p { return song }
        if let hit = table[song.id]?[p]?.song { return hit }
        let query = UnblockQuery(origin: MusicProvider(rawValue: song.provider) ?? .netease, title: song.title,
                                 artists: Self.artists(song.artist), album: song.album,
                                 durationMS: Int(song.duration * 1000))
        let found = p == "qishui" ? try await YDQishui.shared.search(query.keyword, limit: 10)
                                  : try await YDPlatforms.shared.search(p, query.keyword, limit: 10)
        let candidates = found.map {
            UnblockCandidate(title: $0.title, artist: $0.artist, album: $0.album, durationMS: Int($0.duration * 1000), payload: $0)
        }
        guard let hit = AudioSourceTrackMatcher.best(query, in: candidates) else { throw Miss.notFound }
        return hit
    }

    /// 向平台要最高一档（各家官方接口自带降档，返回的是实际给到的档位）。
    private func bestTier(_ s: YDSong, on p: String) async throws -> (String, String) {
        if p == "qishui" {
            let options = try await QishuiMusicAPI.shared.playbackQualityOptions(trackID: s.trackID, unifiedNames: true)
            guard let best = options.max(by: { Self.tier($0.quality.rawValue) < Self.tier($1.quality.rawValue) }) else { throw Miss.noStream }
            return (best.quality.rawValue, best.title)
        }
        guard let track = YDPlatforms.shared.tracks[s.id] else { throw MusicProviderError.missingTrack }
        switch p {
        case "netease":
            guard let stream = try await NeteaseUnblockSource().resolve(UnblockQuery(track: track), quality: .hires),
                  let q = stream.quality else { throw Miss.noStream }
            return (q.rawValue, stream.title ?? AudioQualityOption.unifiedTitle(quality: q))
        case "qq":
            guard let ps = track.platformSong, let mid = ps.qqMid else { throw MusicProviderError.missingTrack }
            let answer = try await UnblockSessionPool.shared.qqAPI().playback(songmid: mid, mediaMid: ps.qqMediaMid, quality: .hires)
            guard let r = answer.result else { throw (answer.refusal as Error?) ?? Miss.noStream }
            guard let q = r.quality else { throw Miss.noStream }
            return (q.rawValue, AudioQualityOption.unifiedTitle(quality: q))
        case "kugou":
            guard let ps = track.platformSong else { throw MusicProviderError.missingTrack }
            let answer = try await UnblockSessionPool.shared.kugouAPI().playback(song: ps, quality: .hires)
            guard let r = answer.result else { throw (answer.refusal as Error?) ?? Miss.noStream }
            guard let raw = r.quality?.rawValue, let q = AudioQuality(rawValue: raw) else { throw Miss.noStream }
            return (raw, r.title ?? AudioQualityOption.unifiedTitle(quality: q))
        case "bodian":
            guard let ref = track.platformSong?.bodian else { throw MusicProviderError.missingTrack }
            let api = BodianMusicAPI(persistsSession: false)
            if let c = UnblockSessionPool.shared.credentials(for: .bodian) { try api.restore(c) }
            let r = try await api.playback(ref, quality: nil)
            return (r.quality.rawValue, AudioQualityOption.unifiedTitle(quality: r.quality))
        default:
            throw YDPlatformError.unsupported
        }
    }

    private static func reason(_ error: Error) -> String {
        let text = PlaybackFailure.describe(error)
        return text.count > 24 ? String(text.prefix(24)) + "…" : text
    }

    // MARK: 纯函数（scripts/test-agg-source.sh 单测，别依赖别的类型）

    /// 排序：可播在前 → 档位高在前 → 平台顺序靠前在前。返回下标。
    public nonisolated static func order(_ items: [(platform: String, tier: Int, playable: Bool)],
                                         rank: (String) -> Int) -> [Int] {
        items.indices.sorted { a, b in
            let x = items[a], y = items[b]
            if x.playable != y.playable { return x.playable }
            if x.tier != y.tier { return x.tier > y.tier }
            let rx = rank(x.platform), ry = rank(y.platform)
            return rx != ry ? rx < ry : x.platform < y.platform
        }
    }

    /// 上游 AudioQuality.rawValue → 档位（与 AudioQualityOption.unified 同口径：较高并入高品质，网易音效档按 Hi-Res）。
    public nonisolated static func tier(_ raw: String) -> Int {
        switch raw {
        case "standard": 1
        case "higher", "exhigh": 2
        case "lossless": 3
        case "hires", "jyeffect", "sky", "jymaster": 4
        default: 0
        }
    }

    public nonisolated static func label(_ tier: Int) -> String {
        switch tier {
        case 4: "Hi-Res"
        case 3: "无损"
        case 2: "高品质"
        case 1: "标准"
        default: "—"
        }
    }

    /// "周杰伦 / 方文山"、"A、B"、"A&B" → ["周杰伦", "方文山"]
    public nonisolated static func artists(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: "/、&,，;；"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 红心同步一句话：已同步 N 个平台 · M 个失败（没这首的平台不算失败，只在全没有时提一句）。
    public nonisolated static func likeSummary(ok: Int, failed: Int, missing: Int = 0, liked: Bool) -> String {
        let verb = liked ? "已同步" : "已取消"
        if ok == 0, failed == 0 { return missing > 0 ? "已登录的平台都没有这首" : "没有已登录的平台" }
        if ok == 0 { return "\(failed) 个平台都失败了" }
        return failed == 0 ? "\(verb) \(ok) 个平台" : "\(verb) \(ok) 个平台 · \(failed) 个失败"
    }
    // MARK: 纯函数 end
}
