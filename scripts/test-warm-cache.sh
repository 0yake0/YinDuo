#!/bin/bash
# 秒开缓存纯规则单测：抽 App/WarmCache.swift 里 WARM PURE 段编译跑。
# 测：LRU 淘汰顺序、30 首 / 800MB 上限、退出登录清这家、离线下载不重复缓存、冷启动只起一首、兜底补位、推荐追加去重、安全文件名。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/warm-cache.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/WarmCache.swift').read_text()
a, b = s.find('// WARM PURE BEGIN'), s.find('// WARM PURE END')
assert a >= 0 and b > a, '缺少 WARM PURE 段'
tests = r'''
var n = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); n += 1 }
func e(_ id: String, _ t: Double, mb: Int64 = 10, p: String = "qishui", own: String? = nil) -> WarmEntry {
    WarmEntry(id: id, provider: own ?? p, trackID: id, title: id, artist: "a", album: "", coverURL: nil, duration: 200,
              lrc: "", words: "", translation: "", platform: p, audioFile: id + ".mp3", coverFile: nil,
              bytes: mb * 1024 * 1024, lastPlayed: t)
}
let agg = ["qishui", "netease", "qq", "kugou", "bodian"]

// 落缓存条件
check(WarmRules.shouldCache(platform: "qishui", played: 10, downloaded: false, alreadyCached: false, aggregate: agg), "放够 10 秒的汽水歌要缓存")
check(!WarmRules.shouldCache(platform: "qishui", played: 9.9, downloaded: false, alreadyCached: false, aggregate: agg), "不到 10 秒不缓存")
check(!WarmRules.shouldCache(platform: "qishui", played: 60, downloaded: true, alreadyCached: false, aggregate: agg), "离线下载的不重复缓存")
check(!WarmRules.shouldCache(platform: "local", played: 60, downloaded: false, alreadyCached: false, aggregate: agg), "出声的是本地下载：不缓存")
check(!WarmRules.shouldCache(platform: "cache", played: 60, downloaded: false, alreadyCached: false, aggregate: agg), "缓存来的不再缓存")
check(!WarmRules.shouldCache(platform: "qq", played: 60, downloaded: false, alreadyCached: true, aggregate: agg), "已缓存的不重复")
check(!WarmRules.shouldCache(platform: "demo", played: 60, downloaded: false, alreadyCached: false, aggregate: agg), "演示歌不缓存")

// LRU 排序
let s1 = WarmRules.sorted([e("a", 1), e("b", 3), e("c", 2)])
check(s1.map(\.id) == ["b", "c", "a"], "新的在前")

// 30 首上限：删最旧的
var many: [WarmEntry] = []
for i in 0..<35 { many.append(e("s\(i)", Double(i), mb: 1)) }
var r = WarmRules.evict(many)
check(r.keep.count == 30, "最多 30 首")
check(r.drop.count == 5, "多出 5 首")
check(Set(r.drop.map(\.id)) == Set(["s0", "s1", "s2", "s3", "s4"]), "删的是最旧的 5 首")
check(r.keep.first?.id == "s34", "最新的留第一")

// 800MB 上限
let big = [e("x1", 1, mb: 300), e("x2", 2, mb: 300), e("x3", 3, mb: 300)]
r = WarmRules.evict(big)
check(r.keep.map(\.id) == ["x3", "x2"], "800MB：留最新两首 600MB")
check(r.drop.map(\.id) == ["x1"], "800MB：删最旧的")
let total = r.keep.reduce(Int64(0)) { $0 + $1.bytes }
check(total <= WarmRules.maxBytes, "总量不超 800MB")
r = WarmRules.evict([e("y1", 1, mb: 800), e("y2", 2, mb: 1)])
check(r.keep.map(\.id) == ["y2"], "加上最旧那首会超：删它")
r = WarmRules.evict([e("z1", 1), e("z2", 2)], maxCount: 30, maxBytes: 5 * 1024 * 1024)
check(r.keep.isEmpty && r.drop.count == 2, "单首就超上限：都不留")

// 退出登录清这家
let mix = [e("q1", 1, p: "qishui"), e("n1", 2, p: "netease"), e("k1", 3, p: "kugou", own: "qishui"), e("n2", 4, p: "netease", own: "qq")]
let pr = WarmRules.purge(mix, platform: "qishui")
check(Set(pr.drop.map(\.id)) == ["q1", "k1"], "汽水退出：出声是汽水、本家是汽水的都删")
check(Set(pr.keep.map(\.id)) == ["n1", "n2"], "别家的留着")
let pq = WarmRules.purge(mix, platform: "qq")
check(pq.drop.map(\.id) == ["n2"], "QQ 退出：本家是 QQ 的也删")
check(WarmRules.purge(mix, platform: "bodian").drop.isEmpty, "没登录过的家：不动")

// 只用亮着的
let u = WarmRules.usable(mix, lit: ["netease"], aggregate: agg)
check(u.map(\.id) == ["n1"], "只用出声平台和本家都亮着的")
check(WarmRules.usable(mix, lit: agg, aggregate: agg).count == 4, "全亮：全能用")

// 冷启动只起一首：随机、避开最近放的那首；其余缓存只当兜底
struct Seq: RandomNumberGenerator { var x: UInt64 = 7; mutating func next() -> UInt64 { x = x &* 6364136223846793005 &+ 1; return x } }
var g = Seq()
var pool: [WarmEntry] = []
for i in 0..<20 { pool.append(e("p\(i)", Double(i))) }
let pick = WarmRules.startPick(pool, rng: &g)
check(pick != nil, "有缓存就挑一首")
check(pick?.id != "p19", "不挑最近放的那首（免得每次进 App 都是同一首）")
check(WarmRules.startPick([e("only", 1)], rng: &g)?.id == "only", "只有一首：就是它")
check(WarmRules.startPick([], rng: &g) == nil, "空缓存：不起播")
var picked = Set<String>()
for _ in 0..<20 { if let p = WarmRules.startPick(pool, rng: &g) { picked.insert(p.id) } }
check(picked.count > 1, "每次进 App 随机一首")
check(!picked.contains("p19"), "随机池里永远没有最近那首")
let backup = WarmRules.startBackup(pool, excluding: pick!.id, rng: &g)
check(backup.count == 19, "兜底 = 除已起的这首之外全部")
check(!backup.map(\.id).contains(pick!.id), "兜底不含正在放的这首")
check(WarmRules.startBackup([e("only", 1)], excluding: "only", rng: &g).isEmpty, "只剩一首：兜底为空")

// 推荐追加去重
check(WarmRules.appendDistinct(["a", "b"], ["b", "c", "c", "d"]) == ["c", "d"], "追加：已有的和重复的跳过")
check(WarmRules.appendDistinct([], ["x"]) == ["x"], "空队列照加")

// 推荐的歌插在兜底缓存前面：保证「下一首是推荐」
check(WarmRules.feedInsertIndex(["pick", "w1", "w2"], current: 0, backup: ["w1", "w2"]) == 1, "有兜底歌：插在兜底前面 = 紧跟当前这首，下一首就是推荐")
check(WarmRules.feedInsertIndex(["pick", "w1"], current: 0, backup: []) == nil, "没兜底：接队尾")
check(WarmRules.feedInsertIndex(["pick", "w1"], current: 1, backup: ["w1"]) == 2, "正在放兜底歌：插在它后面，不打断当前")
check(WarmRules.feedInsertIndex([], current: 0, backup: []) == nil, "空队列：接队尾")

// 安全文件名
let n1 = WarmRules.safeName("qishui:123/../x"), n2 = WarmRules.safeName("qishui_123_.._x")
check(!n1.contains("/") && !n1.contains(":") && !n1.contains(".."), "无路径字符")
check(n1 != n2, "清洗后同名也靠哈希区分")
check(WarmRules.safeName("qishui:1") == WarmRules.safeName("qishui:1"), "稳定")
check(!WarmRules.safeName("网易:歌").contains("网"), "非 ASCII 换掉")
check(WarmRules.mbText(5 * 1024 * 1024 / 2) == "2.5 MB" && WarmRules.mbText(123 * 1024 * 1024) == "123 MB", "大小文字")

// json 往返
let enc = try! JSONEncoder().encode(e("j", 9, p: "qq"))
check((try! JSONDecoder().decode(WarmEntry.self, from: enc)) == e("j", 9, p: "qq"), "json 往返一致")

print("test-warm-cache: \(n) 项通过")
'''
Path(sys.argv[1]).write_text('import Foundation\n' + s[a:b] + tests)
PY
swiftc -O "$work/main.swift" -o "$work/t" 2>&1 | grep -v warning || true
"$work/t"
