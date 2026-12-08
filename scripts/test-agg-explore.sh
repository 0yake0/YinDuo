#!/bin/bash
# 歌单广场 + 排行榜单测：
# ① 分类 chip 排序（推荐/热门钉前，其余按平台数，同数保上游顺序，去重）；
# ② 每家挑「热歌榜」的关键字规则（不拿飙升/新歌凑数）；
# ③ 热歌合榜：跨平台同一首合成一行、记上榜平台和名次、多家上榜排前、同家重复不重复计；
# ④ 播放量小字；⑤ 推进页右滑遇横向货架的让位规则；⑥ 接线检查（入口、面板内推、复用详情页）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/agg-explore.XXXXXX")
trap 'rm -rf "$work"' EXIT

bridge=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggExplore.swift
today=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggToday.swift

# 纯函数：YDAggExploreRules 整段 + YDAggToday 的 songKey（合榜认同一首歌用它）。
start=$(grep -n '^public enum YDAggExploreRules' "$bridge" | cut -d: -f1)
end=$(grep -n '// END 纯函数' "$bridge" | cut -d: -f1)
[ -n "$start" ] && [ -n "$end" ] || { echo "缺少 YDAggExploreRules 纯函数段"; exit 1; }
ks=$(grep -n 'public nonisolated static func songKey' "$today" | cut -d: -f1)
ke=$(grep -n '// END 融合日推' "$today" | cut -d: -f1)
{
  echo 'import Foundation'
  sed -n "${start},${end}p" "$bridge"
  echo '}'
  echo 'enum YDAggToday {'
  sed -n "${ks},$((ke - 1))p" "$today"
  echo '}'
} > "$work/Rules.swift"

# 手势规则：PanelGestureRules 整段。
gs=$(grep -n '^enum PanelGestureRules' App/PanelGestures.swift | cut -d: -f1)
ge=$(awk -v s="$gs" 'NR>s && /^}/ {print NR; exit}' App/PanelGestures.swift)
{ echo 'import Foundation'; sed -n "${gs},${ge}p" App/PanelGestures.swift; } > "$work/Gestures.swift"

cat > "$work/main.swift" <<'SWIFT'
import Foundation
var passed = 0
func check(_ ok: Bool, _ msg: String) { if !ok { print("✗ 失败：" + msg); exit(1) }; passed += 1 }
typealias R = YDAggExploreRules

// ① chip 排序
let chips = R.orderChips([("推荐歌单", 5), ("最新", 1), ("热门歌单", 2), ("华语", 3), ("ACG", 1), ("流行", 3), ("摇滚", 2), ("华语", 1)])
check(chips == ["推荐歌单", "热门歌单", "华语", "流行", "摇滚", "最新", "ACG"], "推荐/热门钉前，其余按平台数降序、同数保持原顺序、去重：\(chips)")
check(R.orderChips([("摇滚", 1), ("推荐歌单", 1)]) == ["推荐歌单", "摇滚"], "推荐歌单即使只有一家也钉最前")
check(R.orderChips([]).isEmpty, "没分类不崩")

// ② 挑热歌榜
check(R.hotChartIndex(["飙升榜", "新歌榜", "热歌榜", "原创榜"]) == 2, "网易云挑「热歌榜」不挑飙升")
check(R.hotChartIndex(["酷狗飙升榜", "酷狗TOP500", "酷狗新歌榜"]) == 1, "酷狗挑 TOP500（大小写不敏感）")
check(R.hotChartIndex(["飙升榜", "新歌榜", "热歌榜", "流行指数榜"]) == 2, "QQ 热歌榜优先于流行指数")
check(R.hotChartIndex(["汽水飙升榜", "汽水新歌榜"]) == nil, "没有热歌榜返回 nil，不拿别的榜凑数")
check(R.hotChartIndex(["波点热门榜", "新歌榜"]) == 0, "波点「热门」也算")
check(R.hotChartIndex(["TOP500", "视频号热歌榜", "飙升榜"]) == 0, "酷狗实测：视频号热歌榜是渠道榜，选 TOP500")
check(R.hotChartIndex(["欧美热歌榜", "热歌榜"]) == 1, "语种热歌榜不算总热歌榜")

// ③ 合榜
struct S { let id: String; let title: String; let artist: String }
func k(_ s: S) -> String { YDAggToday.songKey(title: s.title, artist: s.artist) }
let ne = [S(id: "ne1", title: "晴天", artist: "周杰伦"), S(id: "ne2", title: "稻香", artist: "周杰伦"), S(id: "ne3", title: "孤勇者", artist: "陈奕迅")]
let qq = [S(id: "qq1", title: "孤勇者", artist: "陈奕迅"), S(id: "qq2", title: "晴 天", artist: "周杰伦 / 杨瑞代"), S(id: "qq3", title: "晴天", artist: "周杰伦")]
let kg = [S(id: "kg1", title: "Hello", artist: "Adele"), S(id: "kg2", title: "孤勇者", artist: "陈奕迅")]
let m = R.mergeHot([("netease", ne), ("qq", qq), ("kugou", kg)], key: k, depth: 50)
check(m.count == 4, "同一首跨平台合成一行：4 首（晴天/稻香/孤勇者/Hello），实际 \(m.count)")
check(m[0].item.title == "孤勇者" && m[0].platforms == ["netease", "qq", "kugou"] && m[0].ranks == [3, 1, 2], "三家上榜的排第一，平台按用户顺序、名次对应")
check(m[1].item.id == "ne1" && m[1].platforms == ["netease", "qq"] && m[1].ranks == [1, 2], "两家上榜排第二；歌用第一家那份；同家重复（qq3）不重复计")
check(m[2].item.title == "Hello" && m[3].item.title == "稻香", "单家上榜按名次：Hello(#1) 在 稻香(#2) 前")
let shallow = R.mergeHot([("netease", ne), ("qq", qq)], key: k, depth: 1)
check(shallow.count == 2 && shallow.allSatisfy { $0.platforms.count == 1 }, "depth 只取每家前 N 首")
check(R.mergeHot([(String, [S])](), key: k).isEmpty, "没榜不崩")

// ④ 播放量
check(R.playCountText(9_999) == "9999", "万以下原样")
check(R.playCountText(12_000) == "1.2万" && R.playCountText(30_000) == "3万", "万：一位小数、整数去 .0")
check(R.playCountText(340_000_000) == "3.4亿" && R.playCountText(100_000_000) == "1亿", "亿")

// ⑤ 推进页右滑遇横向货架
check(PanelGestureRules.shelfKeepsSwipe(offsetX: 120, insetLeft: 0), "chips 已往左滚过：右划先让 chips 滚回来，不返回")
check(!PanelGestureRules.shelfKeepsSwipe(offsetX: 0, insetLeft: 0), "chips 在最左：右划返回")
check(!PanelGestureRules.shelfKeepsSwipe(offsetX: -16, insetLeft: 16), "带左内边距在最左也算到头")
check(PanelGestureRules.mode(dx: 30, dy: 5, backEnabled: true, inScroll: true, atTop: false) == .back, "推进页（backEnabled）右划 = 返回")
print("歌单广场 + 排行榜：\(passed) 项通过")
SWIFT

swiftc -O -o "$work/t" "$work/Rules.swift" "$work/Gestures.swift" "$work/main.swift" 2>&1 | grep -v "warning:" || true
[ -x "$work/t" ] || { echo "单测编译失败"; exit 1; }
"$work/t"

# ⑥ 接线检查
fail() { echo "✗ 接线：$1"; exit 1; }
grep -q 'AggExploreEntries()' App/Aggregate/AggTodayPage.swift || fail "今天页底部没放入口"
awk '/offPlatforms$/{a=NR} /AggExploreEntries\(\)/{b=NR} END{exit !(a && b && b>a)}' App/Aggregate/AggTodayPage.swift || fail "入口要在今天页最下面（平台分组之后）"
grep -q 'AggExplorePage(player: player, route: route' App/MusicDock.swift || fail "MusicDock 没有面板内推页"
grep -q 'backEnabled: songMenu.queueOpen || (!paletteOpen && !explore.stack.isEmpty)' App/MusicDock.swift || fail "推进页没开右滑返回"
grep -q 'AggTodayListDetail(player: player, list: l' App/Aggregate/AggExplorePage.swift || fail "歌单/榜单详情要复用今天页详情页"
grep -q 'ExploreCategoryModel.shared(title)' "$bridge" || fail "歌单流要复用上游 ExploreCategoryModel"
grep -q 'ExploreCategory.all(of: providers' "$bridge" || fail "分类要复用上游 ExploreCategory.all"
if grep -n '\.sheet' App/Aggregate/AggExplorePage.swift; then fail "不弹 sheet"; fi
git -C Vendor/YinDuo-core diff --quiet HEAD -- Sources/Coda/Features Sources/Coda/Core || fail "上游原版文件被改了"
echo "接线检查：8 项通过"
