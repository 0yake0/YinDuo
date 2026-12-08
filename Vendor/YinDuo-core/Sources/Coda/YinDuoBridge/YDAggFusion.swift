import Foundation

/// 今天页「聚合」Tab 的混排货架：把各家首页已拉回来的歌单 / 歌曲货架 / 电台交错合成几排，
/// 不加新接口（唯一例外：汽水模式探索卡补副标题 + 封面主色，走同一个 `/luna/pc/discover/mix`）。

/// 模式探索一张大卡：汽水模式探索 / QQ 电台 / 网易云私人雷达。
public struct YDAggModeCard: Identifiable, Hashable, Sendable {
    public var id: String { list.id }
    public let list: YDAggList
    public var platform: String { list.platform }
    public var title: String { list.name }
    public let desc: String?
    /// 封面主色 "rrggbb"（汽水给；别家 nil，页面用平台色）。
    public let tint: String?
}

extension YDAggToday {
    /// 为你推荐歌单：各家歌单货架（不含汽水电台、QQ 电台），按名次交错、同名去重。
    public var fusionPlaylists: [YDAggList] {
        let lists = blocks.map { b in
            b.shelves.filter { !$0.lists.isEmpty && !$0.id.hasSuffix(":radios") }.flatMap(\.lists)
        }
        return Array(Self.interleave(lists, key: { $0.name.lowercased() }).prefix(30))
    }

    /// 新歌热播：各家歌曲货架（新歌速递 / 近期热播 / 专属好歌 / 偶遇心动 …）交错去重。
    public var fusionSongs: [YDSong] {
        let pools = blocks.map { b -> [YDSong] in
            // 每家先放新歌，再放其余歌曲货架。
            let shelves = b.shelves.filter { $0.lists.isEmpty && !$0.songs.isEmpty }
            let fresh = shelves.filter { $0.id.hasSuffix(":newSongs") }
            return (fresh + shelves.filter { !$0.id.hasSuffix(":newSongs") }).flatMap(\.songs)
        }
        let daily = Set(mergedDaily.map { Self.songKey(title: $0.title, artist: $0.artist) })
        return Array(Self.interleave(pools, key: { Self.songKey(title: $0.title, artist: $0.artist) })
            .filter { !daily.contains(Self.songKey(title: $0.title, artist: $0.artist)) }.prefix(40))
    }

    /// 模式探索：汽水卡在前（带副标题和主色），再交错 QQ 电台、网易云雷达。
    public func fusionModes(_ qishuiStyle: [String: YDAggModeStyle]) -> [YDAggModeCard] {
        var pools: [[YDAggModeCard]] = []
        for b in blocks {
            let radios = b.shelves.filter { $0.id.hasSuffix(":radios") }.flatMap(\.lists)
            let cards = (b.radars + radios).map { l -> YDAggModeCard in
                let s = b.platform == "qishui" ? qishuiStyle[l.name] : nil
                return YDAggModeCard(list: l, desc: s?.desc ?? l.caption, tint: s?.tint)
            }
            if !cards.isEmpty { pools.append(cards) }
        }
        // 汽水整排在前（模式探索本来就是它的），其余两家交错跟在后面。
        let qishui = pools.first { $0.first?.platform == "qishui" } ?? []
        let rest = pools.filter { $0.first?.platform != "qishui" }
        return qishui + Self.interleave(rest, key: { $0.title.lowercased() })
    }
}

public struct YDAggModeStyle: Sendable, Equatable {
    public let desc: String?
    public let tint: String?
}

/// 汽水模式探索卡的副标题 + 主色（上游 `radioCard` 解析时丢了这两样，这里按卡名补回）。
@MainActor
public final class YDAggModeStyles: ObservableObject {
    public static let shared = YDAggModeStyles()
    @Published public private(set) var qishui: [String: YDAggModeStyle] = [:]
    private var loadedAt: Date?
    private var loading = false
    private init() {}

    public func load(force: Bool = false) async {
        guard YDAggCore.shared.isActive("qishui"), !loading else { return }
        if !force, !qishui.isEmpty, let at = loadedAt, Date().timeIntervalSince(at) < 1800 { return }
        loading = true
        defer { loading = false }
        do {
            let body = try await QishuiMusicAPI.shared.request(host: .pc, path: "/luna/pc/discover/mix", query: [
                "aid": "386088", "app_name": "luna_pc", "device_platform": "windows",
                "version_code": "30030000", "region": "cn"
            ], payload: ["block_type": "discover_playlist_mix", "sub_channel_id": -2, "exposure_radio_list": [UInt64]()], cookie: "")
            guard YDAggCore.shared.isActive("qishui") else { return }
            qishui = Self.styles(body["inner_block"] as? [[String: Any]] ?? [])
            loadedAt = Date()
        } catch {
            NSLog("YDAggModeStyles 汽水模式探索没拉到：%@", error.localizedDescription)
        }
    }

    // MARK: 模式卡样式（纯函数，scripts/test-agg-fusion.sh 抽出来单测）
    nonisolated static func styles(_ blocks: [[String: Any]]) -> [String: YDAggModeStyle] {
        var out: [String: YDAggModeStyle] = [:]
        for b in blocks {
            for r in b["resources"] as? [[String: Any]] ?? [] {
                guard let st = r["style"] as? [String: Any], let title = st["title"] as? String, !title.isEmpty,
                      out[title] == nil else { continue }
                let desc = (st["desc"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let color = st["cover_color"] as? [String: Any]
                let rgb = ((color?["dominant_color"] as? [String: Any])?["rgb"] as? String)
                    ?? ((color?["base_five_color"] as? [String: Any])?["rgb"] as? String)
                let tint = rgb.flatMap { $0.count == 6 && UInt32($0, radix: 16) != nil ? $0 : nil }
                out[title] = YDAggModeStyle(desc: desc, tint: tint)
            }
        }
        return out
    }
    // END 模式卡样式

    func purgeTraces(_ p: String) {
        guard p == "qishui" else { return }
        qishui = [:]; loadedAt = nil
    }
}
