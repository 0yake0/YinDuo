import CodaCore
import Foundation
import SwiftUI

/// 按 song.provider 分发「取音频文件 + 封面 + 基础歌词」。
/// 汽水仍走 QishuiSource；网易云 / QQ / 酷狗 / 波点走核心桥接 YDPlatforms（官方地址自带降档，拿不到自动跨平台）。
/// 拿到的都是本地文件，统一交给 EffectPlayer（汽水音效 → 外放增强 → 均衡器）。
@MainActor
enum PlatformSources {
    static func load(_ song: YDSong) async throws -> NowSong {
        if let now = await local(song) { return now }
        if song.provider == "qishui" { return try await QishuiSource.load(song) }
        async let audio = YDPlatforms.shared.playableFile(song)
        async let lyric = platformLyricBundle(for: song)
        let cover = await platformCacheCover(song.coverURL)
        let l = await lyric
        return NowSong(title: song.title, artist: song.artist, coverURL: cover, audio: try await audio,
                       lrc: l.lrc, words: l.words, translation: l.translation)
    }

    /// 已下载的歌：直接用本地文件（最高优先，断网也能放）；歌词 / 封面最多等 2 秒，取不到不挡播放。
    static func local(_ song: YDSong) async -> NowSong? {
        guard let file = await YDDownload.shared.localFile(song) else { return nil }
        async let lyric = localBounded(PlatformLyricText.empty) { await platformLyricBundle(for: song, deadline: 2) }
        let cover = await localBounded(nil) { await platformCacheCover(song.coverURL) }
        let l = await lyric
        return NowSong(title: song.title, artist: song.artist, coverURL: cover, audio: file,
                       lrc: l.lrc, words: l.words, translation: l.translation)
    }

    /// 本地播放用：网络附带项限时，弱网 / 断网不卡住起播。
    private static func localBounded<T: Sendable>(_ fallback: T, _ work: @escaping @Sendable () async -> T) async -> T {
        await withTaskGroup(of: T?.self) { g in
            g.addTask { await work() }
            g.addTask { try? await Task.sleep(for: .seconds(2)); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first ?? fallback
        }
    }

    /// 统一歌词（逐字 + 翻译）：走核心多源歌词 YDLyrics（网易云 tlyric / QQ 翻译都在这条路上），
    /// 拿不到再退回各家普通 LRC。汽水走 QishuiSource 自己那条，不经过这里。
    static func platformLyricBundle(for song: YDSong, deadline: TimeInterval = 10) async -> PlatformLyricText {
        if PlatformLyricText.useBridge(provider: song.provider, active: YDAggCore.shared.isActive) {
            let b = await YDLyrics.load(song, deadline: deadline)
            if let picked = PlatformLyricText.pick(lrc: b.lrc, words: b.words, translation: b.translation) { return picked }
        }
        return PlatformLyricText(lrc: await platformLyrics(for: song), words: "", translation: "")
    }

    /// 基础歌词：各家普通 LRC。统一歌词卡合并时整体替换这个函数。
    static func platformLyrics(for song: YDSong) async -> String {
        guard YDAggCore.shared.isActive(song.provider) || !YDAggCore.allPlatforms.contains(song.provider) else { return "" }   // 统一闸门
        if song.provider == "qishui" {
            return (try? await YDQishui.shared.lyrics(trackID: song.trackID))?.lrc ?? ""
        }
        return await YDPlatforms.shared.lyric(song)
    }

    /// 封面落到本地（上半屏虚化背景只读本地文件）。
    private static func platformCacheCover(_ url: URL?) async -> URL? {
        guard let url else { return nil }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("cover-\(abs(url.absoluteString.hashValue)).jpg")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        try? data.write(to: dest)
        return dest
    }
}

/// 非汽水平台的歌词三件套 + 选用规则。纯数据，test-lyric-translation.sh 直接编这一段。
struct PlatformLyricText: Sendable, Equatable {
    var lrc: String
    var words: String
    var translation: String
    static let empty = PlatformLyricText(lrc: "", words: "", translation: "")

    /// 走统一歌词的前提（统一闸门）：歌所在平台已登录（本地 / 未知来源不算平台），
    /// 且网易云已登录——翻译主要来自网易云 tlyric，未登录的平台一律不发请求。
    static func useBridge(provider: String, active: (String) -> Bool) -> Bool {
        let own = !["qishui", "netease", "qq", "kugou", "bodian"].contains(provider) || active(provider)
        return own && active("netease")
    }

    /// 桥接结果能用就用（有 LRC 或逐字）；全空 = nil，退回普通 LRC。
    static func pick(lrc: String, words: String, translation: String) -> PlatformLyricText? {
        let blank = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !blank(lrc) || !blank(words) else { return nil }
        return PlatformLyricText(lrc: lrc, words: words, translation: translation)
    }
}

/// 平台元信息：名字 + 品牌色点。纯数据，单测脚本也直接编这一段。
enum PlatformBrand {
    static let order = ["qishui", "netease", "qq", "kugou", "bodian"]

    static func name(_ provider: String) -> String {
        switch provider {
        case "qishui": "汽水音乐"
        case "netease": "网易云音乐"
        case "qq": "QQ音乐"
        case "kugou": "酷狗音乐"
        case "bodian": "波点音乐"
        case "local": "本地下载"
        case "cache": "秒开缓存"
        default: provider
        }
    }

    /// 0xRRGGBB
    static func hex(_ provider: String) -> UInt32 {
        switch provider {
        case "qishui": 0x2BD4C4
        case "netease": 0xE5352B
        case "qq": 0x31C27C
        case "kugou": 0x2CA2F9
        case "bodian": 0xFFC400
        default: 0x9A9A9A
        }
    }

    /// 搜索结果合并：各平台按名次交错（第 1 名们在前），同一 id 去重。
    static func interleave(_ lists: [[YDSong]]) -> [YDSong] {
        var out: [YDSong] = [], seen = Set<String>()
        let longest = lists.map(\.count).max() ?? 0
        for i in 0..<longest {
            for list in lists where i < list.count && seen.insert(list[i].id).inserted { out.append(list[i]) }
        }
        return out
    }
}

extension PlatformBrand {
    static func color(_ provider: String) -> Color {
        let v = hex(provider)
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
