#!/bin/bash
# 长按菜单：滚筒长按判定 RollerLongPress 单测（抽 App/MusicDock.swift 末尾的 enum 编译跑）。
# 规则：按满 0.5s 且手指没挪过 8pt = 弹菜单（松手不暂停不切歌）；没满 0.5s 没动 = 点按播放/暂停；挪过 8pt = 交给翻页。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/queue-menu.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/MusicDock.swift').read_text()
start = s.find('\nenum RollerLongPress')
assert start >= 0, '缺少 RollerLongPress'
body = s[start:]
tests = '''
var n = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); n += 1 }
typealias R = RollerLongPress
check(R.duration == 0.5, "长按时长 0.5s")
check(R.stillHolding(.zero), "没动")
check(R.stillHolding(CGSize(width: 8, height: -8)), "8pt 以内算没动")
check(!R.stillHolding(CGSize(width: 0, height: 8.5)), "竖着挪超 8pt = 在滚")
check(!R.stillHolding(CGSize(width: -9, height: 0)), "横着挪超 8pt 也不算长按")
check(R.outcome(held: 0.1, translation: .zero) == .toggle, "轻点 = 播放/暂停")
check(R.outcome(held: 0.49, translation: CGSize(width: 2, height: 3)) == .toggle, "不到 0.5s = 还是点按")
check(R.outcome(held: 0.5, translation: .zero) == .menu, "按满 0.5s = 菜单")
check(R.outcome(held: 2, translation: CGSize(width: 3, height: -4)) == .menu, "按久了手抖一点还是菜单")
check(R.outcome(held: 0.8, translation: CGSize(width: 0, height: -40)) == .page, "按着往上滚 = 切歌不弹菜单")
check(R.outcome(held: 0.2, translation: CGSize(width: 0, height: 30)) == .page, "下滑 = 切歌")
// 长按滚筒菜单「接下来播放」：正在放那首之后最多 20 首
typealias U = SongMenuUpNext
check(U.indices(index: 0, count: 5) == 1..<5, "第一首在放：列后面 4 首")
check(U.indices(index: 4, count: 5).isEmpty, "最后一首在放：后面没有歌了")
check(U.indices(index: 0, count: 0).isEmpty, "空队列：后面没有歌了")
check(U.indices(index: 2, count: 100) == 3..<23, "最多 20 首")
check(U.indices(index: -1, count: 3) == 0..<3, "下标异常不越界")
check(U.indices(index: 9, count: 3).isEmpty, "下标越过队尾不崩")
print("滚筒长按判定 + 接下来播放：\\(n) 项通过")
'''
m = Path('App/SongMenu.swift').read_text()
us = m.find('enum SongMenuUpNext')
assert us >= 0, '缺少 SongMenuUpNext'
upnext = m[us:m.index('\n}\n', us) + 3]
Path(sys.argv[1]).write_text('import CoreGraphics\n' + body + '\n' + upnext + tests)
PY
swift "$work/main.swift"
bash scripts/test-play-queue.sh
