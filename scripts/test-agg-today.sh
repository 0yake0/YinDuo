#!/bin/bash
# 聚合③ 今天页：融合日推 交错合并 / 跨平台去重 单测（抽 YDAggToday.swift 里的纯函数编译跑）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/agg-today.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggToday.swift').read_text()
start = s.find('    // MARK: 融合日推')
end = s.find('    // END 融合日推')
assert start >= 0 and end > start, '缺少融合日推纯函数'
body = 'import Foundation\nenum YDAggToday {\n' + s[start:end] + '}\n'
tests = '''
struct S { let id: String; let title: String; let artist: String }
func k(_ s: S) -> String { YDAggToday.songKey(title: s.title, artist: s.artist) }
let a = [S(id: "netease:1", title: "晴天", artist: "周杰伦"), S(id: "netease:2", title: "稻香", artist: "周杰伦")]
let b = [S(id: "qq:9", title: "晴 天", artist: "周杰伦 / 杨瑞代"), S(id: "qq:8", title: "七里香", artist: "周杰伦")]
let c = [S(id: "kugou:5", title: "Hello", artist: "Adele")]
let m = YDAggToday.interleave([a, b, c], key: k)
precondition(m.map(\\.id) == ["netease:1", "kugou:5", "netease:2", "qq:8"], "按名次交错，跨平台同一首只留先到的")
precondition(k(S(id: "", title: "晴天 (Live)", artist: "周杰伦")) != k(a[0]), "Live 版不算同一首")
precondition(k(S(id: "", title: "HELLO", artist: "adele")) == k(c[0]), "大小写不敏感")
precondition(YDAggToday.interleave([[S](), []], key: k).isEmpty, "全空不崩")
print("今天页融合日推：4 项通过")
'''
Path(sys.argv[1]).write_text(body + tests)
PY
swift "$work/main.swift"
