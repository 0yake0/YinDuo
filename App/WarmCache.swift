import Foundation
import SwiftUI
import CodaCore

// 秒开缓存：放过 ≥10 秒的歌把音频原样复制到 Library/Caches/WarmCache，
// 连同歌曲字段、歌词、来源平台、封面一起落盘。下次进 App 先从这里起播，不等联网。
// 本地离线下载（YDDownload）不进这里；某家退出登录 = 这家的缓存一起删（YDAggPurge 钩子）。

// WARM PURE BEGIN

/// 一首缓存歌的 json（文件名 = WarmRules.safeName(id) + .json）。
struct WarmEntry: Codable, Equatable {
    var id: String
    var provider: String
    var trackID: String
    var title: String
    var artist: String
    var album: String
    var coverURL: String?
    var duration: Double
    var lrc: String
    var words: String
    var translation: String
    /// 实际出声的平台（AggPlayback.using 记的），退出这家时连带删。
    var platform: String
    /// 音频 / 封面文件名（同目录）。
    var audioFile: String
    var coverFile: String?
    /// 音频 + 封面字节数。
    var bytes: Int64
    /// 最近一次播放（秒，timeIntervalSince1970），LRU 按它排。
    var lastPlayed: Double
}

enum WarmRules {
    static let maxCount = 30
    static let maxBytes: Int64 = 800 * 1024 * 1024
    static let minPlayed: Double = 10
    /// id → 安全文件名：只留字母数字 _ -，再接一段 id 的 FNV-1a 防撞（qishui:1 与 qishui_1 不同名）。
    static func safeName(_ id: String) -> String {
        let clean = String(id.unicodeScalars.map { s -> Character in
            let ok = (s.value < 128) && (CharacterSet.alphanumerics.contains(s) || s == "_" || s == "-")
            return ok ? Character(s) : "_"
        }.prefix(80))
        var h: UInt64 = 0xcbf29ce484222325
        for b in id.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return clean + "-" + String(h, radix: 16)
    }

    /// 这首要不要落缓存：放够 10 秒、不是离线下载、还没缓存过、实际出声的是五家之一（本地 / 缓存 / 演示 / 实测都不算）。
    static func shouldCache(platform: String, played: Double, downloaded: Bool, alreadyCached: Bool,
                            aggregate: [String]) -> Bool {
        guard played >= minPlayed, !downloaded, !alreadyCached else { return false }
        return aggregate.contains(platform)
    }

    /// LRU：新的在前。
    static func sorted(_ e: [WarmEntry]) -> [WarmEntry] {
        e.sorted { $0.lastPlayed != $1.lastPlayed ? $0.lastPlayed > $1.lastPlayed : $0.id < $1.id }
    }

    /// 超出 30 首 / 800MB 从最旧的删起；返回 (留下, 删掉)。
    static func evict(_ entries: [WarmEntry], maxCount: Int = maxCount, maxBytes: Int64 = maxBytes)
        -> (keep: [WarmEntry], drop: [WarmEntry]) {
        var keep: [WarmEntry] = [], drop: [WarmEntry] = []
        var total: Int64 = 0
        for e in sorted(entries) {
            if keep.count < maxCount, total + e.bytes <= maxBytes { keep.append(e); total += e.bytes } else { drop.append(e) }
        }
        return (keep, drop)
    }

    /// 平台 p 退出登录：出声平台或歌曲本家是它的都删。
    static func purge(_ entries: [WarmEntry], platform p: String) -> (keep: [WarmEntry], drop: [WarmEntry]) {
        let hit = { (e: WarmEntry) in e.platform == p || e.provider == p }
        return (entries.filter { !hit($0) }, entries.filter(hit))
    }

    /// 能用的缓存：出声平台还亮着（统一闸门）；本家是聚合平台的也得亮着。
    static func usable(_ entries: [WarmEntry], lit: [String], aggregate: [String]) -> [WarmEntry] {
        entries.filter { e in
            let ok = { (p: String) in lit.contains(p) || !aggregate.contains(p) }
            return ok(e.platform) && ok(e.provider)
        }
    }

    /// 冷启动起播用的那一首：从可用缓存里随机挑，且不挑最近放的那首（只有一首时只能它）。
    /// 其余缓存不再塞进队列——下一首留给推荐流，见 `Song.swift` 的 `startFusionIfIdle()`。
    static func startPick<G: RandomNumberGenerator>(_ entries: [WarmEntry], rng: inout G) -> WarmEntry? {
        let s = sorted(entries)
        guard let last = s.first else { return nil }
        guard s.count > 1 else { return last }
        return Array(s.dropFirst()).shuffled(using: &rng)[0]
    }

    /// 兜底尾巴：推荐流没拉到（没登录 / 断网）时接在后面放，顺序随机、不含已起的这首。
    static func startBackup<G: RandomNumberGenerator>(_ entries: [WarmEntry], excluding id: String,
                                                     rng: inout G) -> [WarmEntry] {
        entries.filter { $0.id != id }.shuffled(using: &rng)
    }

    /// 设置页显示的大小：<10MB 一位小数，其余取整。
    static func mbText(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb < 10 ? String(format: "%.1f MB", mb) : String(format: "%.0f MB", mb)
    }

    /// 推荐流追加：已在队列里的不重复。
    static func appendDistinct(_ queue: [String], _ incoming: [String]) -> [String] {
        var seen = Set(queue), out: [String] = []
        for id in incoming where seen.insert(id).inserted { out.append(id) }
        return out
    }

    /// 推荐流的歌该插在队列的第几位：队里有兜底缓存歌就插在它们前面（且不越过正在放的这首），
    /// 没有就返回 nil（接队尾）。保证「下一首是推荐」，兜底歌只在没有推荐可放时才有机会响。
    static func feedInsertIndex(_ ids: [String], current: Int, backup: Set<String>) -> Int? {
        guard let at = ids.firstIndex(where: { backup.contains($0) }) else { return nil }
        return max(at, current + 1)
    }
}

// WARM PURE END

@MainActor
final class WarmCache: ObservableObject {
    static let shared = WarmCache()
    static let enabledKey = "warmCache"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    @Published private(set) var entries: [WarmEntry] = []
    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.bytes } }
    /// 换音质重取：这一次不走缓存。
    private var bypass: Set<String> = []
    /// 正在落盘的（同一首不重复复制）。
    private var saving: Set<String> = []

    let dir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("WarmCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private init() {
        entries = WarmRules.sorted(loadAll())
        YDAggPurge.shared.addHook { [weak self] p in self?.purge(platform: p) }
    }

    private func loadAll() -> [WarmEntry] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var out: [WarmEntry] = []
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f), let e = try? JSONDecoder().decode(WarmEntry.self, from: d),
                  fm.fileExists(atPath: dir.appendingPathComponent(e.audioFile).path) else { try? fm.removeItem(at: f); continue }
            out.append(e)
        }
        return out
    }

    func contains(_ id: String) -> Bool { entries.contains { $0.id == id } }

    // MARK: 取

    func skipOnce(_ id: String) { bypass.insert(id) }

    /// 命中就给可直接装的 NowSong（并刷新最近播放）；出声平台已灭 / 文件没了 = nil。
    func nowSong(_ song: YDSong) -> NowSong? {
        guard Self.enabled else { return nil }
        if bypass.remove(song.id) != nil { return nil }
        guard let e = WarmRules.usable(entries.filter { $0.id == song.id }, lit: YDAggCore.shared.platforms,
                                       aggregate: YDAggCore.allPlatforms).first else { return nil }
        let audio = dir.appendingPathComponent(e.audioFile)
        guard FileManager.default.fileExists(atPath: audio.path) else { remove([e]); return nil }
        touch(e.id)
        return NowSong(title: e.title, artist: e.artist, coverURL: e.coverFile.map { dir.appendingPathComponent($0) },
                       audio: audio, lrc: e.lrc, words: e.words, translation: e.translation)
    }

    /// 冷启动起播的那一首（随机、避开最近放的那首）；只用亮着的平台的。
    func startPick() -> YDSong? {
        guard Self.enabled else { return nil }
        var rng = SystemRandomNumberGenerator()
        let ok = WarmRules.usable(entries, lit: YDAggCore.shared.platforms, aggregate: YDAggCore.allPlatforms)
        return WarmRules.startPick(ok, rng: &rng).map(Self.song)
    }

    /// 推荐流没拉到时补位的缓存（不含刚起的这首）。
    func startBackup(excluding id: String) -> [YDSong] {
        guard Self.enabled else { return [] }
        var rng = SystemRandomNumberGenerator()
        let ok = WarmRules.usable(entries, lit: YDAggCore.shared.platforms, aggregate: YDAggCore.allPlatforms)
        return WarmRules.startBackup(ok, excluding: id, rng: &rng).map(Self.song)
    }

    static func song(_ e: WarmEntry) -> YDSong {
        YDSong.restored(id: e.id, provider: e.provider, trackID: e.trackID, title: e.title, artist: e.artist,
                        album: e.album, coverURL: e.coverURL.flatMap(URL.init(string:)), duration: e.duration)
    }

    // MARK: 存

    /// 放够 10 秒后调用：原样复制音频（+ 封面）进缓存目录，写 json，再按 LRU 淘汰。
    func remember(_ song: YDSong, now: NowSong, platform: String, played: Double) {
        guard Self.enabled else { return }
        if contains(song.id) { if played >= WarmRules.minPlayed { touch(song.id) }; return }
        guard !saving.contains(song.id),
              WarmRules.shouldCache(platform: platform, played: played, downloaded: YDDownload.shared.isDownloaded(song),
                                    alreadyCached: false, aggregate: YDAggCore.allPlatforms) else { return }
        saving.insert(song.id)
        let name = WarmRules.safeName(song.id), dir = dir
        let src = now.audio, coverSrc = now.coverURL
        let remoteCover = song.coverURL
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let ext = src.pathExtension.isEmpty ? "audio" : src.pathExtension
            let audioName = "\(name).\(ext)"
            let audioDst = dir.appendingPathComponent(audioName)
            try? fm.removeItem(at: audioDst)
            guard (try? fm.copyItem(at: src, to: audioDst)) != nil else {
                await MainActor.run { _ = WarmCache.shared.saving.remove(song.id) }
                return
            }
            var coverName: String?
            let coverDst = dir.appendingPathComponent("\(name).cover")
            try? fm.removeItem(at: coverDst)
            if let c = coverSrc, c.isFileURL, (try? fm.copyItem(at: c, to: coverDst)) != nil {
                coverName = coverDst.lastPathComponent
            } else if let c = coverSrc ?? remoteCover, !c.isFileURL,
                      let (d, _) = try? await URLSession.shared.data(from: c), (try? d.write(to: coverDst)) != nil {
                coverName = coverDst.lastPathComponent
            }
            let size = { (u: URL) -> Int64 in ((try? fm.attributesOfItem(atPath: u.path)[.size]) as? NSNumber)?.int64Value ?? 0 }
            let bytes = size(audioDst) + (coverName != nil ? size(coverDst) : 0)
            let e = WarmEntry(id: song.id, provider: song.provider, trackID: song.trackID, title: song.title,
                              artist: song.artist, album: song.album, coverURL: song.coverURL?.absoluteString,
                              duration: song.duration, lrc: now.lrc, words: now.words, translation: now.translation,
                              platform: platform, audioFile: audioName, coverFile: coverName, bytes: bytes,
                              lastPlayed: Date().timeIntervalSince1970)
            if let d = try? JSONEncoder().encode(e) { try? d.write(to: dir.appendingPathComponent("\(name).json"), options: .atomic) }
            await MainActor.run { WarmCache.shared.added(e) }
        }
    }

    private func added(_ e: WarmEntry) {
        saving.remove(e.id)
        // 落盘途中这家退出了：不收
        let lit = YDAggCore.shared.platforms
        if WarmRules.usable([e], lit: lit, aggregate: YDAggCore.allPlatforms).isEmpty || !Self.enabled { deleteFiles([e]); return }
        let r = WarmRules.evict(entries.filter { $0.id != e.id } + [e])
        entries = r.keep
        deleteFiles(r.drop)
    }

    private func touch(_ id: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].lastPlayed = Date().timeIntervalSince1970
        let e = entries[i]
        entries = WarmRules.sorted(entries)
        let url = dir.appendingPathComponent(WarmRules.safeName(e.id) + ".json")
        Task.detached(priority: .utility) { if let d = try? JSONEncoder().encode(e) { try? d.write(to: url, options: .atomic) } }
    }

    // MARK: 删

    func purge(platform p: String) {
        let r = WarmRules.purge(entries, platform: p)
        guard !r.drop.isEmpty else { return }
        remove(r.drop)
    }

    func clearAll() { remove(entries) }

    private func remove(_ drop: [WarmEntry]) {
        let ids = Set(drop.map(\.id))
        entries.removeAll { ids.contains($0.id) }
        deleteFiles(drop)
    }

    private func deleteFiles(_ drop: [WarmEntry]) {
        let fm = FileManager.default
        for e in drop {
            try? fm.removeItem(at: dir.appendingPathComponent(e.audioFile))
            if let c = e.coverFile { try? fm.removeItem(at: dir.appendingPathComponent(c)) }
            try? fm.removeItem(at: dir.appendingPathComponent(WarmRules.safeName(e.id) + ".json"))
        }
    }
}

// MARK: - 设置 → 音乐平台与播放 →「播放」

/// 「秒开缓存」开关 +「已缓存 N 首 · xx MB　清空」。
struct WarmCacheSettingRows: View {
    @AppStorage(WarmCache.enabledKey) private var on = true
    @ObservedObject private var cache = WarmCache.shared

    var body: some View {
        Toggle("秒开缓存", isOn: $on)
        HStack {
            Text("已缓存 \(cache.entries.count) 首 · \(WarmRules.mbText(cache.totalBytes))")
                .foregroundStyle(.secondary)
            Spacer()
            Button("清空", role: .destructive) { cache.clearAll() }
                .disabled(cache.entries.isEmpty)
                .buttonStyle(.borderless)
        }
    }
}
