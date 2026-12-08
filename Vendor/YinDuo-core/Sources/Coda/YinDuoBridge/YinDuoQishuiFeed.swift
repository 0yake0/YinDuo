// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: Qishui recommendation feed (scenes + endless continuation).
import Foundation

/// A Qishui listening scene ("默认推荐", "熟悉模式", "新鲜模式", plus server scenes).
public struct YDScene: Identifiable, Hashable, Sendable {
    public var id: String { scene.id }
    public var title: String { scene.title }
    let scene: QishuiListeningScene
}

/// Opaque continuation token for a feed; pass it back to load the next batch.
public struct YDFeedCursor: Sendable {
    var state: QishuiFeedState
    public var hasMore: Bool { state.hasMore }
}

extension QishuiListeningScene: @unchecked Sendable {}
extension QishuiFeedState: @unchecked Sendable {}

extension YDQishui {
    public static let defaultScene = YDScene(scene: .defaultRecommendation)

    public func scenes() async throws -> [YDScene] {
        try await QishuiMusicAPI.shared.listeningScenes().map { YDScene(scene: $0) }
    }

    /// Start a fresh feed for a scene.
    public func startFeed(_ scene: YDScene) -> YDFeedCursor {
        YDFeedCursor(state: QishuiMusicAPI.shared.feedState(.scene(scene.scene)))
    }

    /// Next batch of recommended songs, skipping track IDs already queued.
    public func nextFeed(_ cursor: YDFeedCursor, excluding trackIDs: Set<String>) async throws -> (songs: [YDSong], cursor: YDFeedCursor) {
        let page = try await QishuiMusicAPI.shared.continueFeed(cursor.state, excluding: trackIDs, played: [])
        return (page.songs.compactMap(Self.song), YDFeedCursor(state: page.state))
    }

    static func song(_ song: ProviderSong) -> YDSong? {
        guard let track = song.qishui?.trackID, !track.isEmpty else { return nil }
        return YDSong(id: "qishui:" + track, provider: "qishui", trackID: track, title: song.name,
                      artist: song.artists, album: song.album, coverURL: song.coverURL, duration: song.duration)
    }
}
