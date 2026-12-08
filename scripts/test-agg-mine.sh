#!/bin/bash
# 聚合② 我的页：平台拖动排序纯函数 AggMineOrder.moving 单测（抽 App/Aggregate/AggMinePage.swift 编译跑）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/agg-mine.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/Aggregate/AggMinePage.swift').read_text()
start = s.find('enum AggMineOrder')
assert start >= 0, '缺少 AggMineOrder'
tests = '''
let all = ["qishui", "netease", "qq", "kugou", "bodian"]
precondition(AggMineOrder.moving("qq", onto: "qishui", in: all) == ["qq", "qishui", "netease", "kugou", "bodian"], "往前拖到第一")
precondition(AggMineOrder.moving("qishui", onto: "bodian", in: all) == ["netease", "qq", "kugou", "bodian", "qishui"], "往后拖到最后")
precondition(AggMineOrder.moving("netease", onto: "kugou", in: all) == ["qishui", "qq", "kugou", "netease", "bodian"], "中间往后")
precondition(AggMineOrder.moving("qq", onto: "qq", in: all) == all, "拖回自己不变")
precondition(AggMineOrder.moving("xx", onto: "qq", in: all) == all, "不认识的平台不变")
precondition(Set(AggMineOrder.moving("bodian", onto: "netease", in: all)) == Set(all), "不丢不重")
print("聚合②·我的页平台排序：6 项通过")
'''
Path(sys.argv[1]).write_text('import Foundation\n' + s[start:] + tests)
PY
swift "$work/main.swift"
