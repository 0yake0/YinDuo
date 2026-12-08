#!/bin/bash
# 改完代码一键预览：增量编译 → 装进 Duo 模拟器 → 启动 → 截外屏。
# 用法：SIM=<UDID> scripts/sim-preview.sh [输出png] [KEY=VALUE ...]   例：scripts/sim-preview.sh /tmp/a.png YD_PANEL=1
set -euo pipefail
cd "$(dirname "$0")/.."
SIM=${SIM:?用 SIM=<模拟器 UDID> 指定要装的模拟器}
OUT=${1:-build/sim-shot.png}; shift || true
xcrun simctl bootstatus "$SIM" -b >/dev/null 2>&1 || true
scripts/gen-project.sh -q >/dev/null
xcodebuild -project YinDuo.xcodeproj -scheme YinDuo -sdk iphonesimulator \
  -destination "id=$SIM" -derivedDataPath build/sim build CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES 2>&1 \
  | grep -E "error:|BUILD (SUCC|FAIL)" | sort -u
APP=build/sim/Build/Products/Debug-iphonesimulator/YinDuo.app
xcrun simctl install "$SIM" "$APP"
ENVS=()
for kv in "$@"; do ENVS+=("SIMCTL_CHILD_$kv"); done
env ${ENVS[@]+"${ENVS[@]}"} xcrun simctl launch --terminate-running-process "$SIM" me.rrmm.yinduo >/dev/null
sleep "${WAIT:-4}"
xcrun simctl io "$SIM" screenshot --display=1 "$OUT" >/dev/null 2>&1
echo "$OUT"
