#!/bin/bash
# 统一歌词：桥接（YDLyrics）给出的 YRC / 翻译能被音多现有解析吃进去，翻译对到行。
# 样例 = 子模块 YinDuoLyricsTests 断言的桥接输出原文（QQ QRC / 酷狗 KRC / 网易云 各一份），歌词全是自编短句。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/lyrics-bridge.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/Song.swift').read_text()
start = s.find('struct LyricLine: Identifiable {')
assert start >= 0, '缺少 LyricLine'
anchor = s.find('enum LyricTranslation {')
assert anchor >= 0, '缺少翻译对行 LyricTranslation'
end = s.index('\n}\n', anchor) + 3
Path(sys.argv[1]).write_text('import Foundation\n' + s[start:end] + r'''
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.0005 }
var passed = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); passed += 1 }

// QQ：QRC 经核心 QRCLyricNormalizer 变成 YRC 形状（桥接输出原样）
let qq = YRC.parse("[10000,2000](10000,500,0)春(10500,1500,0)风\n[12000,1000](12000,400,0)晚(12400,600,0)安")
check(qq.map(\.text) == ["春风", "晚安"], "QQ 逐字行文本")
check(qq[0].words.map(\.start) == [10, 10.5] && qq[0].words.map(\.dur) == [0.5, 1.5], "QQ 逐字时间按绝对毫秒解析")
check(near(qq[0].progress(at: 10.5), 0.5) && qq[0].progress(at: 12) == 1, "QQ 逐字点亮进度")
let qqT = LyricTranslation.attach("[00:10.000]Spring breeze\n[00:12.000]Good night", to: qq)
check(qqT.map(\.translation) == ["Spring breeze", "Good night"], "QQ 翻译对行")

// 酷狗：KRC 行内相对时间经核心 parseKRC 变成绝对时间 YRC
let kg = YRC.parse("[20000,1500](20000,700,0)小(20700,800,0)船\n[21500,1000](21500,500,0)回(22000,500,0)家")
check(kg.map(\.text) == ["小船", "回家"], "酷狗逐字行文本")
check(kg[1].words.map(\.start) == [21.5, 22], "酷狗逐字为绝对时间")
let kgT = LyricTranslation.attach("[00:20.000]小船\n[00:21.500]回家", to: kg)
check(kgT.map(\.translation) == ["小船", "回家"], "酷狗翻译对行")

// 网易云：YRC 原样，翻译按时间对行
let ne = YRC.parse("[5000,2000](5000,1000,0)Moon (6000,1000,0)river\n[7000,1500](7000,700,0)Slow (7700,800,0)boat")
check(ne.map(\.text) == ["Moon river", "Slow boat"], "网易云逐字行文本（词间空格保留）")
let neT = LyricTranslation.attach("[00:05.000]月亮河\n[00:07.000]慢船", to: ne)
check(neT.map(\.translation) == ["月亮河", "慢船"], "网易云翻译对行")

// 没有逐字时走 LRC：翻译照样对行；差太远的翻译不硬塞；一行只挂一条
let lrc = LRC.parse("[00:01.00]第一句\n[00:04.00]第二句\n[00:08.00]第三句", duration: 30)
let lrcT = LyricTranslation.attach("[00:01.00]Line one\n[00:04.30]Line two\n[00:20.00]Stray", to: lrc)
check(lrcT.map(\.translation) == ["Line one", "Line two", nil], "LRC 翻译对行，±0.6 秒外不挂")
let dup = LyricTranslation.attach("[00:01.00]A\n[00:01.10]B", to: lrc)
check(dup[0].translation == "A", "同一行只挂最先那条翻译")

// 没翻译：原样返回
check(LyricTranslation.attach("", to: lrc).allSatisfy { $0.translation == nil }, "没翻译时行不变")
// 纯音乐：桥接给的 words 为空，LRC 只剩标记行（音多照常显示一行）
check(YRC.parse("").isEmpty && LRC.parse("[00:00.00]纯音乐，请欣赏", duration: 60).map(\.text) == ["纯音乐，请欣赏"], "纯音乐不出逐字")

print("统一歌词桥接解析：\(passed) 项通过")
''')
PY
swift "$work/main.swift"
