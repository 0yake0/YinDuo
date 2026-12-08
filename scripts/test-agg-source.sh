#!/bin/bash
# 聚合④ 播放源/换源/红心：选源排序（可播 → 音质 → 平台顺序）、档位映射、歌手拆分、红心同步文案 单测。
# 抽 Vendor/.../YinDuoBridge/YDAggSource.swift 里「纯函数」段编译跑，不碰网络和 App 数据。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/agg-source.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggSource.swift').read_text()
start = s.find('    // MARK: 纯函数（')
end = s.find('    // MARK: 纯函数 end')
assert start >= 0 and end > start, '缺少纯函数段'
tests = r'''
typealias S = Pure
let order = ["qishui", "netease", "qq", "kugou", "bodian"]
func rank(_ p: String) -> Int { order.firstIndex(of: p) ?? order.count }
func pick(_ items: [(platform: String, tier: Int, playable: Bool)]) -> [String] {
    S.order(items, rank: rank).map { items[$0].platform }
}
// 1 音质最高的优先，哪怕平台排在后面
precondition(pick([("netease", 3, true), ("qq", 4, true), ("kugou", 2, true)]) == ["qq", "netease", "kugou"], "最高音质优先")
// 2 同档按平台顺序
precondition(pick([("kugou", 4, true), ("qq", 4, true), ("netease", 4, true)]) == ["netease", "qq", "kugou"], "同档按 order")
// 3 不可播的排最后，即使档位记得高
precondition(pick([("qq", 4, false), ("kugou", 1, true)]) == ["kugou", "qq"], "可播在前")
// 4 不在 order 里的平台同档排最后
precondition(pick([("xx", 3, true), ("bodian", 3, true)]) == ["bodian", "xx"], "未知平台同档垫底")
// 5 空列表
precondition(pick([]).isEmpty, "空列表")
// 6 档位映射与上游 AudioQualityOption.unified 同口径
precondition(S.tier("standard") == 1 && S.tier("higher") == 2 && S.tier("exhigh") == 2, "标准/高品质")
precondition(S.tier("lossless") == 3 && S.tier("hires") == 4 && S.tier("jymaster") == 4 && S.tier("sky") == 4, "无损/Hi-Res/网易音效档")
precondition(S.tier("??") == 0 && S.label(0) == "—", "未知档")
precondition(S.label(4) == "Hi-Res" && S.label(3) == "无损" && S.label(2) == "高品质" && S.label(1) == "标准", "档名")
// 7 歌手拆分（跨平台匹配用主唱）
precondition(S.artists("周杰伦 / 方文山") == ["周杰伦", "方文山"], "斜杠拆分")
precondition(S.artists("A、B&C") == ["A", "B", "C"], "顿号 & 拆分")
precondition(S.artists("  ") == [], "空歌手")
// 8 红心同步文案
precondition(S.likeSummary(ok: 4, failed: 0, liked: true) == "已同步 4 个平台", "全成功")
precondition(S.likeSummary(ok: 3, failed: 1, liked: true) == "已同步 3 个平台 · 1 个失败", "部分失败")
precondition(S.likeSummary(ok: 2, failed: 0, liked: false) == "已取消 2 个平台", "取消红心")
precondition(S.likeSummary(ok: 0, failed: 2, liked: true) == "2 个平台都失败了", "全失败")
precondition(S.likeSummary(ok: 0, failed: 0, liked: true) == "没有已登录的平台", "无平台")
precondition(S.likeSummary(ok: 2, failed: 0, missing: 3, liked: true) == "已同步 2 个平台", "没这首不算失败")
precondition(S.likeSummary(ok: 0, failed: 0, missing: 4, liked: true) == "已登录的平台都没有这首", "全都没有")
print("聚合④·播放源/红心：19 项通过")
'''
body = s[start:end].replace('public nonisolated static', 'static')
Path(sys.argv[1]).write_text('import Foundation\nenum Pure {\n' + body + '}\n' + tests)
PY
swift "$work/main.swift"
