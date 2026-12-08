#!/bin/bash
# 月亮按时出现 / 夜晚时段（跨午夜）规则单测：把 App/SleepMode.swift 的纯逻辑段（SleepTimerChoice + SleepClock）摘出来编译运行。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/night-moon.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/SleepCore.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/SleepMode.swift').read_text()
start = s.index('// MARK: - 睡眠定时核心')
end = s.index('// MARK: - 核心结束')
Path(sys.argv[1]).write_text('import Foundation\n' + s[start:end])
PY
cp scripts/night-moon-check.swift "$work/main.swift"
swiftc -O -o "$work/check" "$work/SleepCore.swift" "$work/main.swift"
"$work/check"
# 静态：月亮按时段显示、设置项改成开始时间
grep -q 'SleepClock.isNight(minute: SleepClock.minuteOfDay(ctx.date), start: sleepStartMinute)' App/MusicDock.swift || { echo "✗ sleepMoon 没按时段判断"; exit 1; }
grep -q 'TimelineView(.everyMinute)' App/MusicDock.swift || { echo "✗ sleepMoon 没每分钟刷新"; exit 1; }
grep -q 'DatePicker("夜晚模式开始时间"' App/PondPicker.swift || { echo "✗ 设置里缺夜晚模式开始时间"; exit 1; }
! grep -q '23 点后提示进入' App/PondPicker.swift || { echo "✗ 旧开关还在"; exit 1; }
! grep -q 'hour >= 23' App/SleepMode.swift || { echo "✗ SleepMode 还写死 23 点"; exit 1; }
# 静态：前台不息屏的各个落点
grep -q 'SleepClock.keepScreenAwake(foreground: ph == .active)' App/YinDuoApp.swift || { echo "✗ scenePhase 没管息屏"; exit 1; }
grep -q 'isIdleTimerDisabled = SleepClock.keepScreenAwake(foreground: true)' App/YinDuoApp.swift || { echo "✗ 启动没设不息屏"; exit 1; }
python3 - <<'PY2'
from pathlib import Path
import sys
s = Path('App/SleepMode.swift').read_text()
ex = s[s.index('    func exit() {'):s.index('    /// 亮度 / 到点渐暗')]
if 'isIdleTimerDisabled = false' in ex or 'keepScreenAwake(' not in ex:
    print('✗ 手动退出睡眠会把前台的常亮关掉'); sys.exit(1)
tk = s[s.index('        if out.releaseNow {'):]
if 'isIdleTimerDisabled = false' not in tk.split('}')[0]:
    print('✗ 定时到点没交还系统息屏'); sys.exit(1)
lan = Path('App/LanLoginPage.swift').read_text()
od = lan[lan.index('.onDisappear {'):]
od = od[:od.index('.onChange')]
if 'keepScreenAwake(' not in od:
    print('✗ 扫码登录页退出会把前台常亮恢复成 false'); sys.exit(1)
PY2
echo "✓ night-moon 静态检查通过"
