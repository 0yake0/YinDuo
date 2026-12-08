import Foundation
import Testing
@testable import CodaCore

/// YinDuo bridge: Coda's lyric responses come out in the shapes YinDuo parses.
/// Sample lyrics are made-up short lines.
@Suite struct YinDuoLyricsTests {
    @Test func qqWordTimingComesOutAsYRCWithAlignedTranslation() throws {
        let qrc = "[10000,2000]春(10000,500)风(10500,1500)\n[12000,1000]晚(12000,400)安(12400,600)"
        let response = try AlternativeLyricsAPI.qqLyricsResponse([
            "lyric": Data(qrc.utf8).base64EncodedString(),
            "trans": Data("[00:10.00]Spring breeze\n[00:12.00]Good night".utf8).base64EncodedString(),
        ], base64Encoded: true)
        let bundle = YDLyrics.bundle(response, source: .qqMusic)
        #expect(bundle.words == "[10000,2000](10000,500,0)春(10500,1500,0)风\n[12000,1000](12000,400,0)晚(12400,600,0)安")
        #expect(bundle.translation == "[00:10.000]Spring breeze\n[00:12.000]Good night")
        #expect(bundle.source == "qqMusic")
        #expect(!bundle.instrumental)
    }

    @Test func qqTranslationFollowsQRCTimelineWhenLineTimesDiffer() throws {
        let qrc = "[10000,2000]春(10000,500)风(10500,1500)"
        let response = try AlternativeLyricsAPI.qqLyricsResponse([
            "lyric": Data(qrc.utf8).base64EncodedString(),
            "trans": Data("[00:10.20]Spring breeze".utf8).base64EncodedString(),
        ], base64Encoded: true, fallbackLRC: "[00:10.20]春风")
        let bundle = YDLyrics.bundle(response, source: .qqMusic)
        // Restamped on the word-timed line YinDuo shows, not QQ's LRC time.
        #expect(bundle.translation == "[00:10.000]Spring breeze")
    }

    @Test func kugouRelativeTimesComeOutAbsolute() throws {
        let content: [[String: Any]] = [["type": 1, "lyricContent": [["小船"], ["回家"]]]]
        let tag = try JSONSerialization.data(withJSONObject: ["content": content]).base64EncodedString()
        let response = try AlternativeLyricsAPI.parseKRC(
            "[language:\(tag)]\n[20000,1500]<0,700,0>小<700,800,0>船\n[21500,1000]<0,500,0>回<500,500,0>家")
        let bundle = YDLyrics.bundle(response, source: .kugou)
        #expect(bundle.words == "[20000,1500](20000,700,0)小(20700,800,0)船\n[21500,1000](21500,500,0)回(22000,500,0)家")
        #expect(bundle.translation == "[00:20.000]小船\n[00:21.500]回家")
    }

    @Test func neteaseLyricsPassThrough() throws {
        let response = try AlternativeLyricsAPI.response(
            lrc: "[00:05.00]Moon river\n[00:07.00]Slow boat",
            translation: "[00:05.00]月亮河\n[00:07.00]慢船",
            yrc: "[5000,2000](5000,1000,0)Moon (6000,1000,0)river\n[7000,1500](7000,700,0)Slow (7700,800,0)boat")
        let bundle = YDLyrics.bundle(response, source: .netease)
        #expect(bundle.lrc == "[00:05.00]Moon river\n[00:07.00]Slow boat")
        #expect(bundle.words.hasPrefix("[5000,2000](5000,1000,0)Moon "))
        #expect(bundle.translation == "[00:05.000]月亮河\n[00:07.000]慢船")
    }

    @Test func instrumentalIsFlagged() {
        let bundle = YDLyrics.bundle(AlternativeLyricsAPI.instrumentalResponse(), source: .lrclib)
        #expect(bundle.instrumental)
        #expect(bundle.words.isEmpty)
        #expect(bundle.translation.isEmpty)
    }

    @Test func songsBecomeCoreTracksTheProvidersRecognise() throws {
        let qishui = YDLyrics.track(provider: "qishui", trackID: "7300", title: "歌", artist: "甲 / 乙",
                                    album: "集", duration: 200)
        #expect(qishui.platformSong?.qishui?.trackID == "7300")
        #expect(qishui.artists.map(\.name) == ["甲", "乙"])
        #expect(qishui.album.name == "集")
        #expect(qishui.durationMS == 200_000)

        let netease = YDLyrics.track(provider: "netease", trackID: "12345", title: "歌", artist: "甲",
                                     album: "", duration: 180)
        // Coda looks a Netease track up by id only when it has no platform song.
        #expect(netease.id == 12345 && netease.platformSong == nil)

        #expect(YDLyrics.track(provider: "qq", trackID: "mid01", title: "歌", artist: "甲", album: "", duration: 1)
            .platformSong?.qqMid == "mid01")
        #expect(YDLyrics.track(provider: "kugou", trackID: "HASH", title: "歌", artist: "甲", album: "", duration: 1)
            .platformSong?.kugouHash == "HASH")
        #expect(YDLyrics.track(provider: "bodian", trackID: "42", title: "歌", artist: "甲", album: "", duration: 1)
            .platformSong?.bodian?.musicID == "42")

        let local = YDLyrics.track(provider: "local", trackID: "x", title: "歌", artist: "甲", album: "", duration: 1)
        #expect(local.platformSong != nil && local.platformSong?.qishui == nil && local.platformSong?.qqMid == nil)
    }
}
