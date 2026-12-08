// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: public surface over CodaCore's internal multi-source lyrics.
// No lyric logic lives here. Fetching, QRC decrypt/normalize, KRC decode,
// matching, instrumental detection and translation alignment are all Coda's
// own `AlternativeLyricsAPI` / `LyricsParser`; this file only converts types.
import Foundation

/// Lyrics for one song, in shapes YinDuo's parser reads directly.
public struct YDLyricBundle: Sendable, Equatable {
    /// Line-timed LRC.
    public let lrc: String
    /// Word timing, YRC shape: `[lineStartMs,lineDurMs](wordStartMs,wordDurMs,0)word…`,
    /// absolute milliseconds. QQ QRC and Kugou KRC arrive already normalized by Coda.
    /// Empty when no source has word timing.
    public let words: String
    /// Translation as LRC, timed to the lines above (Coda aligns it). Empty = none.
    public let translation: String
    /// Winning source id: netease / qqMusic / kugou / qishui / bodian / lrclib; empty = nothing found.
    public let source: String
    /// Human-readable source name, e.g. "QQ 音乐".
    public let sourceName: String
    /// The song is instrumental (no lyric to show).
    public let instrumental: Bool

    public static let empty = YDLyricBundle(lrc: "", words: "", translation: "", source: "",
                                            sourceName: "", instrumental: false)
}

public enum YDLyrics {
    /// Best lyrics for a song from any platform, via Coda's automatic source
    /// ranking (the song's own platform wins by id; others are matched by
    /// title / artist / album / duration; word timing and translations score higher).
    ///
    /// - Parameters:
    ///   - provider: "qishui" / "netease" / "qq" / "kugou" / "bodian"; anything else = match by metadata only.
    ///   - trackID: the platform's id (Qishui track id, Netease numeric id, QQ songmid, Kugou hash, Bodian music id).
    ///   - deadline: seconds to wait before returning the best result found so far.
    ///     Coda keeps resolving in the background and caches the final pick for the next call.
    public static func load(provider: String, trackID: String, title: String, artist: String,
                            album: String = "", duration: TimeInterval,
                            deadline: TimeInterval = 10) async -> YDLyricBundle {
        let track = track(provider: provider, trackID: trackID, title: title, artist: artist,
                          album: album, duration: duration)
        // The song's own platform answers by id, usually fastest. Word timing
        // there is final (automatic ranking would pick it anyway: id match
        // scores 100+), so skip waiting on every other provider.
        var nativeResult: YDLyricBundle?
        if let own = ownSource(provider), !trackID.isEmpty,
           let native = await resolve(track, source: own, deadline: deadline) {
            let result = bundle(native.response, source: native.source)
            if !result.words.isEmpty || result.instrumental { return result }
            nativeResult = result
        }
        guard let selection = await resolve(track, source: .automatic, deadline: deadline) else {
            return nativeResult ?? .empty
        }
        return bundle(selection.response, source: selection.source)
    }

    private static func ownSource(_ provider: String) -> LyricsSource? {
        switch provider.lowercased() {
        case "qishui": return .qishui
        case "netease": return .netease
        case "qq", "qqmusic": return .qqMusic
        case "kugou": return .kugou
        case "bodian": return .bodian
        default: return nil
        }
    }

    public static func load(_ song: YDSong, deadline: TimeInterval = 10) async -> YDLyricBundle {
        await load(provider: song.provider, trackID: song.trackID, title: song.title,
                   artist: song.artist, album: song.album, duration: song.duration, deadline: deadline)
    }

    // MARK: Type conversion

    static func track(provider: String, trackID: String, title: String, artist: String,
                      album: String, duration: TimeInterval) -> Track {
        let artists = LyricsMatching.artists(in: artist).map { ArtistRef(id: 0, name: $0) }
        let albumRef = AlbumRef(id: 0, name: album, picUrl: nil)
        let numericID = Int(trackID) ?? 0
        let source: ProviderSongSource
        var qqMid: String?, kugouHash: String?
        var qishui: QishuiTrackReference?, bodian: BodianTrackReference?
        switch provider.lowercased() {
        case "netease":
            // Coda reads a Netease track's id as its catalog id only when the
            // track carries no platform song.
            if numericID > 0, let netease = neteaseTrack(id: numericID, title: title, artists: artists,
                                                         album: albumRef, duration: duration) {
                return netease
            }
            source = .netease
        case "qq", "qqmusic": source = .qq; qqMid = trackID
        case "kugou": source = .kugou; kugouHash = trackID
        case "qishui": source = .qishui; qishui = QishuiTrackReference(trackID: trackID)
        case "bodian": source = .bodian; bodian = BodianTrackReference(musicID: trackID)
        // Unknown or local songs: a Netease-tagged platform song carries no
        // catalog id, so every provider matches by metadata.
        default: source = .netease
        }
        let song = ProviderSong(id: numericID, name: title, artists: artist, album: album, coverURL: nil,
                                duration: duration, source: source, qqMid: qqMid, kugouHash: kugouHash,
                                qishui: qishui, bodian: bodian)
        return Track(id: numericID, song: song, artists: artists, album: albumRef)
    }

    private static func neteaseTrack(id: Int, title: String, artists: [ArtistRef], album: AlbumRef,
                                     duration: TimeInterval) -> Track? {
        let json: [String: Any] = [
            "id": id, "name": title,
            "ar": artists.map { ["id": $0.id, "name": $0.name] },
            "al": ["id": album.id, "name": album.name],
            "dt": Int(duration * 1000),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(Track.self, from: data)
    }

    static func bundle(_ response: LyricResponse, source: LyricsSource) -> YDLyricBundle {
        let parsed = LyricsParser.parse(response)
        let instrumental = response.pureMusic == true || parsed.isInstrumental
        // Coda aligns the translation to each lyric line (QQ's line and QRC
        // timelines may differ); re-stamp it on those lines.
        let aligned = parsed.lines.compactMap { line -> String? in
            guard let text = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return stamp(line.time) + text
        }.joined(separator: "\n")
        return YDLyricBundle(lrc: response.lrc?.lyric ?? "",
                             words: instrumental ? "" : response.yrc?.lyric ?? "",
                             translation: aligned.isEmpty ? response.tlyric?.lyric ?? "" : aligned,
                             source: source.rawValue, sourceName: source.title,
                             instrumental: instrumental)
    }

    private static func stamp(_ time: TimeInterval) -> String {
        let ms = max(0, Int((time * 1000).rounded()))
        return String(format: "[%02d:%02d.%03d]", ms / 60000, ms / 1000 % 60, ms % 1000)
    }

    // MARK: Deadline

    /// Returns Coda's final pick, or the best pick so far once `deadline`
    /// passes. The resolve is not cancelled, so its result lands in Coda's cache.
    private static func resolve(_ track: Track, source: LyricsSource, deadline: TimeInterval) async -> LyricsSelection? {
        let race = SelectionRace()
        Task {
            let final = try? await AlternativeLyricsAPI.resolve(track: track, source: source) { best in
                race.offer(best)
            }
            race.finish(final)
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0.5, deadline) * 1_000_000_000))
            race.finish(nil)
        }
        return await race.wait()
    }
}

/// First of "resolve finished" or "deadline passed" wins; the deadline returns
/// the latest progressive pick.
private final class SelectionRace: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: LyricsSelection?
    private var result: LyricsSelection??
    private var waiter: CheckedContinuation<LyricsSelection?, Never>?

    func offer(_ selection: LyricsSelection) {
        lock.withLock { latest = selection }
    }

    func finish(_ final: LyricsSelection?) {
        let resume: (CheckedContinuation<LyricsSelection?, Never>, LyricsSelection?)? = lock.withLock {
            guard result == nil else { return nil }
            let value = final ?? latest
            result = .some(value)
            defer { waiter = nil }
            return waiter.map { ($0, value) }
        }
        resume.map { $0.0.resume(returning: $0.1) }
    }

    func wait() async -> LyricsSelection? {
        await withCheckedContinuation { continuation in
            let ready: LyricsSelection?? = lock.withLock {
                if let result { return .some(result) }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}
