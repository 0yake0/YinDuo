#!/bin/bash
# 音乐频谱带动鱼池（不吓跑鱼）单测：PondKit 的场景逻辑 + App/PondBeat.swift 的纯逻辑段（环、6 段频谱、起拍、映射）一起编译运行。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/pond-beat.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/BeatCore.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/PondBeat.swift').read_text()
start = s.index('// MARK: - 节拍分析核心')
end = s.index('// MARK: - 核心结束')
Path(sys.argv[1]).write_text('import Accelerate\nimport Foundation\nimport os\n' + s[start:end])
PY
K=Packages/PondKit/Sources/PondKit
cp scripts/pond-beat-check.swift "$work/main.swift"
swiftc -O -o "$work/check" \
  "$K/Simulation/PondScene.swift" "$K/Catalog/PondTheme.swift" "$K/Catalog/FishSpecies.swift" \
  "$work/BeatCore.swift" "$work/main.swift"
"$work/check"
