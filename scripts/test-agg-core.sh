#!/bin/bash
# 多平台聚合骨架：搜索历史（最近在前 / 去重 / 20 条上限 / 空词不记）单测。
# 抽 Vendor/.../YinDuoBridge/YDAggCore.swift 里的 YDSearchHistory 编译跑（UserDefaults 用独立 suite，不碰 App 数据）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/agg-core.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggCore.swift').read_text()
start = s.find('/// 搜索历史')
assert start >= 0, '缺少 YDSearchHistory'
tests = '''
@MainActor func run() {
    let suite = "agg-core-test-\\(UUID().uuidString)"
    let d = UserDefaults(suiteName: suite)!
    defer { d.removePersistentDomain(forName: suite) }
    let h = YDSearchHistory(defaults: d)
    precondition(h.items.isEmpty, "初始为空")
    h.add("晴天"); h.add("稻香"); h.add("  晴天 ")
    precondition(h.items == ["晴天", "稻香"], "最近在前 + 去重 + 去首尾空格")
    h.add("   ")
    precondition(h.items.count == 2, "空词不记")
    for i in 0..<30 { h.add("词\\(i)") }
    precondition(h.items.count == 20 && h.items.first == "词29", "最多 20 条，最新在最前")
    h.remove("词29")
    precondition(h.items.first == "词28" && h.items.count == 19, "单条删除")
    precondition(YDSearchHistory(defaults: d).items == h.items, "存进 UserDefaults，重开还在")
    h.clear()
    precondition(h.items.isEmpty && YDSearchHistory(defaults: d).items.isEmpty, "一键清空")
    precondition(YDSearchHistory.adding("a", to: ["b", "a", "c"], limit: 2) == ["a", "b"], "纯函数：前置去重截断")
    print("聚合骨架·搜索历史：8 项通过")
}
MainActor.assumeIsolated { run() }
'''
Path(sys.argv[1]).write_text('import Foundation\nimport Combine\n' + s[start:] + tests)
PY
swift "$work/main.swift"
