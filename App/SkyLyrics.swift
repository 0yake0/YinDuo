import PondKit
import SwiftUI

/// 空中歌词：一次只有一行。字从画面外飘进来（大小错落），跟着演唱逐字点亮；
/// 这一行唱完，字依次从空中坠落，越落越小（远离镜头），水面上的影子向落点收拢，
/// 落到水面那一刻交给鱼池（溅水花 → 入水下沉 → 鱼来吃）。
/// 全部动画都是歌曲时间的纯函数——暂停即冻结，拖进度不会乱；唯一的副作用是"落水"只触发一次。
@MainActor
final class SkyLyrics {
    struct Glyph {
        let key: Int
        let ch: String
        let size: CGFloat
        let home: CGPoint
        let rot: Double
        let from: CGPoint
        let ctrl: CGPoint
        let fromRot: Double
        let fromScale: CGFloat
        let land: CGPoint
        let landScale: CGFloat
        let tumble: Double
        let order: Int
        let count: Int
    }

    struct Item {
        let ch: String
        let size: CGFloat
        let pos: CGPoint
        let scale: CGFloat
        let rot: Double
        let alpha: Double
        let lit: Double
        let shadow: CGPoint?
        let shadowAlpha: Double
        let shadowScale: CGFloat
    }

    struct Stage: Equatable {
        var sky: CGRect     // 字悬停的区域（折叠 = 上半屏，平放 = 池子上方的空中）
        var pond: CGRect    // 池子在屏幕上的位置
        var fold: Bool
        var font: String
    }

    static let shadowOffset = CGPoint(x: 26, y: 44)
    private var cache: [Int: [Glyph]] = [:]
    private var stage: Stage?
    private var landed = Set<Int>()
    private var lastT: Double = -10

    static let enterLead = 0.9
    static let enterDur = 0.55
    static let fallDur = 0.8
    /// 逐字坠落间隔：整行总间隔封顶 0.3 秒，长句也不会拖慢换行
    static func stagger(_ n: Int) -> Double { min(0.045, 0.3 / Double(max(n, 1))) }

    /// 上一行全部离开天空（落到一半）之后，下一行才允许飞进来——任何时刻天上只有一行。
    static func enterStart(_ l: LyricLine, prev: LyricLine?) -> Double {
        let want = l.start - enterLead
        guard let p = prev else { return want }
        // 上一行最后一个字开始往下掉（离开歌词区）即可飞入
        let prevGone = p.end - 0.06 + Double(p.text.count) * stagger(p.text.count) + fallDur * 0.3
        return max(want, prevGone)
    }

    func frame(t: Double, lines: [LyricLine], stage st: Stage, controller: PondController) -> [Item] {
        if stage != st { cache.removeAll(); stage = st }
        // 拖进度 / 重新开始：之前的字算已经落过了，不补放
        if abs(t - lastT) > 1.0 {
            landed.removeAll()
            for l in lines where l.end + Self.fallDur + Double(l.text.count) * Self.stagger(l.text.count) < t {
                for i in 0..<l.text.count { landed.insert(l.id * 1000 + i) }
            }
        }
        lastT = t
        var out: [Item] = []
        for (li, l) in lines.enumerated() {
            let n = l.text.count
            let enter0 = Self.enterStart(l, prev: li > 0 ? lines[li - 1] : nil)
            guard t >= enter0 - 0.1,
                  t < l.end + Self.fallDur + Double(n) * Self.stagger(n) + 0.1 else { continue }
            let glyphs = cache[l.id] ?? layout(l, st)
            cache[l.id] = glyphs
            let singDur = max(0.6, (l.end - l.start) * 0.8)
            let progress = (t - l.start) / singDur
            for g in glyphs {
                if landed.contains(g.key) { continue }
                let enterStart = enter0 + Double(g.order) * 0.025
                let e = (t - enterStart) / Self.enterDur
                if e <= 0 { continue }
                let fallStart = l.end - 0.06 + Double(g.order) * Self.stagger(g.count)
                let f = (t - fallStart) / Self.fallDur
                let lit = clamp(progress * Double(g.count) - Double(g.order))
                if f >= 1 {
                    landed.insert(g.key)
                    let p = CGPoint(x: g.land.x - st.pond.minX, y: g.land.y - st.pond.minY)
                    controller.land(g.ch, at: p, fontSize: Float(g.size * g.landScale), font: st.font,
                                    rotation: Float(g.rot + g.tumble))
                    continue
                }
                if f > 0 {
                    // 坠落：x 匀缓、y 重力加速，越落越小（远离镜头），开始时轻轻一顿
                    let ff = f
                    let fx = ease(ff)
                    let fy = ff * ff
                    var pos = CGPoint(x: mix(g.home.x, g.land.x, fx), y: mix(g.home.y, g.land.y, fy))
                    pos.y -= sin(min(ff / 0.25, 1) * .pi) * 8 * (1 - ff)
                    let sc = mix(1, g.landScale, CGFloat(ff * ff * (3 - 2 * ff)))
                    // 影子：从远处、淡、大 → 收拢到落点、变实
                    let sh = st.fold ? CGPoint(x: g.land.x + (1 - ff) * 28, y: g.land.y + (1 - ff) * 20)
                                     : CGPoint(x: mix(g.home.x + Self.shadowOffset.x, g.land.x + 2, CGFloat(ff)),
                                               y: mix(g.home.y + Self.shadowOffset.y, g.land.y + 3, CGFloat(ff)))
                    let inPond = !st.fold || pos.y > st.pond.minY - 140
                    out.append(Item(ch: g.ch, size: g.size, pos: pos, scale: sc, rot: g.rot + g.tumble * ff,
                                    alpha: 1, lit: 1, shadow: inPond ? sh : nil,
                                    shadowAlpha: (st.fold ? ff * 0.55 : 0.5 + ff * 0.3),
                                    shadowScale: sc * (1.25 - 0.25 * CGFloat(ff))))
                    continue
                }
                // 飞入：二次贝塞尔弧线 + 回弹缩放；到位后轻轻浮动
                let ee = clamp(e)
                let k = easeOutCubic(ee)
                let a = 1 - k
                var pos = CGPoint(x: a * a * g.from.x + 2 * a * k * g.ctrl.x + k * k * g.home.x,
                                  y: a * a * g.from.y + 2 * a * k * g.ctrl.y + k * k * g.home.y)
                pos.y += sin(t * 1.7 + Double(g.order) * 0.9) * 2.2 * ee
                let sc = mix(g.fromScale, 1, CGFloat(easeOutBack(ee)))
                out.append(Item(ch: g.ch, size: g.size, pos: pos, scale: sc, rot: mix(g.fromRot, g.rot, k),
                                alpha: min(1, ee * 2.4), lit: lit,
                                shadow: st.fold ? nil : CGPoint(x: pos.x + Self.shadowOffset.x, y: pos.y + Self.shadowOffset.y),
                                shadowAlpha: st.fold ? 0 : 0.5 * min(1, ee * 2), shadowScale: sc * 1.2))
            }
        }
        return out
    }

    private func layout(_ l: LyricLine, _ st: Stage) -> [Glyph] {
        let chars = Array(l.text).map(String.init)
        // 字号有大有小：每个词组的第一个字最大，其余随机
        var factors: [CGFloat] = []
        var newWord = true
        for (i, c) in chars.enumerated() {
            if c == " " { factors.append(0.42); newWord = true; continue }
            let r = CGFloat(h(l.id, i, 1))
            factors.append(newWord ? 1.25 + r * 0.15 : 0.8 + r * 0.38)
            newWord = false
        }
        let totalEm = factors.reduce(0, +) * 1.04
        let avail = st.sky.width * 0.86
        let maxB: CGFloat = st.fold ? 70 : 74
        let B = min(maxB, avail / max(totalEm, 1))
        let cy = st.fold ? st.sky.midY + 6 : st.pond.minY + st.pond.height * 0.30
        var x = st.sky.midX - totalEm * B / 2
        var out: [Glyph] = []
        var order = 0
        let visible = chars.filter { $0 != " " }.count
        for (i, c) in chars.enumerated() {
            let w = factors[i] * B * 1.04
            defer { x += w }
            if c == " " { continue }
            let size = factors[i] * B
            let home = CGPoint(x: x + w / 2, y: cy + (CGFloat(h(l.id, i, 2)) - 0.5) * B * 0.26)
            let rot = (h(l.id, i, 3) - 0.5) * 0.16
            // 飞入方向：左 / 右 / 上 / 从镜头前缩进来
            let kind = Int(h(l.id, 0, 9) * 4 + Double(i % 2)) % 4
            var from = home, fromScale: CGFloat = 0.3
            switch kind {
            case 0: from = CGPoint(x: -80, y: home.y + (CGFloat(h(l.id, i, 4)) - 0.5) * 240)
            case 1: from = CGPoint(x: st.sky.maxX + 80, y: home.y + (CGFloat(h(l.id, i, 4)) - 0.5) * 240)
            case 2: from = CGPoint(x: home.x + (CGFloat(h(l.id, i, 4)) - 0.5) * 300, y: st.sky.minY - 90)
            default: from = CGPoint(x: home.x + (CGFloat(h(l.id, i, 4)) - 0.5) * 60, y: home.y - 20); fromScale = 2.6
            }
            let mid = CGPoint(x: (from.x + home.x) / 2, y: (from.y + home.y) / 2)
            let perp = CGPoint(x: -(home.y - from.y), y: home.x - from.x)
            let pl = max(1, hypot(perp.x, perp.y))
            let bend = (CGFloat(h(l.id, i, 5)) - 0.5) * 160
            let ctrl = CGPoint(x: mid.x + perp.x / pl * bend, y: mid.y + perp.y / pl * bend)
            // 落点
            var land: CGPoint
            var landScale: CGFloat
            if st.fold {
                let u = (home.x - st.sky.minX) / max(st.sky.width, 1)
                land = CGPoint(x: st.pond.minX + u * st.pond.width + (CGFloat(h(l.id, i, 6)) - 0.5) * 30,
                               y: st.pond.minY + st.pond.height * (0.2 + CGFloat(h(l.id, i, 7)) * 0.4))
                landScale = min(0.78, 32 / size)
            } else {
                // 平放：字悬在空中，影子投在水面右下方 —— 坠落时字正好落到自己的影子上
                land = CGPoint(x: home.x + SkyLyrics.shadowOffset.x + (CGFloat(h(l.id, i, 6)) - 0.5) * 16,
                               y: home.y + SkyLyrics.shadowOffset.y + CGFloat(h(l.id, i, 7)) * 18)
                landScale = min(0.55, 30 / size)
            }
            land.x = min(max(land.x, st.pond.minX + 24), st.pond.maxX - 24)
            land.y = min(max(land.y, st.pond.minY + 24), st.pond.maxY - 24)
            out.append(Glyph(key: l.id * 1000 + i, ch: c, size: size, home: home, rot: rot, from: from, ctrl: ctrl,
                             fromRot: (h(l.id, i, 8) - 0.5) * 1.4, fromScale: fromScale, land: land,
                             landScale: landScale, tumble: (h(l.id, i, 10) - 0.5) * 0.9,
                             order: order, count: visible))
            order += 1
        }
        return out
    }
}

private func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
private func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
private func ease(_ t: Double) -> CGFloat { CGFloat(t * t * (3 - 2 * t)) }
private func easeOutCubic(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
private func easeOutBack(_ t: Double) -> Double {
    let c1 = 1.70158, c3 = c1 + 1
    return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
}
/// 稳定的伪随机 0…1（同一句同一字每次一样）
private func h(_ a: Int, _ b: Int, _ c: Int) -> Double {
    var x = UInt64(truncatingIfNeeded: a &* 73856093 ^ b &* 19349663 ^ c &* 83492791) &+ 0x9E3779B97F4A7C15
    x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
    x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
    x ^= x >> 31
    return Double(x % 10_000) / 10_000
}

/// 整屏覆盖的歌词画布（不接收触摸，点击穿透到池子）。
struct LyricsCanvas: View {
    let engine: SkyLyrics
    let floater: FloatLyrics
    @ObservedObject var player: SongPlayer
    let controller: PondController
    let mode: LyricMode
    let stage: SkyLyrics.Stage

    var body: some View {
        // Canvas 必须读 timeline.date，否则 SwiftUI 认为内容没变、不会重画（只画第一帧）
        // 盖板模式字和音量都由 LidDropCanvas 驱动，这里整层停掉，不陪跑 60 帧
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !player.animating || mode == .lid)) { tl in
            let _ = tl.date
            Canvas { ctx, _ in
                _ = tl.date
                guard mode != .lid else { return }
                controller.energy = player.energy()
                if mode == .float {
                    floater.tick(t: player.currentTime, lines: player.lines, stage: stage, controller: controller)
                }
                guard mode == .fall else { return }
                let items = engine.frame(t: player.currentTime, lines: player.lines, stage: stage, controller: controller)
                guard !items.isEmpty else { return }
                // 注意：Text 只能挂一个 .font —— 内层 .font 优先，叠两个会变成 1pt 看不见
                func glyph(_ it: SkyLyrics.Item, _ color: Color) -> GraphicsContext.ResolvedText {
                    ctx.resolve(Text(it.ch).font(.custom(stage.font, size: it.size)).foregroundColor(color))
                }
                func place(_ c: inout GraphicsContext, _ p: CGPoint, _ s: CGFloat, _ r: Double) {
                    c.translateBy(x: p.x, y: p.y)
                    c.rotate(by: .radians(r))
                    c.scaleBy(x: s, y: s)
                }
                // 1. 水面上的影子（一层模糊）
                ctx.drawLayer { l in
                    l.addFilter(.blur(radius: 6))
                    for it in items {
                        guard let sp = it.shadow, it.shadowAlpha > 0.01 else { continue }
                        var c = l
                        c.opacity = it.shadowAlpha * it.alpha
                        place(&c, sp, it.shadowScale, it.rot)
                        c.draw(glyph(it, .black), at: .zero)
                    }
                }
                // 2. 未唱到的字：半透明
                // 每个字贴身一圈暗晕，压在任何池底上都清楚
                ctx.drawLayer { l in
                    l.addFilter(.blur(radius: stage.fold ? 3 : 5))
                    for it in items {
                        var c = l
                        c.opacity = it.alpha * (stage.fold ? 0.55 : 0.85)
                        place(&c, it.pos, it.scale, it.rot)
                        c.draw(glyph(it, .black), at: .zero)
                    }
                }
                for it in items where it.lit < 1 {
                    var c = ctx
                    c.opacity = it.alpha * 0.6
                    place(&c, it.pos, it.scale, it.rot)
                    c.draw(glyph(it, .white), at: .zero)
                }
                // 3. 唱到的字：亮白 + 暖色辉光（一层滤镜）
                ctx.drawLayer { l in
                    l.addFilter(.shadow(color: Color(red: 1, green: 0.86, blue: 0.6).opacity(0.85), radius: 10))
                    for it in items where it.lit > 0 {
                        var c = l
                        c.opacity = it.alpha * it.lit
                        place(&c, it.pos, it.scale, it.rot)
                        c.draw(glyph(it, .white), at: .zero)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}
