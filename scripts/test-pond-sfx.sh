#!/bin/bash
# 水声单测（限流 / 声像 / 选样 / 划水单循环包络 / 素材 / 睡眠柔化），并用真机同一套节点图离线渲染，导出 wav（默认 build/pond-sfx/），再转 mp3 方便试听。
#   用法：scripts/test-pond-sfx.sh [导出目录]
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-build/pond-sfx}"
work=$(mktemp -d "${TMPDIR:?}/pond-sfx.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp App/PondSFXCore.swift App/PondSFXRig.swift "$work/"
cp scripts/pond-sfx-check.swift "$work/main.swift"
swiftc -O -o "$work/check" "$work/PondSFXCore.swift" "$work/PondSFXRig.swift" "$work/main.swift"
"$work/check" "$out" App/Resources/Sounds
if command -v ffmpeg >/dev/null; then
  for w in "$out"/*.wav; do ffmpeg -v error -y -i "$w" -codec:a libmp3lame -q:a 2 "${w%.wav}.mp3"; done
  echo "mp3 已导出到 $(cd "$out" && pwd)"
fi
