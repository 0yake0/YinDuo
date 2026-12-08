#!/bin/bash
# 退出平台后跳歌单测：登录 → 退出 → 选源 → 播放决策。
# ① 把 YinDuoBridge/YDAggLogout.swift 里 PURE 段原样抽出来编译（不碰网络、不碰 App 数据），模拟：
#    五家登录 → 退出汽水 → 每首歌的行状态（置灰 / 改用 / 照常）→ 取源顺序（退出的平台不出现）→
#    进队列（判死的不进）→ 播放循环（失败后跳过判死的、连续失败到上限就停）→ 重新登录全恢复。
#    断言：不会连续跳歌（连续失败 ≤ 上限，且判死的一首都不进队列），没有替代音源的歌置灰并写明原因。
# ② 接线检查：选源 / 播放 / 列表行 / 退出登录 真的用上了这些规则（防止以后被改回去）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/agg-logout.XXXXXX")
trap 'rm -rf "$work"' EXIT

src=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggLogout.swift
grep -q '// PURE BEGIN' "$src" && grep -q '// PURE END' "$src" || { echo "✗ $src 缺 PURE 段"; exit 1; }
{ echo 'import Foundation'; sed -n '/\/\/ PURE BEGIN/,/\/\/ PURE END/p' "$src"; } > "$work/Pure.swift"

cat > "$work/main.swift" <<'SWIFT'
import Foundation
var passed = 0
func check(_ ok: Bool, _ msg: String) { if !ok { print("✗ 失败：" + msg); exit(1) }; passed += 1 }

typealias P = YDAggPlayability
let all = ["qishui", "netease", "qq", "kugou", "bodian"]
let names = ["qishui": "汽水", "netease": "网易云", "qq": "QQ", "kugou": "酷狗", "bodian": "波点"]
func name(_ p: String) -> String { names[p] ?? p }

/// 一首歌 + 它在别家的情况（listed = 别家搜得到；playable = 别家能放）。
struct Song { let id: String; let provider: String; let others: [String: (listed: Bool, playable: Bool)] }

/// 模拟 App：登录状态 + 判死 / 改用缓存（同 YDAggOffline）+ 探测结果（同 YDAggSource.table，只问亮着的平台）。
final class World {
    var loggedIn: Set<String>
    var enabled: Set<String> = Set(all)
    var blocked: [String: String] = [:]
    var rerouted: [String: String] = [:]
    var probed: [String: [(platform: String, playable: Bool, listed: Bool)]] = [:]
    init(_ logged: Set<String>) { loggedIn = logged }
    var lit: [String] { all.filter { loggedIn.contains($0) && enabled.contains($0) } }
    /// 平台亮灭一变：缓存全清（同 YDAggOffline.reset / YDAggSource.invalidateAll）。
    func platformsChanged() { blocked = [:]; rerouted = [:]; probed = [:] }
    func probe(_ s: Song) {
        // 修复后：只问亮着的平台（本家灭了不问）。
        probed[s.id] = lit.filter { $0 != s.provider }.map { p in
            let o = s.others[p] ?? (false, false); return (p, o.playable, o.listed)
        } + (lit.contains(s.provider) ? [(s.provider, true, true)] : [])
    }
    func state(_ s: Song) -> YDAggRowState {
        P.rowState(own: s.provider, ownName: name(s.provider), ownLoggedIn: loggedIn.contains(s.provider),
                   lit: lit, aggregate: all, downloaded: false, blocked: blocked[s.id], rerouted: rerouted[s.id],
                   probed: probed[s.id], name: name)
    }
    /// 取源（同 AggPlayback.load）：按 tries 顺序试，成功 = 平台；一家都不行 = nil 并判死。
    func load(_ s: Song) -> String? {
        probe(s)
        let ranked = (probed[s.id] ?? []).map { (platform: $0.platform, playable: $0.playable) }
        let order = P.tries(own: s.provider, lit: lit, aggregate: all, ranked: ranked, manual: nil)
        for p in order {
            let ok = p == s.provider ? lit.contains(p) : (s.others[p]?.playable ?? false)
            if ok { if p != s.provider { rerouted[s.id] = p }; return p }
        }
        if !lit.contains(s.provider), case .blocked(let why) = state(s) { blocked[s.id] = why }
        else if !lit.contains(s.provider) { blocked[s.id] = P.offReason(name: name(s.provider), loggedIn: loggedIn.contains(s.provider)) }
        return nil
    }
}

/// 播放一组歌（同 SongPlayer.playList + jump 失败分支）。返回（进队列的、放成功的[(歌, 平台)]、最长连续失败、怎么结束）。
func play(_ w: World, _ songs: [Song], start: Int = 0, lookAhead: Int = 8)
    -> (queue: [String], played: [(String, String)], maxStreak: Int, end: String) {
    guard let kept = P.keepInQueue(songs.map(w.state), start: start) else { return ([], [], 0, "refused") }
    let q = kept.indices.map { songs[$0] }
    var i = kept.start, streak = 0, maxStreak = 0, played: [(String, String)] = []
    var steps = 0
    while steps < 100 {
        steps += 1
        if let p = w.load(q[i]) {
            played.append((q[i].id, p)); streak = 0
            guard let n = P.nextIndex(after: i, count: q.count, blocked: { _ in false }) else { return (q.map(\.id), played, maxStreak, "end") }
            i = n; continue
        }
        streak += 1; maxStreak = max(maxStreak, streak)
        // 本家退出导致的失败：先把后面几首查清（同 YDAggOffline.settleAll）
        for s in q.dropFirst(i + 1).prefix(lookAhead) where !w.lit.contains(s.provider) { w.probe(s); if case .blocked(let why) = w.state(s) { w.blocked[s.id] = why } }
        switch P.afterFailure(at: i, count: q.count, streak: streak, blocked: { if case .blocked = w.state(q[$0]) { return true } else { return false } }) {
        case .next(let j): i = j
        case .stop: return (q.map(\.id), played, maxStreak, "stop")
        case .end: return (q.map(\.id), played, maxStreak, "end")
        }
    }
    return (q.map(\.id), played, maxStreak, "loop")
}

// 歌单：汽水歌单里的 6 首（典型场景：聚合今日 / 歌单 / 搜索 / 待播里汽水来源的歌）
let none: [String: (listed: Bool, playable: Bool)] = [:]
let qsOnly1 = Song(id: "qishui:1", provider: "qishui", others: none)                                     // 只有汽水有
let qsOnly2 = Song(id: "qishui:2", provider: "qishui", others: ["qq": (true, false)])                    // QQ 有但要 VIP
let qsAlsoQQ = Song(id: "qishui:3", provider: "qishui", others: ["qq": (true, true), "kugou": (true, true)])
let qsOnly3 = Song(id: "qishui:4", provider: "qishui", others: none)
let qsAlsoNE = Song(id: "qishui:5", provider: "qishui", others: ["netease": (true, true)])
let neSong = Song(id: "netease:6", provider: "netease", others: ["qishui": (true, true)])
let list = [qsOnly1, qsOnly2, qsAlsoQQ, qsOnly3, qsAlsoNE, neSong]

// ── 1 登录五家：全部照常，汽水歌走汽水
let w = World(Set(all))
check(list.allSatisfy { w.state($0) == .normal }, "登录时全部照常")
check(P.tries(own: "qishui", lit: w.lit, aggregate: all, ranked: [], manual: nil) == ["qishui"], "登录时本家兜底")
var r = play(w, list)
check(r.queue.count == 6 && r.played.count == 6 && r.maxStreak == 0, "登录时 6 首全放：\(r)")

// ── 2 退出汽水
w.loggedIn.remove("qishui"); w.platformsChanged()
check(!w.lit.contains("qishui"), "退出后汽水不再亮")
check(w.state(qsOnly1) == .offUnknown("汽水未登录"), "退出后先标「汽水未登录」")
check(w.state(qsOnly1).isGrey && w.state(qsOnly1).note == "汽水未登录", "未查前置灰 + 原因")
check(w.state(neSong) == .normal, "网易云的歌不受影响")

// ── 3 选源：退出的汽水不再出现在任何顺序里（哪怕之前探到它排第一 / 手动选过它）
let stale = [(platform: "qishui", playable: true), (platform: "qq", playable: true)]
let t1 = P.tries(own: "qishui", lit: w.lit, aggregate: all, ranked: stale, manual: "qishui")
check(t1 == ["qq"], "退出后：旧探测 / 手动的汽水都不试，只试 QQ：\(t1)")
check(P.tries(own: "qishui", lit: w.lit, aggregate: all, ranked: [], manual: nil).isEmpty, "退出后别家没结果 = 一家都不试（不回汽水兜底）")
check(P.tries(own: "netease", lit: w.lit, aggregate: all, ranked: stale, manual: nil) == ["qq", "netease"], "网易云的歌：可播的 QQ 在前，本家兜底，汽水不出现")
check(P.tries(own: "local", lit: [], aggregate: all, ranked: [], manual: nil) == ["local"], "本地 / 演示歌不受登录影响")
check(P.usable("probe", lit: [], aggregate: all) && !P.usable("qishui", lit: ["qq"], aggregate: all), "usable 口径")

// ── 4 探测后的行状态：有替代 = 改用；没有 = 置灰 + 原因
for s in list { w.probe(s) }
check(w.state(qsAlsoQQ) == .rerouted("QQ"), "有替代：改用 QQ（按平台顺序 QQ 先于酷狗）")
check(!w.state(qsAlsoQQ).isGrey && w.state(qsAlsoQQ).note == "改用QQ", "改用的不置灰，小字「改用QQ」")
check(w.state(qsAlsoNE) == .rerouted("网易云"), "有替代：改用网易云")
check(w.state(qsOnly1) == .blocked("汽水未登录，别家没有这首"), "没替代：置灰「汽水未登录，别家没有这首」")
check(w.state(qsOnly2) == .blocked("汽水未登录，别家也放不了"), "别家有但放不了：「别家也放不了」")
check(w.state(qsOnly1).isGrey && w.state(qsOnly2).isGrey, "没替代的都置灰")

// ── 5 进队列：判死的不进；点的那首判死 = 不放
let keep = P.keepInQueue(list.map(w.state), start: 2)!
check(keep.indices == [2, 4, 5] && keep.start == 0, "判死的 3 首不进队列，起点跟着挪：\(keep)")
check(P.keepInQueue(list.map(w.state), start: 0) == nil, "点没替代的那首：不放（给原因）")

// ── 6 播放决策：退出后放汽水歌单（还没探测过，最坏情况）——不会连续跳歌
let w2 = World(Set(all)); w2.loggedIn.remove("qishui"); w2.platformsChanged()
r = play(w2, list)
check(r.end != "loop", "不会死循环")
check(r.maxStreak <= P.maxFailStreak, "连续失败不超过上限 \(P.maxFailStreak)：\(r.maxStreak)")
check(r.played.map(\.1) == ["qq", "netease", "netease"], "能放的都放了且改用别家：\(r.played)")
check(!r.played.contains { $0.1 == "qishui" }, "一首都没走汽水")
check(w2.blocked.keys.sorted() == ["qishui:1", "qishui:2", "qishui:4"], "没替代的三首被判死（之后置灰）：\(w2.blocked.keys.sorted())")
// 失败后的跳转：第 0 首失败 → 一步跳过已判死的第 1 首，直接到第 2 首
check(P.afterFailure(at: 0, count: 6, streak: 1, blocked: { $0 == 1 }) == .next(2), "跳过已判死的，直接到下一首能放的")
check(P.afterFailure(at: 4, count: 6, streak: 1, blocked: { $0 == 5 }) == .end, "后面都判死 = 结束，不再往下跳")
check(P.afterFailure(at: 0, count: 6, streak: P.maxFailStreak, blocked: { _ in false }) == .stop, "连续失败到上限 = 停")

// ── 7 只登汽水 → 退出：一家都不亮，所有汽水歌直接置灰、点了也不放（之前的「一直跳」问题）
let w3 = World(["qishui"]); w3.loggedIn.remove("qishui"); w3.platformsChanged()
check(w3.state(qsAlsoQQ) == .blocked("汽水未登录"), "一家都不亮：直接置灰「汽水未登录」")
r = play(w3, list.filter { $0.provider == "qishui" })
check(r.end == "refused" && r.played.isEmpty && r.maxStreak == 0, "一家都不亮：不进队列、零跳歌：\(r)")

// ── 8 关掉（不是退出）：原因写「已关闭」
let w4 = World(Set(all)); w4.enabled.remove("qishui"); w4.platformsChanged()
check(w4.state(qsOnly1) == .offUnknown("汽水已关闭"), "关掉的平台：「汽水已关闭」")
check(P.offReason(name: "QQ", loggedIn: false) == "QQ未登录", "其它平台同样口径")

// ── 9 待播里已选中汽水音源的歌（rerouted / manual 都指向汽水）→ 退出后重新选源，不静默跳
w.rerouted["qishui:3"] = "qishui"
check(w.state(qsAlsoQQ) == .rerouted("QQ"), "记着的「改用汽水」失效，按探测改用 QQ")
w.rerouted["qishui:3"] = nil

// ── 10 重新登录：全部恢复
w.loggedIn.insert("qishui"); w.platformsChanged()
check(list.allSatisfy { w.state($0) == .normal }, "重新登录后全部恢复照常")
check(P.keepInQueue(list.map(w.state), start: 0)!.indices.count == 6, "重新登录后 6 首都进队列")
check(P.tries(own: "qishui", lit: w.lit, aggregate: all, ranked: stale, manual: "qishui") == ["qishui", "qq"], "重新登录后汽水重新当音源")

// ── 11 文案
check(YDAggRowState.normal.note == nil && !YDAggRowState.normal.isGrey, "照常无小字")
check(YDAggRowState.rerouted("QQ").note == "改用QQ", "改用文案")

print("退出平台后跳歌：\(passed) 项通过")
SWIFT

swiftc -O -o "$work/t" "$work/Pure.swift" "$work/main.swift" 2> "$work/err.txt" || { cat "$work/err.txt"; exit 1; }
"$work/t"

# ② 接线检查
fail=0
need() { grep -q -- "$2" "$1" || { echo "✗ 接线缺失：$1 应含 $2"; fail=1; }; }
B=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge
need $B/YDAggSource.swift '!YDAggCore.allPlatforms.contains(song.provider)'      # 本家灭了不再探测
need $B/YDAggSource.swift 'YDAggPlayability.usable($0.platform'                  # ranked 只留亮着的
need $B/YDAggSource.swift 'invalidateAll()'                                       # 平台变化清探测缓存
need $B/YDAggLogout.swift 'MusicAccountManager.shared.remove(item)'              # 退出汽水删存号
need App/Aggregate/AggSourceSheet.swift 'YDAggPlayability.tries('                # 取源顺序
need App/Aggregate/AggSourceSheet.swift 'func dropUnlit'                         # 手动选的平台退出后作废
need App/Song.swift 'YDAggPlayability.keepInQueue('                              # 判死的不进队列
need App/Song.swift 'YDAggPlayability.afterFailure('                             # 失败后决策
need App/Song.swift 'platformsChanged()'                                          # 平台变化：停推荐流、丢预取
need App/MusicPanel.swift 'AggOfflineNote(state: state)'                         # 列表行置灰 + 原因
need App/Aggregate/AggSearchPage.swift 'AggOfflineNote(state: state)'
need App/PlayQueuePage.swift 'AggOfflineNote(state: offline.state(s))'           # 待播
need App/Aggregate/AggMinePage.swift 'signOutAndPurge(p)'                            # 退出入口统一
need App/PanelTabs.swift 'signOutAndPurge("qishui")'
grep -q 'add(song.provider, song, 0)' App/Aggregate/AggSourceSheet.swift && { echo "✗ 又回到无条件本家兜底"; fail=1; }
[ $fail = 0 ] || exit 1
echo "退出平台后跳歌：接线检查 14 项通过"
