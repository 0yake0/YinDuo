#!/bin/bash
# 底栏几何单测：滚筒销钉中心 == 进度条中心（误差 ≤ 0.5pt），进度条加粗规格，孔留边比例不变。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/roller-align.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
def grab(path, head):
    s = Path(path).read_text()
    start = s.find(head)
    assert start >= 0, f'{path} 缺少 {head}'
    end = s.index('\n}', start) + 2
    return s[start:end]
src = 'import SwiftUI\n' + grab('App/MechanicalRoller.swift', 'enum RollerHole {') + '\n' \
    + grab('App/Scrubber.swift', 'enum DockTrackLayout {') + '\n' \
    + grab('App/MusicDock.swift', 'enum CapsulePaging {') + '\n'
src += r'''
var passed = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); passed += 1 }

let pad: CGFloat = 8
// 胶囊行高：82 是现役（展开 / 收起 / 专辑卡 / 半折叠 / 外屏都用这一行），另测几个尺寸防以后改高度时失配。
for row: CGFloat in [70, 76, 82, 88, 96] {
    let pin = RollerHole.pinCenterY(rowHeight: row, pad: pad)
    let bar = DockTrackLayout.scrubberCenterY(rowHeight: row)
    check(abs(pin - bar) <= 0.5, "行高 \(row)：销钉 y=\(pin) 与进度条 y=\(bar) 不在一条线")
    check(DockTrackLayout.stackHeight <= row - 2 * 2, "行高 \(row)：歌名/进度/歌手放不下")
    // 屏幕像素行：@3x 下两条中心线落在同一像素行
    check(Int((pin * 3).rounded(.down)) == Int((bar * 3).rounded(.down)), "行高 \(row)：@3x 不在同一像素行")
}

// 底栏玻璃几种高度（收起 82 / 专辑卡 278 / 展开 440~620）× 外屏小尺寸、半折叠、内屏宽度：
// 孔永远钉在最底一行，销钉中心 = 该行中线 = 进度条中心。
let row: CGFloat = 82
for dockWidth: CGFloat in [290, 330, 362, 600] {
    let rw = CapsulePaging.rollerWidth(dockWidth: dockWidth, controlHeight: row - pad * 2, coverWidth: row - pad * 2)
    for dockH: CGFloat in [72, 82, 120, 278, 440, 560, 620] {
        let dock = CGRect(x: 0, y: 0, width: dockWidth, height: dockH)
        let hole = RollerHole.dockHole(in: dock, rowHeight: row, pad: pad, rollerWidth: rw)
        let pinY = RollerHole.drum(in: hole).midY
        let barY = dock.maxY - row + DockTrackLayout.scrubberCenterY(rowHeight: row)
        check(abs(pinY - barY) <= 0.5, "宽 \(dockWidth) 高 \(dockH)：销钉 \(pinY) vs 进度条 \(barY)")
        // 孔留边：上下 = 胶囊高 14.5%（四舍五入），没被对齐挤坏
        let rowRect = CGRect(x: 0, y: dock.maxY - row, width: dockWidth, height: row)
        check(hole.minY - rowRect.minY == RollerHole.rim(rowHeight: row) && rowRect.maxY - hole.maxY == RollerHole.rim(rowHeight: row),
              "宽 \(dockWidth) 高 \(dockH)：孔上下留边被破坏")
        check(dock.maxX - hole.maxX == RollerHole.rim(rowHeight: row), "宽 \(dockWidth)：孔右侧留边被破坏")
    }
}
check(RollerHole.rim(rowHeight: 82) == 12, "孔留边仍是 12pt")

// 翻页：当前页（Scrubber）与相邻占位页用同一份几何，偏移整页后中心线仍对得上
for k: CGFloat in [-1, 1] {
    let neighbor = DockTrackLayout.scrubberCenterY(rowHeight: row) + k * row
    check(abs(neighbor - k * row - RollerHole.pinCenterY(rowHeight: row, pad: pad)) <= 0.5, "翻页占位线回位后应对齐销钉")
}

// 进度条加粗规格
check(DockTrackLayout.track == 5, "轨道 5pt")
check(DockTrackLayout.knob == 11 && DockTrackLayout.knobDragging == 16, "圆点 11pt，拖动 16pt")
check(DockTrackLayout.chorusDot == 7, "高光副歌点 7pt")
check(DockTrackLayout.knobDragging <= DockTrackLayout.scrubberHeight, "拖动圆点不超出进度条布局高度")
check(DockTrackLayout.scrubberHeight + DockTrackLayout.touchOutset * 2 >= 16, "触控区不小于原来的 16pt")
print("底栏销钉与进度条对齐：\(passed) 项通过")
'''
Path(sys.argv[1]).write_text(src)
PY
swift "$work/main.swift"
