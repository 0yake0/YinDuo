#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/capsule-paging.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/MusicDock.swift').read_text()
start = s.find('enum CapsulePaging {')
assert start >= 0, '缺少胶囊分页手势规则'
end = s.index('\n}', start) + 2
Path(sys.argv[1]).write_text('import Foundation\n' + s[start:end] + '''
precondition(CapsulePaging.direction(.init(width: 0, height: -41), projectedY: -43, page: 82) == 1, "上滑应去下一首")
precondition(CapsulePaging.direction(.init(width: 0, height: 41), projectedY: 43, page: 82) == -1, "下滑应去上一首")
precondition(CapsulePaging.direction(.init(width: 0, height: -24), projectedY: -86, page: 82) == 1, "快速拨动应按投影距离吸附")
precondition(CapsulePaging.direction(.init(width: 0, height: -19), projectedY: -22, page: 82) == 0, "短拖应回到本首")
precondition(CapsulePaging.direction(.init(width: 48, height: -42), projectedY: -90, page: 82) == 0, "斜拖不能切歌")
precondition(CapsulePaging.offset(.init(width: 2, height: -24), page: 82, hasNeighbor: true) == -24, "内容应按手指位移而不是拖完才移动")
precondition(CapsulePaging.offset(.init(width: 2, height: 145), page: 82, hasNeighbor: true) == 82, "单次只滚一页")
precondition(CapsulePaging.offset(.init(width: 0, height: 40), page: 82, hasNeighbor: false) == 10, "队列边界应有阻尼")
precondition(CapsulePaging.rollerAngle(.init(width: 0, height: -20)) < 0, "向上滚应带动刻字向上")
precondition(CapsulePaging.rollerAngle(.init(width: 0, height: 20)) > 0, "向下滚应带动刻字向下")
precondition(CapsulePaging.rollerAngle(.init(width: 0, height: 180)) == 1.2, "旋转应保持在可见半圆内")
precondition(CapsulePaging.rollerAngle(.init(width: 30, height: 12)) == 0, "横向拖动不转动滚轮")
let small = CapsulePaging.rollerWidth(dockWidth: 290, controlHeight: 66, coverWidth: 66)
let phone = CapsulePaging.rollerWidth(dockWidth: 362, controlHeight: 66, coverWidth: 66)
let wide = CapsulePaging.rollerWidth(dockWidth: 600, controlHeight: 66, coverWidth: 66)
precondition(small >= 66 && small < phone && phone < wide, "实际胶囊宽度变大时滚轮应伸长")
precondition(290 - small - 106 >= 112 && 362 - phone - 106 >= 112, "窄屏应优先为曲目文字留出宽度")
precondition(wide == CapsulePaging.rollerWidth(dockWidth: 900, controlHeight: 66, coverWidth: 66), "宽屏滚轮应有上限")
let front = CapsulePaging.rollerProjection(0)!
let rollingUp = CapsulePaging.rollerProjection(-0.9)!
let rollingDown = CapsulePaging.rollerProjection(0.9)!
precondition(front.offset == 0 && front.facing == 1, "静止时播放符号居中且正对屏幕")
precondition(rollingUp.offset < 0 && rollingDown.offset == -rollingUp.offset, "刻字随手势上下转动")
precondition(rollingUp.facing < front.facing && rollingUp.facing > 0, "刻字接近轮缘时压缩")
precondition(CapsulePaging.rollerProjection(1.7) == nil && CapsulePaging.rollerProjection(-1.7) == nil, "轮面背面的刻字不可见")
let upCue = CapsulePaging.rollerProjection(-0.72)!, downCue = CapsulePaging.rollerProjection(0.72)!
precondition(upCue.offset < front.offset && downCue.offset > front.offset, "上下方向提示分列在播放符号两侧")
print("胶囊分页及滚轮：20 项通过")
''')
PY
swift "$work/main.swift"
