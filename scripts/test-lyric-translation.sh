#!/bin/bash
# 显示翻译：非汽水平台也走统一歌词（YDLyrics），网易云 tlyric 能一路挂到每行歌词上。
# 样本 = 网易云 /song/lyric 响应原形（lrc / tlyric / yrc 三段），英文歌，歌词全是自编短句。
# 编进来的是 App 里真正用的纯函数：PlatformLyricText（闸门 + 选用）、LRC / YRC 解析、LyricTranslation 对行。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/lyric-translation.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
song = Path('App/Song.swift').read_text()
start = song.find('struct LyricLine: Identifiable {')
assert start >= 0, '缺少 LyricLine'
anchor = song.find('enum LyricTranslation {')
assert anchor >= 0, '缺少 LyricTranslation'
end = song.index('\n}\n', anchor) + 3
src = Path('App/PlatformSources.swift').read_text()
a = src.find('struct PlatformLyricText')
assert a >= 0, '缺少 PlatformLyricText'
b = src.index('\n}\n', a) + 3
# 接线：非汽水的 load 和 local 都必须走统一歌词，并把翻译交给 NowSong
for need in ['async let lyric = platformLyricBundle(for: song)',
             'platformLyricBundle(for: song, deadline: 2)',
             'await YDLyrics.load(song, deadline: deadline)',
             'translation: l.translation']:
    assert need in src, '缺少接线：' + need
assert src.count('translation: l.translation') >= 2, 'load / local 两条路都要带翻译'
Path(sys.argv[1]).write_text('import Foundation\n' + song[start:end] + src[a:b] + r'''
var passed = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); passed += 1 }

// 网易云 /song/lyric 响应（英文歌，带 tlyric）
let body = """
{"code":200,
 "lrc":{"version":3,"lyric":"[00:00.00] 作词 : Someone\\n[00:12.50]Moon river wider than a mile\\n[00:18.20]I'm crossing you in style\\n[00:24.90]Someday\\n"},
 "tlyric":{"version":2,"lyric":"[by:译者]\\n[00:12.50]月亮河 宽过一英里\\n[00:18.20]我要优雅地渡过你\\n[00:24.90]总有一天\\n"},
 "yrc":{"lyric":"[12500,5700](12500,1200,0)Moon (13700,1500,0)river (15200,2500,0)wider than a mile\\n[18200,6700](18200,3000,0)I'm crossing (21200,3700,0)you in style\\n[24900,2000](24900,2000,0)Someday"}}
"""
let json = try! JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
func lyric(_ k: String) -> String { ((json[k] as? [String: Any])?["lyric"] as? String) ?? "" }

// 桥接 YDLyrics.bundle 把 lrc / yrc / tlyric 原样交出（没有逐行对齐结果时 translation = tlyric）
guard let picked = PlatformLyricText.pick(lrc: lyric("lrc"), words: lyric("yrc"), translation: lyric("tlyric")) else {
    fatalError("网易云响应应当被选用")
}
check(!picked.translation.isEmpty, "translation 不为空")

// 逐字行 + 翻译对行（与 SongPlayer 同一条：YRC 优先，没有再 LRC）
let words = YRC.parse(picked.words)
check(words.map(\.text) == ["Moon river wider than a mile", "I'm crossing you in style", "Someday"], "YRC 逐字行文本")
let lines = LyricTranslation.attach(picked.translation, to: words)
check(lines.map(\.translation) == ["月亮河 宽过一英里", "我要优雅地渡过你", "总有一天"], "翻译挂到每一行")
check(zip(lines.map(\.start), [12.5, 18.2, 24.9]).allSatisfy { abs($0 - $1) < 0.001 }, "翻译与原文时间对得上")

// 没有逐字时退回 LRC，翻译照样对行（作词行不挂翻译）
let lrcLines = LyricTranslation.attach(picked.translation, to: LRC.parse(picked.lrc, duration: 240))
let tagged = lrcLines.filter { $0.translation != nil }
check(tagged.count == 3 && tagged.map(\.start).elementsEqual([12.5, 18.2, 24.9], by: { abs($0 - $1) < 0.001 }), "LRC 路径翻译时间对得上")

// 选用规则：桥接全空 → nil，退回普通 LRC
check(PlatformLyricText.pick(lrc: " \n", words: "", translation: "x") == nil, "桥接全空退回普通 LRC")
check(PlatformLyricText.pick(lrc: "", words: "[0,1](0,1,0)a", translation: "") != nil, "只有逐字也能用")

// 统一闸门：网易云没登录 / 歌所在平台没登录 → 不走桥接（不发请求）
let on: Set<String> = ["netease", "qq"]
check(PlatformLyricText.useBridge(provider: "qq", active: { on.contains($0) }), "QQ + 网易云都登录 → 走统一歌词")
check(!PlatformLyricText.useBridge(provider: "kugou", active: { on.contains($0) }), "酷狗没登录 → 不走")
check(!PlatformLyricText.useBridge(provider: "qq", active: { $0 == "qq" }), "网易云没登录 → 不走")
check(PlatformLyricText.useBridge(provider: "local", active: { on.contains($0) }), "本地歌（非平台）+ 网易云登录 → 走")

print("显示翻译：\(passed) 项通过")
''')
PY
swift "$work/main.swift"
