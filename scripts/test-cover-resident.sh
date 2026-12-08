#!/bin/bash
# 水底封面常驻：落点 / 显隐规则单测（编 App/CoverResidentLayout.swift）+ 黑胶恢复弹卡、盖板不再开窗的源码守卫
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/cover-resident.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp App/CoverResidentLayout.swift "$work/"
cat > "$work/main.swift" <<'SWIFT'
import CoreGraphics
var n = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); n += 1 }

// Duo 外屏量级：宽 420，盖板详情封面 142.8，收起下沿 110，拉开下沿 ~330，底栏上沿 ~840
let W: CGFloat = 420, detail: CGFloat = min(170, W * 0.34)
func mk(song: Bool = true, on: Bool = true, fold: Bool = false, open: Bool = false, capH: CGFloat = 70,
        align: CoverResidentLayout.Align = .left, dock: CGFloat = 840) -> CoverResidentLayout {
    CoverResidentLayout.make(hasSong: song, enabled: on, fold: fold, lidOpen: open, screenW: W, detailSide: detail,
                             peekBottom: 110, openBottom: 330, dockTop: dock, captionH: capH, align: align)
}

// 显隐
check(mk().shown && mk().captionShown, "有歌 + 开 = 常驻，字也在")
check(!mk(song: false).shown, "没歌不显示")
check(!mk(on: false).shown && !mk(on: false).captionShown, "设置关掉 = 没有水底封面")
check(!mk(fold: true).shown, "半折叠：上半屏已有封面，水底这份隐藏")
check(mk(open: true).shown, "拉开盖板封面还在（唯一一份）")
check(!mk(open: true).captionShown, "拉开盖板：盖板上有歌名，水底歌名淡掉")
check(!mk(capH: 0).captionShown, "没字图不显示字")

// 尺寸：盖板那张的 1.5–1.8 倍，≤270
let c = mk().cover
check(c.width == c.height, "正方形")
check(c.width >= detail * 1.5 && c.width <= detail * 1.8, "放大 1.5–1.8 倍：\(c.width / detail)")
check(c.width <= CoverResidentLayout.maxSide, "≤ 270")
// 位置：不被顶部歌词行挡、不压底栏
check(c.minY >= 110 + 10, "在盖板收起下沿下面")
check(mk().caption.maxY <= 840, "歌名不压底栏")
check(mk().caption.minY > c.maxY, "歌名在封面下方")
check(c.minX == CoverResidentLayout.padX, "靠左对齐盖板内容左边距")
let cc = mk(align: .center).cover
check(abs(cc.midX - W / 2) < 0.5, "居中")
// 拉开盖板：封面往下让到盖板下面
let o = mk(open: true).cover
check(o.minY >= 330, "拉开时封面在盖板下沿下面，不被玻璃盖住")
// 小屏 / 底栏很高：缩小也不压底栏
let tight = mk(dock: 420)
check(tight.cover.width >= CoverResidentLayout.minSide, "不小于最小边")
check(tight.cover.width < c.width, "空间不够时缩小")
check(tight.cover.maxY + CoverResidentLayout.captionGap + 70 <= 420 - CoverResidentLayout.gap + 0.5 || tight.cover.width == CoverResidentLayout.minSide,
      "空间不够时缩到不压底栏")
// 半折叠封面流：水底封面浏览态也不浮上来（规则里不再看浏览态）
let pondR = CGRect(x: 0, y: 460, width: W, height: 420)
let fp = CoverResidentLayout.foldPond(hasSong: true, enabled: true, pond: pondR, dockTop: 840, captionH: 70, align: .left)
check(fp.shown && fp.captionShown, "半折叠封面流：水底封面 + 歌名一直在")
check(!CoverResidentLayout.foldPond(hasSong: false, enabled: true, pond: pondR, dockTop: 840, captionH: 70, align: .left).shown, "半折叠没歌不显示")
check(!CoverResidentLayout.foldPond(hasSong: true, enabled: false, pond: pondR, dockTop: 840, captionH: 70, align: .left).shown, "半折叠设置关掉不显示")
check(fp.cover.minY >= pondR.minY && fp.caption.minY > fp.cover.maxY, "半折叠封面在水池里、歌名在封面下")
print("cover-resident: \(n) checks passed")
SWIFT
swiftc -O -o "$work/check" "$work/CoverResidentLayout.swift" "$work/main.swift"
"$work/check"

# 源码守卫
fail() { echo "FAIL: $1"; exit 1; }
grep -q 'onCoverLong: { set(album: !albumOpen) }' App/MusicDock.swift || fail "长按黑胶要打开专辑卡（点黑胶 = 听歌模式）"
! grep -q 'tapVinyl\|fromVinyl' App/MusicDock.swift App/CoverSink.swift || fail "黑胶沉底残留"
grep -q 'coverLongFired = true; onCoverLong()' App/MusicDock.swift || fail "黑胶：点 = 听歌模式，长按 = 专辑卡"
! grep -q 'detailCoverRect.insetBy\|stirsCover' App/LyricLid.swift || fail "盖板不再开窗"
grep -q 'Toggle("水底封面"' App/PondPicker.swift || fail "设置里要有「水底封面」开关"
grep -q '"水面反光"' App/PondPicker.swift || fail "设置里要有「水面反光」滑条"
grep -q 'defaultGlare = 0.45' App/CoverSink.swift || fail "反光默认 0.45"
echo "cover-resident: source guards passed"
