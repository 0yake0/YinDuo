#!/bin/bash
# 展开面板手势规则单测：整行下拉 / 滚到顶再拉收起 / 外观页右滑返回。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/panel-gestures.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/PanelGestures.swift').read_text()
start = s.find('enum PanelGestureRules {')
assert start >= 0, '缺少面板手势规则'
end = s.index('\n}\n', start) + 3
Path(sys.argv[1]).write_text('import Foundation\n' + s[start:end] + '''
typealias R = PanelGestureRules
// 整行：Tab 条 / 把手（手指下没有列表）上下拖都归面板
precondition(R.mode(dx: 2, dy: 20, backEnabled: false, inScroll: false, atTop: true) == .pull, "Tab 条往下拖应拖面板")
precondition(R.mode(dx: 1, dy: -20, backEnabled: false, inScroll: false, atTop: true) == .pull, "Tab 条往上拖也归面板（橡皮筋）")
precondition(R.mode(dx: 30, dy: 4, backEnabled: false, inScroll: false, atTop: true) == .none, "Tab 条横划不能拖面板")
// 列表：在顶下拉 = 收起；不在顶 / 上滑 = 列表自己滚，盯着
precondition(R.mode(dx: 0, dy: 15, backEnabled: false, inScroll: true, atTop: true) == .pull, "列表在顶下拉应拖面板")
precondition(R.mode(dx: 0, dy: 15, backEnabled: false, inScroll: true, atTop: false) == .watch, "列表没到顶下拉先让列表滚")
precondition(R.mode(dx: 0, dy: -15, backEnabled: false, inScroll: true, atTop: true) == .watch, "列表上滑让列表滚")
precondition(R.mode(dx: 20, dy: 3, backEnabled: false, inScroll: true, atTop: true) == .none, "横划货架不归面板")
precondition(R.shouldTakeOver(atTop: true, velocityY: 300), "滚回顶后继续下拉应接管")
precondition(!R.shouldTakeOver(atTop: true, velocityY: -300), "在顶往上推不接管")
precondition(!R.shouldTakeOver(atTop: false, velocityY: 300), "没到顶不接管")
// 外观页右滑返回
precondition(R.mode(dx: 30, dy: 5, backEnabled: true, inScroll: true, atTop: false) == .back, "外观页右划应返回")
precondition(R.mode(dx: -30, dy: 5, backEnabled: true, inScroll: true, atTop: false) == .none, "外观页左划不返回")
precondition(R.mode(dx: 10, dy: 30, backEnabled: true, inScroll: true, atTop: true) == .pull, "外观页竖拉仍是收起")
precondition(R.shouldGoBack(projected: 200, width: 400), "右滑过半应返回")
precondition(!R.shouldGoBack(projected: 100, width: 400), "右滑不够应弹回（可中途取消）")
precondition(R.project(100, velocity: 800) == 300, "投影 = 位移 + 速度×0.25")
// 跟手
precondition(R.follow(120) == 120, "往下 1:1 跟手")
precondition(R.follow(-500) > -30 && R.follow(-500) < 0, "往上橡皮筋封顶 30pt")
precondition(R.atTop(offsetY: -20, insetTop: 20) && R.atTop(offsetY: -60, insetTop: 20) && !R.atTop(offsetY: 5, insetTop: 0), "到顶判定含橡皮筋下拉")
precondition(R.isHorizontalOnly(content: .init(width: 900, height: 120), bounds: .init(width: 400, height: 120)), "横向货架识别")
precondition(!R.isHorizontalOnly(content: .init(width: 400, height: 900), bounds: .init(width: 400, height: 500)), "竖向列表不算货架")
// 展开后在列表上一滑 → 自动撑高一档
precondition(R.shouldLift(mode: .watch, expanded: true, lifted: false), "展开后列表一滑应撑高")
precondition(!R.shouldLift(mode: .watch, expanded: true, lifted: true), "已经撑高了不再重复")
precondition(!R.shouldLift(mode: .watch, expanded: false, lifted: false), "面板没展开不撑高")
precondition(!R.shouldLift(mode: .pull, expanded: true, lifted: false), "拖着面板时不撑高")
print("面板手势规则：25 项通过")
''')
PY
swift "$work/main.swift"
