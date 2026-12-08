#!/bin/bash
# 生成 YinDuo.xcodeproj（xcodegen）。汽水音效内核 Packages/QishuiTuner 存在就带上，不存在就跳过（该功能自动关闭）。
# 用法：scripts/gen-project.sh [xcodegen 其它参数，如 -q]
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -f Packages/QishuiTuner/Package.swift ]; then export YD_QISHUI=true; else export YD_QISHUI=false; fi
xcodegen generate "$@"
