#!/bin/bash
# 半折叠上半屏「封面流」纯规则 + 倒影落点：从 App/CoverFlow.swift 抽出 CoverFlowRules 单测
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/coverflow.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
s = Path('App/CoverFlow.swift').read_text()
start = s.find('enum CoverFlowRules {')
assert start >= 0, '缺少封面流规则 CoverFlowRules'
end = s.index('\n}\n', start) + 3
lid = Path('App/LyricLid.swift').read_text()
fs = lid.find('enum FoldCoverStyle')
assert fs >= 0, '缺少 FoldCoverStyle'
fe = lid.index('\n}\n', fs) + 3
# 半折叠两态（播放落水 / 浏览连排）的纯规则：状态切换、往下滑判定、6 秒超时、落水静音区
mode = ''
for head in ('enum FoldFlowPhase', 'enum FoldFlowModeRules', 'struct LidDropHush'):
    ms = s.find(head)
    assert ms >= 0, '缺少 ' + head
    mode += s[ms:s.index('\n}\n', ms) + 3]
Path(sys.argv[1]).write_text('import CoreGraphics\nimport Foundation\n' + lid[fs:fe] + s[start:end] + mode + '''
func eased(_ t: CGFloat) -> CGFloat { t < 0.4 ? 0.5 * pow(t / 0.4, 1.7) : 1 - 0.5 * pow((1 - t) / 0.6, 2.55) }
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.0001 }
var n = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); n += 1 }

// 样式
check(FoldCoverStyle.allCases.map(\\.name) == ["完整封面", "铺满裁剪", "封面流", "完全虚化"], "样式顺序：封面流排在铺满裁剪后面")
check(FoldCoverStyle(rawValue: "blur") == .blur && FoldCoverStyle(rawValue: "flow") == .flow, "旧存档 rawValue 不变")
check(FoldCoverStyle.allCases.filter(\\.castsReflection) == [.whole, .fill, .flow], "只有封面类样式投倒影")

// 可见窗口
check(CoverFlowRules.window(center: 5, count: 20, reach: 3) == 2..<9, "中间左右各 reach 张")
check(CoverFlowRules.window(center: 0, count: 20, reach: 3) == 0..<4, "队头左边不越界")
check(CoverFlowRules.window(center: 19, count: 20, reach: 3) == 16..<20, "队尾右边不越界")
check(CoverFlowRules.window(center: 0, count: 0, reach: 3).isEmpty, "空队列不画")
check(CoverFlowRules.window(center: 0, count: 1, reach: 3) == 0..<1, "只有一首就一张")

// 跟手
check(near(CoverFlowRules.shift(dx: -50, pitch: 100, hasPrev: true, hasNext: true), 0.5), "左拖半张 = 往下一首挪半张")
check(near(CoverFlowRules.shift(dx: 50, pitch: 100, hasPrev: true, hasNext: true), -0.5), "右拖半张 = 往上一首挪半张")
check(near(CoverFlowRules.shift(dx: -100, pitch: 100, hasPrev: true, hasNext: true), 1), "一张以内 1:1 跟手")
check(CoverFlowRules.shift(dx: -300, pitch: 100, hasPrev: true, hasNext: true) < 1.5, "一次最多挪一张，越过去有阻尼")
check(near(CoverFlowRules.shift(dx: -50, pitch: 100, hasPrev: true, hasNext: false), 0.1), "队尾往后拖只走 1/5")
check(near(CoverFlowRules.shift(dx: 50, pitch: 100, hasPrev: false, hasNext: true), -0.1), "队头往前拖只走 1/5")

// 松手：1/3 阈值 + 甩动
check(CoverFlowRules.commit(dx: -40, predicted: -45, pitch: 100, hasPrev: true, hasNext: true) == 1, "拖过 1/3 张切下一首")
// CD 架收拢态：一个书脊宽一张、不限张数；甩一下按预测落点一次滑好多张，夹在队列里
check(near(CoverFlowRules.stackShift(dx: -300, pitch: 20, center: 10, count: 40), 15), "收拢态拖 300pt = 挪 15 张")
check(CoverFlowRules.stackShift(dx: -2000, pitch: 20, center: 10, count: 40) < 50, "拖过队尾有阻尼（不足 1:1 的 100 张）")
check(CoverFlowRules.stackCommit(dx: -100, predicted: -500, pitch: 20, center: 10, count: 40) == 15, "甩一下滑过多张")
check(CoverFlowRules.stackCommit(dx: -100, predicted: -5000, pitch: 20, center: 10, count: 40) == 29, "甩太狠停在队尾")
check(CoverFlowRules.stackCommit(dx: 100, predicted: 5000, pitch: 20, center: 3, count: 40) == -3, "往回甩停在队头")
check(CoverFlowRules.stackCommit(dx: -4, predicted: -6, pitch: 20, center: 3, count: 40) == 0, "动一点点不挪")
check(CoverFlowRules.commit(dx: 40, predicted: 45, pitch: 100, hasPrev: true, hasNext: true) == -1, "拖过 1/3 张切上一首")
check(CoverFlowRules.commit(dx: -30, predicted: -32, pitch: 100, hasPrev: true, hasNext: true) == 0, "不到 1/3 弹回")
check(CoverFlowRules.commit(dx: -20, predicted: -80, pitch: 100, hasPrev: true, hasNext: true) == 1, "快速甩动按预测落点切")
check(CoverFlowRules.commit(dx: -8, predicted: -80, pitch: 100, hasPrev: true, hasNext: true) == 0, "手指只动一点点不算甩")
check(CoverFlowRules.commit(dx: -20, predicted: 80, pitch: 100, hasPrev: true, hasNext: true) == 0, "甩的方向反了不切")
check(CoverFlowRules.commit(dx: -60, predicted: -60, pitch: 100, hasPrev: true, hasNext: false) == 0, "队尾没有下一首")
check(CoverFlowRules.commit(dx: 60, predicted: 60, pitch: 100, hasPrev: false, hasNext: true) == 0, "队头没有上一首")

// 翻面
check(near(CoverFlowRules.flip(turns: 0, eased: eased), 0), "静止正面")
check(near(CoverFlowRules.flip(turns: 1, eased: eased), 2), "翻一次 = 背面（上游 flip 2）")
check(near(CoverFlowRules.flip(turns: 2, eased: eased), 4), "再翻一次接着转回正面")
check(near(CoverFlowRules.flip(turns: 0.4, eased: eased), 1), "上游缓动：40% 时刚好侧立")
check(!CoverFlowRules.showsBack(0) && !CoverFlowRules.showsBack(0.9) && CoverFlowRules.showsBack(1.1), "过了侧立才换背面")
check(CoverFlowRules.showsBack(2) && !CoverFlowRules.showsBack(3.1) && !CoverFlowRules.showsBack(4), "转过第二个侧立回正面")
check(near(CoverFlowRules.spreadFlip(0), 0) && near(CoverFlowRules.spreadFlip(2), 1) && near(CoverFlowRules.spreadFlip(4), 0), "翻到背面时邻居推开最多，转回来收拢")
check(CoverFlowRules.spreadFlip(1) > 0.6 && CoverFlowRules.spreadFlip(1) < 0.8, "侧立时推开一部分")

// 倒影落点
let upper = CGSize(width: 400, height: 420)
check(CoverFlowRules.coverRect(style: .blur, upper: upper, flow: nil) == nil, "完全虚化不投倒影")
let whole = CoverFlowRules.coverRect(style: .whole, upper: upper, flow: nil)!
check(whole.width == 364 && whole.midX == 200 && whole.midY == 210, "完整封面：居中、扣掉羽化")
let fill = CoverFlowRules.coverRect(style: .fill, upper: upper, flow: nil)!
check(fill.width == 420 && fill.midX == 200 && fill.midY == 210, "铺满裁剪：长边正方形居中")
let flow = CoverFlowRules.coverRect(style: .flow, upper: upper, flow: (CGPoint(x: 200, y: 150), 180))!
check(flow == CGRect(x: 110, y: 60, width: 180, height: 180), "封面流：中间那张")
check(CoverFlowRules.coverRect(style: .flow, upper: upper, flow: nil) == nil, "封面流还没排好不投")
check(CoverFlowRules.coverRect(style: .whole, upper: .zero, flow: nil) == nil, "没有上半屏不投")
// 两态切换：上半屏横着拖 = 进浏览态 / 浏览；竖着拖只有浏览态在中间那张上往下才算
typealias M = FoldFlowModeRules
check(M.intent(phase: .playing, horizontal: true, down: false, inFlow: true, onCenter: false) == .enterBrowse, "播放态左右滑 = 进浏览态")
check(M.intent(phase: .playing, horizontal: true, down: false, inFlow: true, onCenter: true) == .enterBrowse, "播放态在中间左右滑也是进浏览态")
check(M.intent(phase: .browsing, horizontal: true, down: false, inFlow: true, onCenter: false) == .browse, "浏览态左右滑 = 挪光标")
check(M.intent(phase: .playing, horizontal: false, down: true, inFlow: true, onCenter: true) == .none, "播放态往下滑不起播")
check(M.intent(phase: .browsing, horizontal: false, down: true, inFlow: true, onCenter: true) == .dropDrag, "浏览态在中间那张往下滑 = 按进水里")
check(M.intent(phase: .browsing, horizontal: false, down: true, inFlow: true, onCenter: false) == .none, "不在中间那张上往下滑不算")
check(M.intent(phase: .browsing, horizontal: false, down: false, inFlow: true, onCenter: true) == .none, "往上滑不算")
check(M.intent(phase: .browsing, horizontal: true, down: false, inFlow: false, onCenter: false) == .none, "底部信息条上的拖动归换样式")
check(M.tap(phase: .browsing, onCenter: true) == .play, "浏览态点中间那张 = 直接播放")
check(M.tap(phase: .browsing, onCenter: false) == .exitBrowse, "浏览态点空白 = 回播放态")
check(M.tap(phase: .playing, onCenter: true) == .toggleHalo, "播放态点按照旧切字体背景")
check(M.moveCursor(3, by: 1, count: 10) == 4 && M.moveCursor(3, by: -1, count: 10) == 2, "光标挪一张")
check(M.moveCursor(9, by: 1, count: 10) == 9 && M.moveCursor(0, by: -1, count: 10) == 0, "光标不越过队列两头")
check(M.moveCursor(5, by: 1, count: 0) == 0, "空队列光标归零")
check(M.playTarget(cursor: 4, playing: 2, count: 10) == 4, "光标在别的歌上：跳过去播")
check(M.playTarget(cursor: 2, playing: 2, count: 10) == nil, "光标就是正在放的：不重新加载")
check(M.playTarget(cursor: 12, playing: 2, count: 10) == nil && M.playTarget(cursor: 0, playing: 0, count: 0) == nil, "越界 / 空队列不跳")
check(M.pondCover(fold: true, stage: true, phase: .playing), "半折叠封面流播放态：下半屏放水底封面")
check(M.pondCover(fold: true, stage: true, phase: .browsing), "浏览态水底封面不浮上来，一直留着")
check(!M.pondCover(fold: true, stage: false, phase: .playing), "不是封面流样式不放")

// 往下滑的判定
check(M.dropsToPlay(dx: 0, dy: 70, predictedDy: 70), "往下滑 70pt 起播")
check(!M.dropsToPlay(dx: 0, dy: 60, predictedDy: 80), "不够远也不够快：弹回")
check(M.dropsToPlay(dx: 0, dy: 30, predictedDy: 160), "往下甩得够快也算")
check(!M.dropsToPlay(dx: 0, dy: 20, predictedDy: 200), "手指只动一点点不算甩")
check(!M.dropsToPlay(dx: 80, dy: 75, predictedDy: 75), "斜着拖（主要是横的）不算")
check(!M.dropsToPlay(dx: 0, dy: -90, predictedDy: -200), "往上不算")
check(M.dropsToPlay(dx: 30, dy: 72, predictedDy: 72), "稍微带点横向还算竖着往下")

// 6 秒超时
check(!M.timedOut(lastTouch: 100, now: 105.9), "5.9 秒还没到")
check(M.timedOut(lastTouch: 100, now: 106), "停手 6 秒回播放态")
check(near(CGFloat(M.remaining(lastTouch: 100, now: 102)), 4) && M.remaining(lastTouch: 100, now: 110) == 0, "剩余时间不为负")

// 让开 / 歌词空档 / 晃动
let push = M.push(screenW: 400, side: 180, firstX: 112)
check(push >= 90, "两侧至少让开半张")
check(near(M.spreadX(1, push: push, amount: 1), push) && near(M.spreadX(-2, push: push, amount: 1), -push), "两侧往外推同样多，远的不再多推")
check(M.spreadX(1, push: push, amount: 0) == 0, "浏览态不推")
let lw = M.lyricWidth(screenW: 400, side: 180, firstX: 112, push: push)
check(lw >= 400 * 0.45 - 24 && lw <= 400 - 56, "歌词空档：至少屏宽 45% 扣边，不超过屏宽 - 56")
check(M.lyricWidth(screenW: 300, side: 200, firstX: 10, push: 0) == 160, "空档太窄时保底 160")
// 浏览态字幕
check(M.captionOpacity(distance: 0, spread: 0) == 1, "中间那张字幕全显")
check(near(CGFloat(M.captionOpacity(distance: 0.5, spread: 0)), 0.5), "拖到一半两张字幕交叉淡")
check(M.captionOpacity(distance: 1, spread: 0) == 0 && M.captionOpacity(distance: -2, spread: 0) == 0, "两侧不画字幕")
check(M.captionOpacity(distance: 0, spread: 1) == 0, "播放态字幕藏起来（歌名在水底）")
check(M.captionScale(room: 200, height: 80) == 0.75, "空间够：最多缩到 0.75")
check(near(M.captionScale(room: 48, height: 80), 0.6), "空间不够按比例缩")
check(M.captionScale(room: 5, height: 80) == 0.4 && M.captionScale(room: 50, height: 0) == 0.75, "保底 0.4，没字图不出怪值")
// 播放态歌词块：信息条没了，用到折痕
let fy = M.lyricFocusY(slotTop: 46, slotMid: 163, foldH: 450)
check(fy > 163, "信息条空出来：歌词比专辑中心更往下")
check(fy + M.lyricBlockBelow <= 450 + 0.001, "后两句不压过折痕")
check(near(fy - M.lyricBlockAbove - 46, 450 - (fy + M.lyricBlockBelow)), "整块在 [专辑顶, 折痕] 里居中")
check(near(M.lyricFocusY(slotTop: 20, slotMid: 120, foldH: 200), 200 - M.lyricBlockBelow), "矮的时候：先保后两句不过折痕")
check(near(CGFloat(M.tiltDegrees(12 * .pi / 180)), 8), "陀螺仪 12° → 专辑 8°")
check(near(CGFloat(M.tiltDegrees(-1)), -8), "超出也只晃 ±8°")
check(M.parallax(0) > M.parallax(1) && near(M.parallax(3), M.parallax(1)), "近的晃得多、远的晃得少")

// 落水静音区：进浏览态那句提前落水，浏览期间唱完的不显示、不落；换歌 / 往回拖不误伤
var h = LidDropHush(forcedID: 3, forcedText: "第三句", forcedAt: 50, from: 50)
check(h.end(id: 3, text: "第三句", end: 53, t: 50) == 50, "进浏览态正在显示的那句马上落水")
check(h.end(id: 3, text: "别的歌第三句", end: 53, t: 50) == 53, "同号不同句不提前落")
check(h.end(id: 3, text: "第三句", end: 53, t: 20) == 53, "往回拖到前面：不提前落")
check(!h.silenced(id: 3, text: "第三句", end: 53, t: 55), "提前落水那句不算静音（要落字）")
check(h.silenced(id: 4, text: "第四句", end: 57, t: 58), "浏览期间唱完的句子静音")
check(!h.silenced(id: 2, text: "第二句", end: 49, t: 58), "进浏览前唱完的照旧")
check(!h.silenced(id: 4, text: "第四句", end: 57, t: 30), "往回拖到静音区前：不静音")
h.until = 60
check(h.silenced(id: 4, text: "第四句", end: 57, t: 61), "回播放态后：浏览期间那几句不补落")
check(!h.silenced(id: 6, text: "第六句", end: 63, t: 61), "回播放态时正在唱的那句照常显示")
check(LidDropHush.stageLine(t: 51, ends: [10, 20, 52, 60]) == 2, "舞台句 = 第一句还没唱完的")
check(LidDropHush.stageLine(t: 70, ends: [10, 20]) == nil, "唱完了没有舞台句")
check(LidDropHush().isEmpty && !h.isEmpty, "空静音区不改歌词")
print("封面流与倒影规则：\\(n) 项通过")
''')
PY
swift "$work/main.swift"
