#!/bin/bash
# 今天页聚合 Tab：汽水模式探索卡样式解析（抽 YDAggFusion.swift 纯函数）+ 页面接线检查。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/agg-fusion.XXXXXX")
trap 'rm -rf "$work"' EXIT
f=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggFusion.swift
python3 - "$f" "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path(sys.argv[1]).read_text()
a = s.find('    // MARK: 模式卡样式'); b = s.find('    // END 模式卡样式')
assert a >= 0 and b > a, '缺少模式卡样式纯函数'
st = s[s.find('public struct YDAggModeStyle'):]
st = st[:st.find('}\n') + 2]
body = 'import Foundation\n' + st + 'enum YDAggModeStyles {\n' + s[a:b] + '}\n'
tests = '''
let blocks: [[String: Any]] = [
  ["resources": [["style": ["title": "怀旧老歌", "desc": "一个歌曲一个故事", "cover_color": ["dominant_color": ["rgb": "444b5a"]]]]]],
  ["resources": [["style": ["title": "热门DJ", "desc": "", "cover_color": ["base_five_color": ["rgb": "393f4c"]]]]]],
  ["resources": [["style": ["title": "坏色", "cover_color": ["dominant_color": ["rgb": "zz"]]]]]],
  ["resources": [["style": ["title": "怀旧老歌", "desc": "重复的不覆盖"]]]],
  ["resources": [["style": ["desc": "没标题跳过"]]]],
]
let s = YDAggModeStyles.styles(blocks)
precondition(s.count == 3, "三张有标题的卡")
precondition(s["怀旧老歌"] == YDAggModeStyle(desc: "一个歌曲一个故事", tint: "444b5a"), "副标题 + 主色")
precondition(s["热门DJ"] == YDAggModeStyle(desc: nil, tint: "393f4c"), "空副标题为 nil，主色退到 base_five")
precondition(s["坏色"]?.tint == nil, "非法颜色丢弃")
precondition(YDAggModeStyles.styles([]).isEmpty, "空不崩")
print("模式探索卡样式：5 项通过")
'''
Path(sys.argv[2]).write_text(body + tests)
PY
swift "$work/main.swift"

fail() { echo "✗ 接线：$1"; exit 1; }
t=App/Aggregate/AggTodayPage.swift
for v in 'AggTodayFusion(' 'AggFusionPlaylists(' 'AggModeGrid(' 'AggHotCard(' 'AggFusionCharts(open:' 'AggFusionSongs(' 'offPlatforms' 'exploreEntries'; do
  grep -q "$v" "$t" || fail "聚合 Tab 缺 $v"
done
grep -q 'YDAggModeStyles.shared.purgeTraces(p)' Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggPurge.swift || fail "退出没清模式卡样式"
grep -q 'AggSquareCard(list: l' App/Aggregate/AggTodayFusionViews.swift || fail "推荐歌单要复用歌单广场卡"
grep -q 'AggChartRow(chart: c)' App/Aggregate/AggTodayFusionViews.swift || fail "榜单速览要复用排行榜行"
grep -q 'SongRow(song: s' App/Aggregate/AggTodayFusionViews.swift || fail "新歌热播要复用 SongRow"
echo "接线检查：12 项通过"
