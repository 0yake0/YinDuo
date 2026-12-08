#!/bin/bash
# 新工作目录 / 新克隆第一次用：拉子模块、装 git 钩子、生成 Xcode 工程。
# YinDuo.xcodeproj 不入库，由 project.yml 生成；之后切分支、合并、拉代码时钩子会自动重新生成。
set -euo pipefail
cd "$(dirname "$0")/.."
git submodule update --init
git config core.hooksPath scripts/githooks
scripts/gen-project.sh -q
echo "就绪：YinDuo.xcodeproj 已生成"
