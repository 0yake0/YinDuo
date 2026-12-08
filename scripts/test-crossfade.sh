#!/bin/bash
# 切歌过渡单测：等功率增益曲线 / 逐采样坡 / 档位 / 起交叉时机，再用真 CrossfadeFaderUnit 离线渲染「旧硬切 / 手动 0.4s / 自然 2s」三种切歌，
# 量最大采样跳变（爆音）和最低 10ms 电平（断音）。用法：scripts/test-crossfade.sh [wav 导出目录]
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-}"
[ -n "$out" ] && mkdir -p "$out" && out=$(cd "$out" && pwd)
work=$(mktemp -d "${TMPDIR:?}/crossfade.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp App/CrossfadeCore.swift App/CrossfadeFader.swift "$work/"
cp scripts/crossfade-check.swift "$work/main.swift"
swiftc -O -o "$work/check" "$work/CrossfadeCore.swift" "$work/CrossfadeFader.swift" "$work/main.swift"
"$work/check" "$out"
