#!/bin/bash
# 待播清单：队列编辑纯规则 PlayQueueEdit 单测（抽 App/PlayQueue.swift 编译跑）。
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/play-queue.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/PlayQueue.swift').read_text()
start = s.find('\nenum PlayQueueEdit')
assert start >= 0, '缺少 PlayQueueEdit'
tests = '''
struct S: Identifiable, Equatable { let id: String }
func q(_ ids: String, _ i: Int) -> PlayQueueEdit.State<S> { .init(items: ids.map { S(id: String($0)) }, index: i) }
func ids(_ s: PlayQueueEdit.State<S>) -> String { s.items.map(\\.id).joined() }
var n = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); n += 1 }
var r = PlayQueueEdit.playNext(S(id: "x"), in: q("abcd", 1))
check(ids(r) == "abxcd" && r.index == 1, "插到当前后面")
r = PlayQueueEdit.playNext(S(id: "a"), in: q("abcd", 2))
check(ids(r) == "bcad" && r.index == 1, "已在前面：挪过来，index 跟着当前")
r = PlayQueueEdit.playNext(S(id: "d"), in: q("abcd", 1))
check(ids(r) == "abdc" && r.index == 1, "已在后面：挪到下一位")
r = PlayQueueEdit.playNext(S(id: "b"), in: q("abcd", 1))
check(ids(r) == "abcd" && r.index == 1, "就是当前：不动")
r = PlayQueueEdit.playNext(S(id: "x"), in: q("", 0))
check(ids(r) == "x" && r.index == 0, "空队列")
check(PlayQueueEdit.remove(at: 1, in: q("abcd", 1)) == nil, "当前那首不能删")
r = PlayQueueEdit.remove(at: 0, in: q("abcd", 2))!
check(ids(r) == "bcd" && r.index == 1, "删前面的 index 减一")
r = PlayQueueEdit.remove(at: 3, in: q("abcd", 1))!
check(ids(r) == "abc" && r.index == 1, "删后面的 index 不变")
r = PlayQueueEdit.move([3], to: 0, in: q("abcd", 1))
check(ids(r) == "dabc" && r.index == 2, "拖到最前，当前跟着走")
r = PlayQueueEdit.move([1], to: 4, in: q("abcd", 1))
check(ids(r) == "acdb" && r.index == 3, "拖当前那首到最后")
r = PlayQueueEdit.move([0], to: 2, in: q("abcd", 3))
check(ids(r) == "bacd" && r.index == 3, "onMove 语义：0 到 2 = 落在 b 后面")
r = PlayQueueEdit.move([9], to: 0, in: q("abcd", 1))
check(ids(r) == "abcd" && r.index == 1, "越界不动")
r = PlayQueueEdit.clearAfter(q("abcd", 1))
check(ids(r) == "ab" && r.index == 1, "清空后面的")
print("待播清单队列规则：\\(n) 项通过")
'''
Path(sys.argv[1]).write_text('import Foundation\n' + s[start:] + tests)
PY
swift "$work/main.swift"
