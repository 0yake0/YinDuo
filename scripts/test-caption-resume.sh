#!/bin/bash
# 回前台水底歌名错位：编 PondCover.swift（PondCoverAnimator）做纯计算单测 + CoverSink 后台缓存的源码守卫
#  1. 乱序回调：进后台时排版连变几次（宽度 418→903→418、落点不同），读图异步、回调乱序回来，
#     最终歌名字图 / 落点必须是最后一次 setCover 要的那份，不能被过时回调挂成 pending 换上
#  2. 回到当前内容：已有过时 pending 时，最新请求就是正在显示的那份 → pending 作废，只挪落点
#  3. 后台换歌：后台排版出的字图被作废，回前台按前台排版重交（resume）
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/caption-resume.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp Packages/PondKit/Sources/PondKit/Simulation/PondCover.swift "$work/"
# PondCover.swift 用到渲染器里的 PondCoverFrame 结构体：原样摘出来一起编
{ echo "import CoreGraphics"; echo "import simd"
  awk '/^struct PondCoverFrame \{/{f=1} f{print} f&&/^\}/{exit}' Packages/PondKit/Sources/PondKit/Rendering/PondRenderer.swift
} > "$work/Frame.swift"
cat > "$work/main.swift" <<'SWIFT'
import CoreGraphics
var n = 0
func check(_ ok: Bool, _ msg: String) { precondition(ok, msg); n += 1 }
func img(_ w: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    return ctx.makeImage()!
}
let cover = img(8)
let fg = CGRect(x: 24, y: 379.17, width: 418, height: 76)      // 前台排版
let bgW = CGRect(x: 24, y: 592, width: 903, height: 76)         // 后台快照排版（宽屏）
let bgW2 = CGRect(x: 24, y: 418, width: 903, height: 76)
let K418 = "起风了|演示|font|418|left", K903 = "起风了|演示|font|903|left"
func settle(_ c: PondCoverAnimator) { for _ in 0..<200 { c.step(dt: 1.0 / 60) } }

// 前台落定
let c = PondCoverAnimator()
c.wantShown = true
let r0 = c.nextRequest()
check(c.deliver(r0, image: cover, key: "c.jpg", caption: img(418), captionKey: K418, captionRect: fg), "首次交货")
settle(c)
check(c.settled && c.captionRect == fg, "前台落定")

// 1. 进后台：两次宽屏排版请求（异步），然后回到前台排版（同内容 → 同步 moveCaption，也领号）
let rA = c.nextRequest()   // 903 / 592
let rB = c.nextRequest()   // 903 / 418
let rC = c.nextRequest()   // 回前台：418，isShowing → moveCaption
c.moveCaption(fg)
// 读图回调乱序晚回来
check(!c.deliver(rB, image: cover, key: "c.jpg", caption: img(903), captionKey: K903, captionRect: bgW2), "过时回调 B 丢弃")
check(!c.deliver(rA, image: cover, key: "c.jpg", caption: img(903), captionKey: K903, captionRect: bgW), "过时回调 A 丢弃")
check(!c.hasPendingSwap, "没有挂上过时换装")
settle(c)
check(c.captionRect == fg, "歌名落点 = 最后一次（前台）排版：\(c.captionRect)")
check(c.isShowing(key: "c.jpg", captionKey: K418), "字图仍是前台宽度那张")
_ = rC

// 2. 老路径：已经挂上过时 pending（比如旧版本 / 别的入口），最新内容 = 当前显示 → pending 作废
let d = PondCoverAnimator()
d.wantShown = true
d.setContent(cover, key: "c.jpg", caption: img(418), captionKey: K418, captionRect: fg)
settle(d)
d.setContent(cover, key: "c.jpg", caption: img(903), captionKey: K903, captionRect: bgW)   // 过时 → pending
check(d.hasPendingSwap, "过时内容挂成了 pending")
d.setContent(cover, key: "c.jpg", caption: img(418), captionKey: K418, captionRect: fg)    // 最新 = 当前
check(!d.hasPendingSwap && d.captionRect == fg, "回到当前内容：pending 作废、落点 = 最新")
settle(d)
check(d.isShowing(key: "c.jpg", captionKey: K418) && d.captionRect == fg, "不会浮走换成过时字图")

// 3. 后台换歌：后台出的新歌（宽屏排版）请求被回前台的请求作废，最终是前台排版的新歌
let e = PondCoverAnimator()
e.wantShown = true
e.setContent(cover, key: "c.jpg", caption: img(418), captionKey: K418, captionRect: fg)
settle(e)
let N903 = "小幸运|演示|font|903|left", N418 = "小幸运|演示|font|418|left"
let b1 = e.nextRequest()     // 后台：新歌 + 宽屏
let b2 = e.nextRequest()     // 回前台：新歌 + 前台
check(e.deliver(b2, image: cover, key: "d.jpg", caption: img(418), captionKey: N418, captionRect: fg), "前台请求交货")
check(!e.deliver(b1, image: cover, key: "d.jpg", caption: img(903), captionKey: N903, captionRect: bgW), "后台请求晚回来被丢")
settle(e)
check(e.isShowing(key: "d.jpg", captionKey: N418) && e.captionRect == fg, "后台换歌回前台：新歌 + 前台排版")
print("caption-resume: \(n) checks passed")
SWIFT
swiftc -O -o "$work/check" "$work/PondCover.swift" "$work/Frame.swift" "$work/main.swift"
"$work/check"

# 源码守卫
fail() { echo "FAIL: $1"; exit 1; }
grep -q 'let req = cover.nextRequest()' Packages/PondKit/Sources/PondKit/UI/PondView.swift || fail "setCover 要领号"
grep -q 'cover.deliver(req' Packages/PondKit/Sources/PondKit/UI/PondView.swift || fail "读图回调按号交货"
grep -q 'if controller.suspended' App/CoverSink.swift || fail "后台期间排版不往鱼池推"
grep -q 'CoverSink.shared.resume()' App/YinDuoApp.swift || fail "回前台补交"
echo "caption-resume: source guards passed"
