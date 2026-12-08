#!/bin/bash
# 睡眠定时 / 淡出 / 23 点提示状态机单测：把 App/SleepMode.swift 的纯逻辑段（SleepTimerChoice + SleepClock）摘出来编译运行。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/sleep-mode.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/SleepCore.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/SleepMode.swift').read_text()
start = s.index('// MARK: - 睡眠定时核心')
end = s.index('// MARK: - 核心结束')
Path(sys.argv[1]).write_text('import Foundation\n' + s[start:end])
PY
cp scripts/sleep-mode-check.swift "$work/main.swift"
swiftc -O -o "$work/check" "$work/SleepCore.swift" "$work/main.swift"
"$work/check"
