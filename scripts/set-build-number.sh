#!/bin/bash
# 编译时把 CFBundleVersion 写成「当前提交在主线上的提交数」，各分支不再手改 build 号。
# 发版只从 main 发，所以线上 build 号单调递增；工作区有未提交改动时照样用当前提交数。
set -euo pipefail
cd "${SRCROOT:-$(dirname "$0")/..}"
n=$(git rev-list --count --first-parent HEAD 2>/dev/null || echo 1)
plist="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $n" "$plist"
if [ -n "${DWARF_DSYM_FOLDER_PATH:-}" ] && [ -f "${DWARF_DSYM_FOLDER_PATH}/${DWARF_DSYM_FILE_NAME:-x}/Contents/Info.plist" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $n" "${DWARF_DSYM_FOLDER_PATH}/${DWARF_DSYM_FILE_NAME}/Contents/Info.plist" || true
fi
echo "build 号 = $n"
