import CodaCore
import SwiftUI

// 聚合④：播放源音质优先 + 专辑卡「当前来源 ›」+ 换源面板 + 红心同步。
// 规则：点歌时并发问已登录各平台这首的最高可播音质，取最高档；同档按「我的 › 平台顺序」；
// 最多等 2.5s，超时用已拿到的最好的；播不了自动换下一家。门面在 YinDuoBridge/YDAggSource.swift。

/// 点歌分发 + 当前来源 + 手动换源 + 红心同步状态。Song.swift 只在两处调它：取音频（prepare）、点红心（toggleLike）。
@MainActor
final class AggPlayback: ObservableObject {
    static let shared = AggPlayback()

    struct Using: Equatable { let platform: String; let tier: Int }
    enum LikeState: Equatable { case syncing, ok, missing, failed(String) }

    /// song.id → 实际在用的平台（及探测到的档）。
    @Published private(set) var using: [String: Using] = [:]
    /// song.id → 手动指定的平台（只对这一首生效）。
    @Published private(set) var manual: [String: String] = [:]
    /// song.id → 平台 → 红心同步状态。
    @Published private(set) var likes: [String: [String: LikeState]] = [:]
    @Published private(set) var likeTarget: [String: Bool] = [:]

    /// 多平台聚合界面开关（同 AlbumCard / MusicPanel 的 @AppStorage("aggUI")，默认开）。关了回到原来的按平台直取。
    static var enabled: Bool { UserDefaults.standard.object(forKey: "aggUI") as? Bool ?? true }

    private var source: YDAggSource { .shared }

    // MARK: 点歌分发

    /// 取这首的音频：手动指定 > 音质最高（同档按平台顺序）> 歌曲自己的平台；一家放不了换下一家。
    static func load(_ song: YDSong) async throws -> NowSong {
        guard enabled else { return try await PlatformSources.load(song) }
        return try await shared.load(song)
    }

    private func load(_ song: YDSong) async throws -> NowSong {
        // 已下载 = 最高优先（手动换源时除外），断网也能放。
        if manual[song.id] == nil, let now = await PlatformSources.local(song) {
            using[song.id] = Using(platform: "local", tier: 5)
            return now
        }
        // 秒开缓存：放过的歌落在本地，离线下载之后、联网之前先用它。手动换源 / 换音质时不走。
        if manual[song.id] == nil, let now = WarmCache.shared.nowSong(song) {
            using[song.id] = Using(platform: "cache", tier: 5)
            return now
        }
        source.tierCap["qishui"] = Self.qishuiCap
        let offline = YDAggOffline.shared
        let off = offline.offReason(song)   // 本家已退出 / 关掉
        let ranked = await source.bestSource(song)
        // 只试亮着的平台：手动 > 音质最高（同档按平台顺序）> 本家（亮着才兜底）。退出的平台不再当音源。
        let lit = YDAggCore.shared.platforms
        let order = YDAggPlayability.tries(own: song.provider, lit: lit, aggregate: YDAggCore.allPlatforms,
                                           ranked: ranked.map { (platform: $0.platform, playable: $0.playable) },
                                           manual: manual[song.id])
        var tries: [(platform: String, song: YDSong, tier: Int)] = []
        for p in order {
            if p == song.provider { tries.append((p, song, 0)); continue }
            if let v = ranked.first(where: { $0.platform == p }), let s = v.song { tries.append((p, s, source.effectiveTier(v))) }
        }
        if let off, tries.isEmpty {
            let why: String
            if case .blocked(let w) = offline.state(song) { why = w }   // 探测已定论（别家没有 / 别家也放不了）
            else { why = lit.isEmpty ? off : "\(off)，别家没有这首" }
            offline.markBlocked(song.id, why)
            throw YDAggUnavailable(reason: why)
        }
        var lastError: Error = YDError.unavailable
        // 最近卡过 / 放不了的平台排到最后（手动指定的不动）
        if manual[song.id] == nil {
            let bad = penalty.filter { Date().timeIntervalSince($0.value) < Self.penaltyWindow }
            let good = tries.filter { bad[$0.platform] == nil }
            tries = good + tries.filter { bad[$0.platform] != nil }
        }
        for (k, t) in tries.enumerated() {
            try Task.checkCancellation()
            let t0 = Date()
            do {
                // 每家限时：地址拿到了但下不动（线路卡 / CDN 不回）的，到点换下一家；最后一家不限时
                let last = k == tries.count - 1
                let now = last ? try await PlatformSources.load(t.song)
                               : try await Self.bounded(Self.tryTimeout) { try await PlatformSources.load(t.song) }
                PlayLog.write(song, platform: t.platform, seconds: Date().timeIntervalSince(t0), result: "ok")
                penalty[t.platform] = nil
                using[song.id] = Using(platform: t.platform, tier: t.tier)
                if off != nil { offline.markRerouted(song.id, t.platform) }
                return now
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                penalty[t.platform] = Date()
                PlayLog.write(song, platform: t.platform, seconds: Date().timeIntervalSince(t0),
                              result: error is AggTryTimeout ? "超时" : "失败 \(error.localizedDescription)")
            }
        }
        if let off {
            let why = "\(off)，别家也放不了：\(lastError.localizedDescription)"
            offline.markBlocked(song.id, why)
            throw YDAggUnavailable(reason: why)
        }
        throw lastError
    }

    /// 一家最多等多久（取地址 + 下整首）
    static let tryTimeout: Double = 15
    /// 卡过 / 放不了的平台多久内排到最后
    static let penaltyWindow: Double = 10 * 60
    private var penalty: [String: Date] = [:]

    private static func bounded<T>(_ s: Double, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: Box<T>.self) { g in
            g.addTask { @MainActor in Box(try await work()) }
            g.addTask { try await Task.sleep(for: .seconds(s)); throw AggTryTimeout() }
            defer { g.cancelAll() }
            guard let v = try await g.next() else { throw AggTryTimeout() }
            return v.value
        }
    }
    private struct Box<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

    /// 汽水默认只取极高 320k（起播快）；开了「高音质」或点名档位才到无损 / Hi-Res。
    private static var qishuiCap: Int {
        let gear = UserDefaults.standard.string(forKey: "qishuiGear") ?? ""
        if !gear.isEmpty { return 4 }
        return UserDefaults.standard.bool(forKey: "qishuiHQ") ? 4 : 2
    }

    func platform(of song: YDSong) -> String { using[song.id]?.platform ?? song.provider }

    /// 平台退出 / 关掉：手动指定到它的作废（回自动选源）；「正在用它」的记录也清掉，换源面板不再显示它在用。
    func dropUnlit(_ lit: [String]) {
        let ok = { YDAggPlayability.usable($0, lit: lit, aggregate: YDAggCore.allPlatforms) || $0 == "local" || $0 == "cache" }
        let m = manual.filter { ok($0.value) }
        if m.count != manual.count { manual = m }
        let u = using.filter { ok($0.value.platform) }
        if u.count != using.count { using = u }
    }

    /// 换源面板点「切换」：记下手动平台，接着当前进度重取。
    func switchTo(_ platform: String, player: SongPlayer) {
        guard let song = player.current else { return }
        manual[song.id] = platform
        player.reloadCurrentQuality()
    }

    func restoreAuto(player: SongPlayer) {
        guard let song = player.current, manual[song.id] != nil else { return }
        manual[song.id] = nil
        player.reloadCurrentQuality()
    }

    // MARK: 红心同步

    /// 同步到所有已登录平台；全部失败才抛错（Song.toggleLike 据此回滚红心）。
    func like(_ song: YDSong, liked: Bool) async throws {
        guard Self.enabled else {
            if song.provider == "qishui" { try await YDQishui.shared.setLiked(song, liked: liked) }
            else { try await YDPlatforms.shared.setLiked(song, liked: liked, on: song.provider) }
            return
        }
        let ps = YDAggCore.shared.platforms
        let result = await sync(song, liked: liked, on: ps)
        if result.ok.isEmpty, let first = result.failed.first {
            throw YDPlatformError.unavailable("\(PlatformBrand.name(first.key))：\(first.value)")
        }
        if result.ok.isEmpty, result.failed.isEmpty, !result.missing.isEmpty {
            throw YDPlatformError.unavailable("已登录的平台都没有这首")
        }
    }

    /// 只重试失败的那几家。
    func retry(_ song: YDSong, platforms: [String]? = nil) {
        guard let liked = likeTarget[song.id] else { return }
        let failed = platforms ?? (likes[song.id] ?? [:]).compactMap { if case .failed = $0.value { $0.key } else { nil } }
        guard !failed.isEmpty else { return }
        Task { _ = await sync(song, liked: liked, on: failed) }
    }

    private func sync(_ song: YDSong, liked: Bool, on ps: [String]) async -> YDLikeSync {
        if likeTarget[song.id] != liked { likes[song.id] = [:] }
        likeTarget[song.id] = liked
        for p in ps { likes[song.id, default: [:]][p] = .syncing }
        let result = await source.like(song, liked: liked, on: ps)
        guard likeTarget[song.id] == liked else { return result }
        for p in result.ok { likes[song.id, default: [:]][p] = .ok }
        for p in result.missing { likes[song.id, default: [:]][p] = .missing }
        for (p, why) in result.failed { likes[song.id, default: [:]][p] = .failed(why) }
        return result
    }

    func likeCounts(_ songID: String) -> (ok: Int, failed: Int, syncing: Int, missing: Int) {
        let v = (likes[songID] ?? [:]).values
        let failed = v.filter { if case .failed = $0 { true } else { false } }.count
        return (v.filter { $0 == .ok }.count, failed, v.filter { $0 == .syncing }.count, v.filter { $0 == .missing }.count)
    }
}

// MARK: - 专辑卡「当前来源：QQ · Hi-Res ›」

struct AggSourceEntry: View {
    @ObservedObject var player: SongPlayer
    @ObservedObject private var agg = AggPlayback.shared
    @State private var open = AggDebug.screen == "source"

    var body: some View {
        HStack(spacing: 8) {
            Button { open = true } label: { sourceLabel }.buttonStyle(.plain)
            Spacer(minLength: 4)
            likeStatus
            if let song = player.current { AggDownloadButton(song: song) }   // 单曲下载（AggDownload.swift）
        }
        .font(.system(size: 13))
        .sheet(isPresented: $open) { AggSourceSheet(player: player) }
    }

    private var sourceLabel: some View {
        HStack(spacing: 6) {
            Text("当前来源").foregroundStyle(.white.opacity(0.5))
            if let song = player.current {
                let p = agg.platform(of: song)
                Circle().fill(PlatformBrand.color(p)).frame(width: 7, height: 7)
                Text(AggSourceText.short(p)).foregroundStyle(.white.opacity(0.9))
                if let q = AggSourceText.tier(player.qualityLabel) { Text("· \(q)").foregroundStyle(.white.opacity(0.9)) }
                if agg.manual[song.id] != nil { Text("手动").font(.system(size: 10, weight: .bold)).foregroundStyle(.cyan) }
            } else {
                Text("—").foregroundStyle(.white.opacity(0.6))
            }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
        }
        .lineLimit(1)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var likeStatus: some View {
        if let song = player.current, agg.likeTarget[song.id] != nil {
            let c = agg.likeCounts(song.id)
            let liked = agg.likeTarget[song.id] == true
            Button {
                if c.failed > 0 { agg.retry(song) } else { open = true }
            } label: {
                HStack(spacing: 4) {
                    if c.syncing > 0 {
                        ProgressView().controlSize(.mini).tint(.white)
                        Text("同步中 \(c.ok)/\(c.ok + c.failed + c.syncing + c.missing)").foregroundStyle(.white.opacity(0.7))
                    } else {
                        Image(systemName: liked ? "heart.fill" : "heart.slash").foregroundStyle(liked ? .pink : .white.opacity(0.6))
                        Text(YDAggSource.likeSummary(ok: c.ok, failed: c.failed, missing: c.missing, liked: liked))
                            .foregroundStyle(c.failed > 0 ? .red : .white.opacity(0.75))
                        if c.failed > 0 { Text("重试").fontWeight(.semibold).foregroundStyle(.red) }
                    }
                }
                .font(.system(size: 12)).lineLimit(1)
            }
            .buttonStyle(.plain)
        }
    }
}

enum AggSourceText {
    /// 「QQ音乐」→「QQ」，「网易云音乐」→「网易云」。
    static func short(_ p: String) -> String {
        let n = PlatformBrand.name(p)
        return n.hasSuffix("音乐") ? String(n.dropLast(2)) : n
    }

    /// 实际文件音质「Hi-Res 24bit/96k」→「Hi-Res」，「极高 320k」→「极高」。
    static func tier(_ label: String) -> String? {
        let first = label.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? nil : first
    }
}

// MARK: - 换源面板

struct AggSourceSheet: View {
    @ObservedObject var player: SongPlayer
    @ObservedObject private var agg = AggPlayback.shared
    @ObservedObject private var source = YDAggSource.shared
    @ObservedObject private var core = YDAggCore.shared

    var body: some View {
        ScrollView {
            if let song = player.current { content(song) } else {
                Text("还没有在放的歌").foregroundStyle(.secondary).padding(40)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
        .preferredColorScheme(.dark)
        .task(id: player.current?.id) { if let s = player.current { source.probe(s) } }
    }

    @ViewBuilder private func content(_ song: YDSong) -> some View {
        let rows = source.ranked(song.id)
        let waiting = source.probing[song.id] ?? []
        let usingP = agg.platform(of: song)
        let best = rows.first(where: \.playable)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("换源").font(.system(size: 20, weight: .bold))
                Text("\(song.title) · \(song.artist)").font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if agg.manual[song.id] != nil {
                    Button("恢复自动") { agg.restoreAuto(player: player) }
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.cyan)
                }
            }
            .padding(.bottom, 4)
            Text(subtitle(rows: rows, waiting: waiting.count)).font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.bottom, 12)
            VStack(spacing: 0) {
                let all = rows.map(\.platform) + source.platforms(for: song).filter { p in waiting.contains(p) && !rows.contains { $0.platform == p } }
                ForEach(Array(all.enumerated()), id: \.element) { i, p in
                    if let v = rows.first(where: { $0.platform == p }) {
                        row(v, using: usingP == p, isBest: best?.platform == p)
                    } else {
                        pendingRow(p)
                    }
                    if i < all.count - 1 { Divider().overlay(.white.opacity(0.1)).padding(.leading, 34) }
                }
            }
            .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
            Text(footer(song, best: best, rows: rows)).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 12)
            likeSection(song)
        }
        .padding(20)
    }

    private func subtitle(rows: [YDSourceVersion], waiting: Int) -> String {
        let n = rows.filter(\.playable).count
        if waiting > 0 { return "正在问 \(waiting) 个平台…  已有 \(n) 家能放" }
        return n > 0 ? "\(n) 个平台能放这首，各家能给的最高音质：" : "已登录的平台都放不了这首"
    }

    private func row(_ v: YDSourceVersion, using: Bool, isBest: Bool) -> some View {
        let tier = source.effectiveTier(v)
        return HStack(spacing: 10) {
            Circle().fill(PlatformBrand.color(v.platform)).frame(width: 10, height: 10).opacity(v.playable ? 1 : 0.4)
            Text(PlatformBrand.name(v.platform)).font(.system(size: 15, weight: .semibold)).opacity(v.playable ? 1 : 0.55)
            if v.playable {
                Text(YDAggSource.label(tier)).font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(tier >= 4 ? Color.yellow.opacity(0.25) : tier == 3 ? Color.cyan.opacity(0.22) : .white.opacity(0.12)))
                if isBest { Text("最高").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary) }
            } else {
                Text(v.reason ?? "放不了").font(.system(size: 12)).foregroundStyle(.red.opacity(0.85)).lineLimit(1)
            }
            Spacer(minLength: 6)
            if using {
                Label("正在用", systemImage: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.cyan)
            } else if v.playable {
                Button { agg.switchTo(v.platform, player: player) } label: {
                    Text("切换").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 14).frame(height: 30)
                        .liquidGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).frame(height: 52)
    }

    private func pendingRow(_ p: String) -> some View {
        HStack(spacing: 10) {
            Circle().fill(PlatformBrand.color(p)).frame(width: 10, height: 10).opacity(0.5)
            Text(PlatformBrand.name(p)).font(.system(size: 15, weight: .semibold)).opacity(0.6)
            Spacer()
            ProgressView().controlSize(.small)
        }
        .padding(.horizontal, 14).frame(height: 52)
    }

    private func footer(_ song: YDSong, best: YDSourceVersion?, rows: [YDSourceVersion]) -> String {
        let off = core.order.filter { !core.isLoggedIn($0) }.map(AggSourceText.short)
        var t = ""
        if let best {
            t = "自动：按「最高音质优先」选 \(AggSourceText.short(best.platform))（\(YDAggSource.label(source.effectiveTier(best)))），同档按「我的 › 平台顺序」。放不了自动换下一家。"
            if rows.contains(where: { $0.platform == "qishui" && $0.tier > source.effectiveTier($0) }) {
                t += "汽水默认取极高（起播快），开「高音质」后按无损 / Hi-Res 算。"
            }
        }
        t += "手动切换只对这一首生效。"
        if !off.isEmpty { t += "未登录：\(off.joined(separator: "、"))。" }
        return t
    }

    // MARK: 红心同步

    @ViewBuilder private func likeSection(_ song: YDSong) -> some View {
        let states = agg.likes[song.id] ?? [:]
        if let liked = agg.likeTarget[song.id], !states.isEmpty {
            let c = agg.likeCounts(song.id)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: liked ? "heart.fill" : "heart.slash").foregroundStyle(liked ? .pink : .secondary)
                    Text(c.syncing > 0 ? "红心同步中…" : YDAggSource.likeSummary(ok: c.ok, failed: c.failed, missing: c.missing, liked: liked))
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(c.failed > 0 && c.syncing == 0 ? .red : .primary)
                    Spacer()
                    if c.failed > 0, c.syncing == 0 {
                        Button("全部重试") { agg.retry(song) }.font(.system(size: 13, weight: .semibold)).foregroundStyle(.red)
                    }
                }
                VStack(spacing: 0) {
                    let ps = core.order.filter { states[$0] != nil }
                    ForEach(Array(ps.enumerated()), id: \.element) { i, p in
                        likeRow(song, p, states[p] ?? .syncing, liked: liked)
                        if i < ps.count - 1 { Divider().overlay(.white.opacity(0.1)).padding(.leading, 34) }
                    }
                }
                .liquidGlass(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .padding(.top, 20)
        }
    }

    @ViewBuilder private func likeRow(_ song: YDSong, _ p: String, _ s: AggPlayback.LikeState, liked: Bool) -> some View {
        HStack(spacing: 10) {
            Circle().fill(PlatformBrand.color(p)).frame(width: 10, height: 10)
            Text(PlatformBrand.name(p)).font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 6)
            switch s {
            case .syncing: ProgressView().controlSize(.small)
            case .ok: Label(liked ? "已同步" : "已取消", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(.green)
            case .missing: Text("该平台没有这首，不用同步").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            case .failed(let why):
                Text(why).font(.system(size: 12)).foregroundStyle(.red).lineLimit(1)
                Button { agg.retry(song, platforms: [p]) } label: {
                    Text("重试").font(.system(size: 13, weight: .semibold)).foregroundStyle(.red)
                        .padding(.horizontal, 12).frame(height: 28).liquidGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).frame(height: 46)
    }
}

struct AggTryTimeout: LocalizedError { var errorDescription: String? { "这家太慢，换下一家" } }

/// 播放取源日志：Documents/play.log，一行一次尝试（时间 · 歌 · 平台 · 耗时 · 结果），超 200KB 砍掉前一半。
/// 用来查「切歌慢 / 放不了」到底是哪家、是超时还是报错。
enum PlayLog {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("play.log")
    static func write(_ song: YDSong, platform: String, seconds: Double, result: String) {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) \(song.title) - \(song.artist) [\(song.provider)→\(platform)] \(String(format: "%.1f", seconds))s \(result)\n"
        var data = (try? Data(contentsOf: url)) ?? Data()
        if data.count > 200_000 { data = data.suffix(100_000) }
        data.append(Data(line.utf8))
        try? data.write(to: url)
    }
}
