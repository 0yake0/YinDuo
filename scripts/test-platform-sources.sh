#!/bin/bash
# 四平台接入：平台名 / 品牌色 / 多平台搜索结果交错合并 的单测（抽 App/PlatformSources.swift 里的 PlatformBrand 编译跑）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/platform-sources.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/PlatformSources.swift').read_text()
start = s.find('enum PlatformBrand {')
assert start >= 0, '缺少 PlatformBrand'
end = s.index('\n}', start) + 2
stub = '''import Foundation
struct YDSong { let id: String; let provider: String }
'''
tests = '''
func song(_ p: String, _ n: Int) -> YDSong { YDSong(id: "\\(p):\\(n)", provider: p) }
precondition(PlatformBrand.order == ["qishui", "netease", "qq", "kugou", "bodian"], "平台顺序：汽水在前，其余四家")
for p in PlatformBrand.order { precondition(PlatformBrand.name(p) != p, "\\(p) 要有中文名") }
precondition(PlatformBrand.name("netease") == "网易云音乐" && PlatformBrand.name("bodian") == "波点音乐", "平台中文名")
precondition(Set(PlatformBrand.order.map(PlatformBrand.hex)).count == 5, "五个平台品牌色互不相同")
precondition(PlatformBrand.hex("unknown") == 0x9A9A9A, "未知平台灰点")
let merged = PlatformBrand.interleave([[song("qishui", 1), song("qishui", 2), song("qishui", 3)], [song("qq", 1)], [song("kugou", 1), song("kugou", 2)]])
precondition(merged.map(\\.id) == ["qishui:1", "qq:1", "kugou:1", "qishui:2", "kugou:2", "qishui:3"], "按名次交错，各家第一名在最前")
precondition(PlatformBrand.interleave([[song("qq", 1)], [song("qq", 1), song("qq", 2)]]).map(\\.id) == ["qq:1", "qq:2"], "同一 id 去重")
precondition(PlatformBrand.interleave([]).isEmpty && PlatformBrand.interleave([[], []]).isEmpty, "全空不崩")
print("平台接入：8 项通过")
'''
Path(sys.argv[1]).write_text(stub + s[start:end] + tests)
PY
swift "$work/main.swift"
