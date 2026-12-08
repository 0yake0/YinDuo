import Foundation

/// 当前歌曲的详情：作词作曲、互动计数、是否已喜欢、可用音质、分享链接。
public struct YDTrackInfo: Sendable, Equatable {
    public var lyricist: String = ""
    public var composer: String = ""
    public var liked: Bool = false
    public var likeCount: Int = 0
    public var commentCount: Int = 0
    public var shareCount: Int = 0
    /// 平台标注的最高音质，例如「Hi-Res」「无损」「极高」。
    public var bestQuality: String = ""
    public var shareURL: URL?
    /// 高光片段（副歌）起点 / 时长，秒；汽水进度条上的小白点。
    public var chorusStart: Double?
    public var chorusDuration: Double?
    /// 专辑信息（点胶囊封面展开的专辑卡）。
    public var albumName: String = ""
    public var albumCover: URL?
    public var releaseDate: Date?
    public var albumTrackCount: Int = 0
    public var genre: String = ""
    public var playCount: Int = 0
}

/// 一条评论。
public struct YDComment: Sendable, Identifiable, Equatable {
    public let id: Int
    public let nickname: String
    public let avatarURL: URL?
    public let content: String
    public let likeCount: Int
    public let date: Date
}

extension YDQishui {
    /// 读汽水歌曲详情（PC 端 track_v2）。字段不全时留空，不抛错。
    public func trackInfo(_ song: YDSong) async -> YDTrackInfo {
        var info = YDTrackInfo()
        info.shareURL = URL(string: "https://music.douyin.com/qishui/share/track?track_id=\(song.trackID)")
        var body: [String: Any] = [:]
        // 先走 PC 详情（带登录态，有是否已喜欢），不行再走公开的 seo_track。
        for (host, path, query) in [
            (QishuiMusicAPI.Host.pc, "/luna/pc/track_v2", ["track_id": song.trackID, "media_type": "track", "aid": "386088", "device_platform": "web", "channel": "pc_web"]),
            (QishuiMusicAPI.Host.app, "/luna/h5/seo_track", ["track_id": song.trackID, "device_platform": "web"])
        ] {
            do {
                body = try await QishuiMusicAPI.shared.send(host: host, path: path, query: query, cookie: nil, userAgent: Self.browserAgent).0
                break
            } catch {
                continue
            }
        }
        if body.isEmpty { return info }
        if let seo = body["seo_track"] as? [String: Any] { body.merge(seo) { a, _ in a } }
        let track = (body["track"] as? [String: Any]) ?? (body["track_info"] as? [String: Any]) ?? body
        let stats = (track["stats"] as? [String: Any]) ?? (body["stats"] as? [String: Any]) ?? [:]
        let state = (track["state"] as? [String: Any]) ?? (body["state"] as? [String: Any]) ?? [:]
        func int(_ any: Any?) -> Int { (any as? NSNumber)?.intValue ?? Int("\(any ?? "")") ?? 0 }
        func str(_ any: Any?) -> String { (any as? String) ?? "" }
        info.likeCount = int(stats["collected_count"] ?? stats["count_collected"] ?? stats["digg_count"])
        info.commentCount = int(stats["comment_count"] ?? stats["count_comment"])
        info.shareCount = int(stats["share_count"] ?? stats["count_shared"])
        info.liked = (state["collected"] as? Bool) ?? (track["is_collected"] as? Bool) ?? (body["is_collected"] as? Bool) ?? false
        let credits = (track["song_maker_team"] as? [String: Any]) ?? (track["song_info"] as? [String: Any]) ?? [:]
        info.lyricist = Self.names(credits["lyricists"] ?? credits["lyricist"] ?? track["lyricist"])
        info.composer = Self.names(credits["composers"] ?? credits["composer"] ?? track["composer"])
        if let chorus = track["chorus"] as? [String: Any] {
            let start = Double(int(chorus["start"])) / 1000, dur = Double(int(chorus["duration"])) / 1000
            if start > 0 { info.chorusStart = start; info.chorusDuration = dur > 0 ? dur : nil }
        }
        if let album = track["album"] as? [String: Any] {
            info.albumName = str(album["name"])
            let release = int(album["release_date"])
            if release > 0 { info.releaseDate = Date(timeIntervalSince1970: TimeInterval(release)) }
            info.albumTrackCount = int(album["count_tracks"] ?? album["track_count"])
            if let cover = album["url_cover"] as? [String: Any], let uri = cover["uri"] as? String,
               let host = (cover["urls"] as? [String])?.first {
                info.albumCover = URL(string: host + uri + "~c5_720x720.jpg")
            }
        }
        info.genre = Self.names(track["genre"] ?? track["genres"] ?? track["tags"])
        info.playCount = int(stats["count_played"] ?? stats["play_count"])
        if let label = (track["label_info"] as? [String: Any]).flatMap({ str($0["quality_label"]) }), !label.isEmpty {
            info.bestQuality = label
        }
        return info
    }

    /// 汽水评论（热门 / 最新）。
    public func comments(_ song: YDSong, latest: Bool = false, offset: Int = 0, limit: Int = 20) async throws -> (items: [YDComment], total: Int, more: Bool) {
        let page = try await QishuiMusicAPI.shared.comments(trackID: song.trackID, sort: latest ? .latest : .hot, offset: offset, limit: limit)
        let items = page.comments.map {
            YDComment(id: $0.commentId, nickname: $0.user.nickname, avatarURL: $0.user.avatarUrl.flatMap(URL.init(string:)),
                      content: $0.content, likeCount: $0.likedCount, date: $0.date)
        }
        return (items, page.total ?? items.count, page.more ?? page.hasMore ?? false)
    }

    private static let browserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"

    private static func names(_ any: Any?) -> String {
        if let s = any as? String { return s }
        if let list = any as? [[String: Any]] { return list.compactMap { ($0["name"] as? String) }.joined(separator: " / ") }
        if let list = any as? [String] { return list.joined(separator: " / ") }
        return ""
    }

}
