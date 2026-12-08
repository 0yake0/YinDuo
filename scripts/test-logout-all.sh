#!/bin/bash
# 五家统一「登录才算源、退出清空痕迹」单测。
# ① 抽 YDAggLogout.swift 的 PURE 段编译，用桩模拟五家逐一：写入缓存 → 退出 → 断言
#    请求数 0、缓存里没有这家、取源不碰它、队列处理正确（正在放的不打断、别家没有的移出）、重新登录从零拉能恢复。
# ② 接线检查：所有退出入口走 signOutAndPurge，各模块都有 purgeTraces 并被 YDAggPurge 调到。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/logout-all.XXXXXX")
trap 'rm -rf "$work"' EXIT
src=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggLogout.swift
{ echo 'import Foundation'; sed -n '/\/\/ PURE BEGIN/,/\/\/ PURE END/p' "$src"; } > "$work/Pure.swift"

cat > "$work/main.swift" <<'SWIFT'
import Foundation
var passed = 0
func check(_ ok: Bool, _ msg: String) { if !ok { print("✗ 失败：" + msg); exit(1) }; passed += 1 }
typealias P = YDAggPlayability
let all = ["qishui", "netease", "qq", "kugou", "bodian"]

/// 桩：每家一个假接口，只计请求数；各模块缓存按平台存（同 YDAggToday/Mine/Explore/Search/Artist/Source）。
final class World {
    var loggedIn = Set(all)
    var requests: [String: Int] = [:]
    var caches: [String: [String: String]] = [:]   // 模块 → 平台 → 数据
    var manual: [String: String] = [:]             // song.id → 手动固定的平台
    var probed: [String: [String: Bool]] = [:]     // song.id → 平台 → 能放
    let modules = ["today", "mine", "explore", "search", "artist", "listening", "lyric", "source"]
    var lit: [String] { all.filter { loggedIn.contains($0) } }
    func isActive(_ p: String) -> Bool { loggedIn.contains(p) }
    /// 所有拉数据的地方都先过闸门。
    func fetch(_ module: String, _ p: String) {
        guard isActive(p) else { return }
        requests[p, default: 0] += 1
        caches[module, default: [:]][p] = "\(module)@\(p)#\(requests[p]!)"
    }
    func refreshAll() { for m in modules { for p in all { fetch(m, p) } } }
    func signOutAndPurge(_ p: String) {
        loggedIn.remove(p)
        for m in modules { caches[m]?[p] = nil }
        manual = manual.filter { $0.value != p }
        for k in probed.keys { probed[k]?[p] = nil }
    }
}

struct Song { let id: String; let provider: String; let alts: [String] }
let w = World()
w.refreshAll()
for p in all { check(w.requests[p] == w.modules.count, "\(p) 登录时各模块都拉了一次") }

for p in all {
    // 写入缓存：手动固定 + 探测表都指向这家
    let songs = [Song(id: "cur", provider: p, alts: []),                       // 正在放：本家，无别家
                 Song(id: "a", provider: p, alts: all.filter { $0 != p }),     // 别家都有
                 Song(id: "b", provider: p, alts: []),                         // 别家都没有
                 Song(id: "c", provider: all.first { $0 != p }!, alts: [p])]   // 别家的歌，候选里有这家
    for s in songs { w.probed[s.id] = Dictionary(uniqueKeysWithValues: (s.alts + [s.provider]).map { ($0, true) }) }
    w.manual["c"] = p
    let before = w.requests[p] ?? 0
    let old = w.modules.map { w.caches[$0]?[p] }

    w.signOutAndPurge(p)
    w.refreshAll()
    check(w.requests[p] == before, "\(p) 退出后请求数为 0")
    for m in w.modules { check(w.caches[m]?[p] == nil, "\(p) 退出后 \(m) 缓存里没有它") }
    check(!w.manual.values.contains(p), "\(p) 手动固定的选择清掉")

    // 取源：不碰这家
    let lit = w.lit
    for s in songs {
        let ranked = (w.probed[s.id] ?? [:]).map { (platform: $0.key, playable: $0.value) }.sorted { $0.platform < $1.platform }
        let t = P.tries(own: s.provider, lit: lit, aggregate: all, ranked: ranked, manual: w.manual[s.id])
        check(!t.contains(p), "\(p) 退出后 \(s.id) 取源不碰它：\(t)")
    }
    // 队列：正在放的不打断，别家没有的移出，别家有的换过去
    let states = songs.map { s -> YDAggRowState in
        let probe = (w.probed[s.id] ?? [:]).map { (platform: $0.key, playable: $0.value, listed: true) }
        return P.rowState(own: s.provider, ownName: s.provider, ownLoggedIn: false, lit: lit, aggregate: all,
                          downloaded: false, blocked: nil, rerouted: nil, probed: probe, name: { $0 })
    }
    let r = P.pruneQueue(states, current: 0)
    let kept = r.indices.map { songs[$0].id }
    check(kept == ["cur", "a", "c"], "\(p) 队列：留 cur/a/c，移出 b：\(kept)")
    check(r.current == 0, "\(p) 正在放的位置不变")
    if case .rerouted = states[1] {} else { check(false, "\(p) 别家有的那首改用别家：\(states[1])") }
    let pruned2 = P.pruneQueue(states, current: 2)   // 正在放的就是别家没有的那首：也不打断
    check(pruned2.indices == [1, 2, 3] && pruned2.current == 1, "\(p) 正在放的那首即使判死也不打断：\(pruned2)")

    // 离线下载不删，只标「来源已退出」；本地照放、不出队列
    let dl = P.rowState(own: p, ownName: p, ownLoggedIn: false, lit: lit, aggregate: all,
                        downloaded: true, blocked: nil, rerouted: nil, probed: nil, name: { $0 })
    check(dl == .localOnly(P.localNote) && dl.note == "来源已退出" && !dl.isGrey, "\(p) 已下载的歌标「来源已退出」且不置灰：\(dl)")
    check(P.pruneQueue([.normal, dl], current: 0).indices == [0, 1], "\(p) 已下载的歌留在队列")
    let live = P.rowState(own: p, ownName: p, ownLoggedIn: true, lit: all, aggregate: all,
                          downloaded: true, blocked: nil, rerouted: nil, probed: nil, name: { $0 })
    check(live == .normal, "\(p) 登录着的已下载歌照常")

    // 重新登录：从零拉，不复用旧数据
    w.loggedIn.insert(p)
    w.refreshAll()
    check(w.requests[p] == before + w.modules.count, "\(p) 重新登录后重新拉取")
    for (i, m) in w.modules.enumerated() { check(w.caches[m]?[p] != nil && w.caches[m]?[p] != old[i], "\(p) 重新登录后 \(m) 是新数据") }
    // 其他四家没被波及
    for o in all where o != p { check(w.caches["today"]?[o] != nil, "\(p) 退出不影响 \(o)") }
}
print("✓ 五家退出清痕迹 \(passed) 项通过")
SWIFT
swiftc -O -o "$work/t" "$work/Pure.swift" "$work/main.swift" 2> "$work/err.txt" || { cat "$work/err.txt"; exit 1; }
"$work/t"

fail=0
need() { grep -q -- "$2" "$1" || { echo "✗ 接线缺失：$1 应含 $2"; fail=1; }; }
B=Vendor/YinDuo-core/Sources/Coda/YinDuoBridge
need $B/YDAggPurge.swift 'public func signOutAndPurge'
need $B/YDAggPurge.swift 'public func isActive'
for m in YDAggToday YDAggMine YDAggExplore YDAggSearch YDAggArtist YDListeningModes YDAggOffline; do
  need $B/YDAggPurge.swift "$m.shared.purgeTraces(p)"
done
for f in YDAggToday YDAggMine YDAggExplore YDAggSearch YDAggArtist YDListeningMode YDAggLogout; do
  need $B/$f.swift 'func purgeTraces(_ p: String)'
done
need $B/YDAggSource.swift 'invalidateAll()'                # 探测表随平台变化清空
need App/Aggregate/AggSourceSheet.swift 'func dropUnlit'   # 手动固定 / 正在用的平台作废
need App/Song.swift 'pruneQueueAfterLogout()'
need App/Song.swift 'YDAggPlayability.pruneQueue('
need App/Aggregate/AggMinePage.swift 'signOutAndPurge(p)'
need App/PanelTabs.swift 'signOutAndPurge("qishui")'
need App/PanelTabs.swift 'signOutAndPurge(p.rawValue)'
need $B/YDListeningMode.swift 'dropSceneCache()'          # 听歌模式 UserDefaults 缓存
need $B/YDListeningMode.swift 'YDAggCore.shared.isActive("qishui")'
need $B/YDAggLogout.swift 'case localOnly(String)'         # 离线文件标「来源已退出」
need App/MusicPanel.swift 'isLocalOnly'
# App 侧直连各家接口的地方都过闸门
need App/Song.swift 'guard !hasQueue, YDAggCore.shared.isActive("qishui")'
need App/Song.swift 'cursor.hasMore, YDAggCore.shared.isActive("qishui")'
need App/Song.swift 'guard YDAggCore.shared.isActive("qishui") else { notice('
need App/Song.swift 'song.provider == "qishui", YDAggCore.shared.isActive("qishui")'
need App/AlbumCard.swift 'YDAggCore.shared.isActive(song.provider)'
need App/QishuiSource.swift 'YDAggCore.shared.isActive($0)'
need App/PlatformSources.swift 'YDAggCore.shared.isActive(song.provider)'
need App/Aggregate/AggListeningMode.swift 'core.isActive("qishui")'
[ "$(grep -c 'YDAggCore.shared.isActive' App/PanelTabs.swift)" -ge 7 ] || { echo "✗ PanelTabs 旧版各页拉数据没全过闸门"; fail=1; }
if grep -nE 'YDPlatforms\.shared\.isLoggedIn|let qishuiOn = YDQishui\.shared\.isLoggedIn' App/PanelTabs.swift App/QishuiSource.swift; then
  echo "✗ 还有按登录态（不看开关）直接拉数据的地方"; fail=1; fi
# 真实退出入口不准绕开 signOutAndPurge
if grep -nE 'core\.logout\(|YDAggCore\.shared\.logout\(|platforms\.logout\(' App --include=*.swift -r | grep -v signOutAndPurge; then
  echo "✗ 还有退出入口绕开 signOutAndPurge"; fail=1; fi
[ $fail = 0 ] && echo "✓ 接线检查通过" || exit 1
