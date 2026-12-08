// SPDX-License-Identifier: AGPL-3.0-or-later
// YinDuo bridge: public surface over CodaCore's internal Japanese lyric
// readings. No reading logic lives here — kana detection is Coda's
// `RomajiTranscriber` / `Kana`, furigana is `Furigana` + `RubyAligner`
// (system morphological analyser, no bundled dictionary), romaji is
// `RomajiTranscriber.transcribe`. This file only converts types.
import Foundation

/// One run of base text with an optional reading (furigana) to draw above it.
public struct YDRuby: Sendable, Hashable {
    public let text: String
    /// Hiragana reading for the kanji in `text`; nil = plain run.
    public let ruby: String?

    public init(_ text: String, ruby: String? = nil) {
        self.text = text
        self.ruby = ruby
    }
}

public enum YDJapanese {
    /// Whether a lyric body reads as Japanese (Coda's rule: at least 3 lines
    /// with kana, or 20 % of lines). A Chinese song with one katakana loanword
    /// does not qualify.
    public static func isJapanese(_ lines: [String]) -> Bool {
        RomajiTranscriber.isJapanese(lines)
    }

    /// The line contains hiragana / katakana.
    public static func containsKana(_ text: String) -> Bool {
        RomajiTranscriber.containsKana(text)
    }

    /// The line contains kanji.
    public static func containsKanji(_ text: String) -> Bool {
        Kana.containsKanji(text)
    }

    /// Furigana for one line: base text split so each reading sits over its
    /// kanji. Nil when there is nothing to annotate (pure kana / Latin).
    /// The concatenated `text` of the result is always the original line.
    public static func furigana(_ line: String) -> [YDRuby]? {
        Furigana.segments(for: line)?.map { YDRuby($0.text, ruby: $0.ruby) }
    }

    /// Romaji for one line via the system tokenizer. Nil when the line has
    /// nothing to transcribe (pure Latin, punctuation).
    public static func romaji(_ line: String) -> String? {
        RomajiTranscriber.transcribe(line)
    }
}
