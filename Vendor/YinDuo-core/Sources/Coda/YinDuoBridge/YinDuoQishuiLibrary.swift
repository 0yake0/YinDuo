// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: Qishui library pages — playlists, charts, artists, recents.
import Foundation

public struct YDPlaylist: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let coverURL: URL?
    public let trackCount: Int
    let reference: QishuiPlaylistReference?
}

public struct YDArtist: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let coverURL: URL?
}

extension YDQishui {
    static func playlist(_ p: ProviderPlaylist) -> YDPlaylist {
        YDPlaylist(id: "qishui:pl:\(p.id)", name: p.name, coverURL: p.coverURL, trackCount: p.trackCount, reference: p.qishui)
    }

    /// 为你推荐的歌单 / 电台卡片。
    public func recommendedPlaylists(limit: Int = 12) async throws -> [YDPlaylist] {
        try await QishuiMusicAPI.shared.recommendedPlaylists(limit: limit).map(Self.playlist)
    }

    /// 榜单（热歌 / 新歌 / 欧美 / 音乐人）。
    public func charts() async throws -> [YDPlaylist] {
        try await QishuiMusicAPI.shared.charts().map(Self.playlist)
    }

    /// 我的歌单（含「我喜欢」）。
    public func myPlaylists() async throws -> [YDPlaylist] {
        try await QishuiMusicAPI.shared.userPlaylists().map(Self.playlist)
    }

    public func playlistSongs(_ playlist: YDPlaylist) async throws -> [YDSong] {
        if let ref = playlist.reference {
            return try await QishuiMusicAPI.shared.playlistSongs(ref).compactMap(Self.song)
        }
        // Charts carry only a numeric id.
        let id = playlist.id.replacingOccurrences(of: "qishui:pl:", with: "")
        guard let n = Int(id) else { return [] }
        return try await QishuiMusicAPI.shared.chartEntries(id: n).compactMap { Self.song($0.song) }
    }

    public func recentSongs(limit: Int = 50) async throws -> [YDSong] {
        try await QishuiMusicAPI.shared.recentSongPlays(limit: limit).compactMap { Self.song($0.song) }
    }

    public func searchArtists(_ keyword: String, limit: Int = 20) async throws -> [YDArtist] {
        let result = try await QishuiMusicAPI.shared.search(keyword: keyword, type: .artists, limit: limit, offset: 0)
        return result.artists.map { YDArtist(id: $0.id, name: $0.name, coverURL: $0.coverURL) }
    }

    /// 歌手主页：资料 + 热门歌（最多 50 首）。
    public func artist(_ id: String) async throws -> (artist: YDArtist?, songs: [YDSong]) {
        let (meta, songs) = try await QishuiMusicAPI.shared.artistDetail(id)
        return (meta.map { YDArtist(id: $0.id, name: $0.name, coverURL: $0.coverURL) }, songs.compactMap(Self.song))
    }

    public func hotSearchWords() async throws -> [String] {
        try await QishuiMusicAPI.shared.hotSearchWords(limit: 12)
    }

    public func setLiked(_ song: YDSong, liked: Bool) async throws {
        try await QishuiMusicAPI.shared.setLiked(trackID: song.trackID, liked: liked)
    }
}
