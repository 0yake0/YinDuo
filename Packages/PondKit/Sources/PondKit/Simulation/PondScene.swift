import CoreGraphics
import Foundation
import simd

/// 池子里发生的、值得配声音的事。x 已归一化到 0…1（0 = 池子最左，1 = 最右），用来做左右声像。
public enum PondEvent: Sendable {
    /// 字入水。size = 字号（点），越大声音越低越闷。
    case glyphImpact(x: Float, size: Float)
    /// 手指点水。strength 0…1。
    case touch(x: Float, strength: Float)
    /// 手指在水面划动。speed = 每秒划过的距离 / 池子边长（≈ 1 就是一秒划过一个池宽）。
    case drag(x: Float, speed: Float)
    /// 鱼吃掉一个字。
    case eat(x: Float)
}

/// 池子里一切"会动的东西"的纯逻辑状态（与渲染无关，可离线跑）。
/// 渲染器每帧读取它；外部通过 `drop(text:…)` / `touch(at:)` / `energy` 驱动。
///
/// 鱼的动作采用"程序化脊柱"思路（参考 argonautcode/animal-proc-anim 的链式跟随 + 锦鲤池常见的
/// 游姿状态机）：头部按意图转向，身体 14 个节点逐个跟随，再叠加从头到尾逐渐变大的行波，
/// 所以转弯时整条鱼自然弯成弧线，加速时尾巴摆得更快更大。
public final class PondScene: @unchecked Sendable {
    public struct Splash { public var position: SIMD2<Float>; public var radius: Float; public var strength: Float }

    public private(set) var size: SIMD2<Float> = [1, 1]
    public private(set) var theme: PondTheme
    public private(set) var school: [FishAgent] = []
    public private(set) var glyphs: [FloatingGlyph] = []
    public private(set) var particles: [Particle] = []
    /// 本帧需要注入波动模拟的扰动（点坐标），渲染器取走后清空。
    public var pendingSplashes: [Splash] = []
    /// 0…1 音频能量（低频），让水面微颤、鱼更活跃。
    public var energy: Float = 0
    public private(set) var time: Double = 0
    /// 音效出口：在 step / 触摸所在的线程（主线程）同步调用，回调里别做重活、别分配。
    public var onEvent: ((PondEvent) -> Void)?
    private var lastDragPoint: SIMD2<Float>?
    private var lastDragAt: TimeInterval = 0

    private var rng: SplitMix64
    private var ambientClock: Float = 0
    private var nextGlyphID: UInt32 = 1
    private var area: Float { sqrt(size.x * size.y) }

    public init(theme: PondTheme, seed: UInt64 = 0x5EED) {
        self.theme = theme
        rng = SplitMix64(seed: seed)
    }

    // MARK: - 配置

    public func resize(to newSize: CGSize) {
        let s = SIMD2<Float>(Float(max(newSize.width, 1)), Float(max(newSize.height, 1)))
        guard s != size else { return }
        let old = size
        size = s
        guard old.x > 1 else { return }
        let k = s / old
        for i in school.indices {
            school[i].position *= k
            for n in 0..<FishAgent.nodes { school[i].spine[n] *= k }
        }
        for i in glyphs.indices { glyphs[i].position *= k; glyphs[i].landing *= k }
    }

    public func setTheme(_ theme: PondTheme) { self.theme = theme }

    /// 换鱼：保留同种鱼的位置，新增的从池边游进来。
    public func setFish(_ species: [FishSpecies]) {
        var kept: [FishAgent] = []
        var pool = school
        for sp in species {
            if let i = pool.firstIndex(where: { $0.species.id == sp.id }) {
                var a = pool.remove(at: i)
                a.species = sp
                kept.append(a)
            } else {
                kept.append(spawn(sp, index: kept.count))
            }
        }
        school = kept
    }

    private func spawn(_ sp: FishSpecies, index: Int) -> FishAgent {
        let p = SIMD2<Float>(rng.next(0.2, 0.8) * size.x, rng.next(0.25, 0.75) * size.y)
        var a = FishAgent(species: sp, position: p)
        a.heading = rng.next(-.pi, .pi)
        a.cruise = rng.next(sp.speed.x, sp.speed.y)
        a.maxSpeed = a.cruise * rng.next(1.6, 1.95)
        a.speed = a.cruise * rng.next(0.7, 1.0)
        a.turnStrength = rng.next(4.2, 6.6)
        a.wanderSeed = rng.next(0, 100)
        a.reactivity = rng.next(0.4, 1)
        a.swimPhase = rng.next(0, 6.28)
        a.depth = min(0.95, max(0.05, sp.depth + rng.next(-0.15, 0.15)))
        a.targetDepth = a.depth
        a.depthTimer = rng.next(3, 9)
        a.lengthScale = rng.next(0.92, 1.08)
        a.behaviorSeed = UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(rng.next(0, 1e6))
        a.enter(.glide, rng: &rng)
        let back = -SIMD2(cos(a.heading), sin(a.heading)) * a.length(in: size) / Float(FishAgent.nodes - 1)
        for n in 0..<FishAgent.nodes { a.spine[n] = p + back * Float(n) }
        return a
    }

    // MARK: - 交互

    /// 手指点水：起涟漪 + 少量水花，附近的鱼受惊急转逃开（C 形起跳），远一点的鱼稍晚被惊动。
    public func touch(at p: CGPoint, strength: Float = 1) {
        let q = SIMD2<Float>(Float(p.x), Float(p.y))
        pendingSplashes.append(Splash(position: q, radius: 11, strength: -14 * strength))
        spawnFoamRing(at: q, radius: 16, life: 0.35)
        spawnDroplets(at: q, count: 4, spread: 6, speed: [20, 60], lift: [50, 110], size: [1.0, 2.0])
        spawnBubbles(at: q, count: 2, spread: 8)
        scare(from: q, power: strength)
        lastDragPoint = q
        lastDragAt = ProcessInfo.processInfo.systemUptime
        onEvent?(.touch(x: normX(q.x), strength: max(0, min(1, strength))))
    }

    /// 手指在水面拖动：连续的小扰动，划过鱼身旁也会把鱼吓跑。
    public func drag(at p: CGPoint) {
        let q = SIMD2<Float>(Float(p.x), Float(p.y))
        pendingSplashes.append(Splash(position: q, radius: 7, strength: -3.5))
        scare(from: q, power: 0.7)
        if let cb = onEvent {
            let now = ProcessInfo.processInfo.systemUptime
            var speed: Float = 0
            if let last = lastDragPoint {
                let dt = Float(max(now - lastDragAt, 1.0 / 240))
                speed = simd_distance(q, last) / dt / max(area, 1)
            }
            lastDragPoint = q
            lastDragAt = now
            cb(.drag(x: normX(q.x), speed: speed))
        }
    }

    private func normX(_ x: Float) -> Float { max(0, min(1, x / max(size.x, 1))) }

    // MARK: - 音乐节拍（只动水面，不吓鱼）

    /// 鱼对节拍的反应：不理会 / 轻微摆尾（不进 flee）。
    public enum BeatFishResponse: String, Sendable { case ignore, sway }
    public var beatFish: BeatFishResponse = .sway
    /// 0…1 人声/中高频亮度：焦散亮纹变亮、流得快一点（渲染器读）。
    public var beatGlow: Float = 0
    /// 两次节拍涟漪之间至少隔多久（秒，按池子时间）。
    public static let pulseMinInterval: Double = 0.25
    /// 节拍涟漪最大下压深度（点水是 14，这里封顶 11：比手指点水轻，但截图/肉眼看得出一圈）。
    public static let pulseMaxDepth: Float = 11
    /// 节拍涟漪离鱼至少几个身长。
    public static let pulseClearance: Float = 1
    private var lastPulseAt: Double = -10
    /// 选涟漪落点单独一条随机数：打不打节拍都不改变鱼自己的随机行为（「不理会」= 鱼完全不受音乐影响）。
    private var pulseRng = SplitMix64(seed: 0xBEA7)
    /// 已打出的节拍涟漪数（体检 / 单测用）。
    public private(set) var pulseCount = 0
    /// 平息：音乐停后 1–2 秒把残余波纹收掉（渲染器据此临时加大阻尼）。0 … 1
    public private(set) var waveCalm: Float = 0
    private var calmClock: Float = 0

    /// 音乐重拍：在池心或空旷处打一圈柔和大涟漪。
    /// 只往波动模拟里加一个扰动（`pendingSplashes`），**不调用 `scare` / `startle`**，鱼不会受惊；
    /// `beatFish == .sway` 时附近的鱼只轻轻摆一下尾、小幅提速（`nudge`），状态机不变。
    /// - Parameters:
    ///   - at: 想打的位置（离鱼太近会改到别处）；nil = 池心优先，否则找空旷处。
    ///   - strength: 0…1（超出夹住）。
    ///   - radius: 涟漪半径（点）；nil = 按池子大小取。
    /// - Returns: 实际落点；离上次不足 0.25 秒、或找不到离鱼 1 个身长以外的位置时返回 nil（这一拍跳过）。
    @discardableResult
    public func pulse(at p: CGPoint? = nil, strength: Float, radius: Float? = nil) -> SIMD2<Float>? {
        let s = max(0, min(1, strength))
        guard s > 0.01, size.x > 1, time - lastPulseAt >= Self.pulseMinInterval else { return nil }
        let r = max(14, min(48, radius ?? area * 0.055))
        var q: SIMD2<Float>? = nil
        if let p, pulseClearance(at: [Float(p.x), Float(p.y)]) >= 0 { q = [Float(p.x), Float(p.y)] }
        else if pulseClearance(at: size * 0.5) >= 0 { q = size * 0.5 }
        else {
            // 池心有鱼：在 24 个候选里挑离鱼最远的「空旷处」
            var best: Float = 0
            for _ in 0..<24 {
                let c = SIMD2<Float>(pulseRng.next(0.12, 0.88) * size.x, pulseRng.next(0.15, 0.85) * size.y)
                let m = pulseClearance(at: c)
                if m >= best { best = m; q = c }
            }
        }
        guard let q else { return nil }
        lastPulseAt = time
        pulseCount += 1
        pendingSplashes.append(Splash(position: q, radius: r, strength: -Self.pulseMaxDepth * (0.3 + 0.7 * s)))
        if beatFish == .sway {
            for i in school.indices {
                let L = school[i].length(in: size)
                let d = school[i].distance(to: q)
                let reach = L * 2.4
                if d < reach { school[i].nudge(s * (1 - d / reach) + 0.15 * s) }
            }
        }
        return q
    }

    /// 离最近一条鱼还剩多少余量（点，负数 = 在 1 个身长以内）。
    func pulseClearance(at q: SIMD2<Float>) -> Float {
        var best = Float.greatestFiniteMagnitude
        for f in school { best = min(best, f.distance(to: q) - f.length(in: size) * Self.pulseClearance) }
        return best
    }

    /// 音乐停了（暂停 / 切走）：1–2 秒内把波纹逐渐收平。最近 3 秒没打过节拍涟漪就不管（不影响手指点水的波纹）。
    public func calm(seconds: Float = 1.5) {
        guard time - lastPulseAt < 3 else { return }
        calmClock = max(calmClock, max(0.5, min(2, seconds)))
    }

    /// 音乐又响了：立刻停止收波。
    public func cancelCalm() { calmClock = 0; waveCalm = 0 }

    private func stepCalm(_ dt: Float) {
        if calmClock > 0 {
            calmClock = max(0, calmClock - dt)
            // 0.25 秒缓升到 1，最后 0.4 秒缓降：不会一下子把水「冻住」
            waveCalm = min(1, waveCalm + dt / 0.25)
            if calmClock < 0.4 { waveCalm = min(waveCalm, calmClock / 0.4) }
            beatGlow *= exp(-dt * 3)
        } else {
            waveCalm = max(0, waveCalm - dt / 0.3)
        }
    }

    private func scare(from q: SIMD2<Float>, power: Float) {
        for i in school.indices {
            let L = school[i].length(in: size)
            let d = school[i].distance(to: q)
            let near = L * 0.9 * (0.8 + power * 0.4)
            let far = L * 2.6
            guard d < far else { continue }
            if d < near {
                school[i].startle(from: q, delay: rng.next(0, 0.05), strength: 1, rng: &rng)
            } else {
                // 惊吓在鱼群里传开：远处的鱼晚一点、弱一点
                let k = 1 - (d - near) / (far - near)
                if rng.next(0, 1) < 0.35 + k * 0.6 {
                    school[i].startle(from: q, delay: rng.next(0.12, 0.35) + (1 - school[i].reactivity) * 0.2,
                                      strength: 0.45 + k * 0.4, rng: &rng)
                }
            }
        }
    }

    /// 一个字从空中落到 `point`（池子坐标），这一刻入水：溅起水花，然后边漂边沉；一部分是鱼食。
    @discardableResult
    public func land(text: String, at point: CGPoint, fontSize: Float = 34, color: SIMD4<Float> = [1, 1, 1, 1],
                     font: String? = nil, rotation: Float = 0) -> UInt32 {
        var g = makeGlyph(text, fontSize: fontSize, color: color, font: font)
        g.position = [Float(point.x), Float(point.y)]
        g.landing = g.position
        g.rotation = rotation
        g.phase = .sinking
        g.alpha = 1
        glyphs.append(g)
        impact(g)
        return g.id
    }

    /// 简易版：整行字依次落进池子（离线出图 / 没有空中动画时用）。
    public func drop(text: String, origins: [CGFloat] = [], color: SIMD4<Float> = [1, 1, 1, 1], fontSize: Float = 34,
                     font: String? = nil) {
        let chars = text.map { String($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !chars.isEmpty else { return }
        let n = Float(chars.count)
        let span = min(size.x * 0.82, n * fontSize * 1.3)
        let baseY = size.y * rng.next(0.3, 0.62)
        for (i, ch) in chars.enumerated() {
            let x: Float = i < origins.count ? Float(origins[i]) : size.x / 2 - span / 2 + (Float(i) + 0.5) * span / n
            var g = makeGlyph(ch, fontSize: fontSize, color: color, font: font)
            g.landing = [x + rng.next(-12, 12), baseY + rng.next(-0.1, 0.1) * size.y]
            g.position = g.landing
            g.delay = Float(i) * 0.075 + rng.next(0, 0.08)
            g.rotation = rng.next(-0.25, 0.25)
            glyphs.append(g)
        }
    }

    private func makeGlyph(_ ch: String, fontSize: Float, color: SIMD4<Float>, font: String?) -> FloatingGlyph {
        var g = FloatingGlyph(text: ch, fontSize: fontSize, color: color)
        g.id = nextGlyphID; nextGlyphID &+= 1
        g.font = font
        g.spin = rng.next(-0.6, 0.6)
        g.seed = rng.next(0, 100)
        g.edible = rng.next(0, 1) < theme.feedRatio
        g.sinkTime = g.edible ? rng.next(7, 9.5) : rng.next(4.5, 6)
        g.velocity = [rng.next(-9, 9), rng.next(-6, 6)]
        return g
    }

    // MARK: - 每帧推进

    public func step(dt rawDt: Double) {
        let dt = Float(min(max(rawDt, 0), 1.0 / 20))
        time += Double(dt)
        stepAmbient(dt)
        stepCalm(dt)
        stepGlyphs(dt)
        stepFish(dt)
        stepParticles(dt)
    }

    private func stepAmbient(_ dt: Float) {
        ambientClock += dt * theme.ambientRipples * (1 + energy * 1.5)
        while ambientClock > 1 {
            ambientClock -= 1
            let p = SIMD2<Float>(rng.next(0.05, 0.95) * size.x, rng.next(0.05, 0.95) * size.y)
            pendingSplashes.append(Splash(position: p, radius: rng.next(2.5, 4), strength: rng.next(-2.5, -1.2)))
        }
    }

    // MARK: 字

    private func stepGlyphs(_ dt: Float) {
        for i in glyphs.indices {
            var g = glyphs[i]
            switch g.phase {
            case .pending:
                g.delay -= dt
                if g.delay <= 0 {
                    g.phase = .sinking
                    g.age = 0
                    g.alpha = 1
                    impact(g)
                }
            case .sinking:
                // 入水先被冲下去一小段，然后边漂边慢慢沉、越沉越糊越暗
                g.age += dt
                let t = min(g.age / g.sinkTime, 1)
                let plunge = 0.14 * (1 - exp(-g.age * 7))
                g.depth = min(1, plunge + 0.86 * pow(t, 1.15))
                g.alpha = 1 - smoothstep01((t - 0.72) / 0.28)
                g.scale = 1 - g.depth * 0.22 + exp(-g.age * 6) * sin(g.age * 18) * 0.03
                g.position += (g.velocity + [sin(g.age * 1.3 + g.seed) * 5, cos(g.age * 0.9 + g.seed) * 3]) * dt
                g.velocity *= exp(-0.7 * dt)
                g.rotation += g.spin * dt * exp(-g.age * 0.5)
                if t >= 1 { g.dead = true }
            case .eaten:
                // 一口吸掉：原地极快缩小消失，不跟着鱼走
                g.age += dt
                let t = min(g.age / 0.13, 1)
                g.alpha = 1 - t
                g.scale = max(0.05, g.scale * (1 - dt * 9))
                if t >= 1 { g.dead = true }
            }
            glyphs[i] = g
        }
        glyphs.removeAll { $0.dead }
    }

    /// 字砸进水里：先砸出一个坑（负高度，随后回弹成环），溅起水珠、泡沫圈和气泡，把旁边漂着的字推开。
    private func impact(_ g: FloatingGlyph) {
        let p = g.position
        let s = g.fontSize
        onEvent?(.glyphImpact(x: normX(p.x), size: s))
        pendingSplashes.append(Splash(position: p, radius: s * 0.13, strength: -6))
        spawnFoamRing(at: p, radius: s * 0.75, life: 0.42)
        spawnDroplets(at: p, count: Int(rng.next(9, 15)), spread: s * 0.22, speed: [35, 125], lift: [120, 260], size: [1.1, 3.0])
        spawnBubbles(at: p, count: Int(rng.next(3, 7)), spread: s * 0.45)
        for j in glyphs.indices where glyphs[j].phase == .sinking && glyphs[j].id != g.id && glyphs[j].depth < 0.4 {
            let d = glyphs[j].position - p
            let l = simd_length(d)
            if l < s * 2.2, l > 0.1 { glyphs[j].velocity += d / l * (1 - l / (s * 2.2)) * 28 }
        }
        // 告诉鱼：有吃的了（远的、慢性子的鱼反应晚）
        guard g.edible else { return }
        for i in school.indices where school[i].species.eatsWords {
            let d = simd_distance(school[i].position, p) / max(area, 1)
            let delay = 0.15 + d * 0.8 + rng.next(0, 0.35) + (1 - school[i].reactivity) * 0.4
            school[i].hungerDelay = min(school[i].hungerDelay ?? .infinity, delay)
        }
    }

    // MARK: 鱼

    /// 两条鱼叠在一起时，谁在上谁在下保持不变：深度只能各自往外让，不能交叉——
    /// 否则深度一交叉，画的先后跟着换，看着就是两条鱼「穿模」一下子换了上下。
    private func keepOverlapOrder() {
        let n = school.count
        guard n > 1 else { return }
        let gap: Float = 0.06
        for _ in 0..<2 {
            for i in 0..<n {
                for j in (i + 1)..<n {
                    let a = school[i], b = school[j]
                    let r = (a.length(in: size) + b.length(in: size)) * 0.5
                    guard simd_length_squared(a.position - b.position) < r * r else { continue }
                    // 上一帧谁浅谁就继续在上
                    let aTop = a.drawDepth != b.drawDepth ? a.drawDepth < b.drawDepth : a.depth < b.depth
                    let (top, bot) = aTop ? (i, j) : (j, i)
                    let d = school[bot].depth - school[top].depth
                    if d < gap {
                        let push = (gap - d) * 0.5
                        school[top].depth = max(0.02, school[top].depth - push)
                        school[bot].depth = min(0.98, school[bot].depth + push)
                    }
                }
            }
        }
        for i in 0..<n { school[i].drawDepth = school[i].depth }
    }

    private func stepFish(_ dt: Float) {
        let t = Float(time)
        let a = area
        for i in school.indices {
            var f = school[i]
            let L = f.length(in: size)
            f.stateAge += dt
            f.fright = max(0, f.fright - dt * 0.45)
            f.gulp = max(0, f.gulp - dt)
            if let d = f.pendingStartle {
                f.pendingStartle!.delay -= dt
                if d.delay <= 0 { f.beginFlee(from: d.from, strength: d.strength, rng: &rng); f.pendingStartle = nil }
            }
            if f.hungerDelay != nil { f.hungerDelay! -= dt }
            if f.stateAge > f.stateDuration { f.nextNaturalState(rng: &rng) }

            // 深度：时浮时沉，觅食时上浮，受惊下潜
            f.depthTimer -= dt
            if f.depthTimer <= 0 && f.state != .feed && f.state != .flee {
                f.targetDepth = min(0.95, max(0.05, f.species.depth + rng.next(-0.3, 0.25)))
                f.depthTimer = rng.next(5, 12)
            }
            f.depth += (f.targetDepth - f.depth) * (1 - exp(-dt * (f.state == .flee ? 2.5 : 0.7)))

            // 觅食：挑最近的、没被别的鱼盯上的"鱼食"字
            if f.state != .flee, f.fright < 0.25, f.species.eatsWords,
               f.food == nil, (f.hungerDelay ?? .infinity) <= 0 || nearbyFood(f, within: L * 1.6) {
                if let gi = pickFood(for: f) {
                    glyphs[gi].claimedBy = i
                    f.food = glyphs[gi].id
                    f.enter(.feed, rng: &rng)
                    f.targetDepth = glyphs[gi].depth
                }
                f.hungerDelay = nil
            }

            // —— 意图合成 ——
            let fwd = SIMD2(cos(f.heading), sin(f.heading))
            var steer = fwd * 0.95
            var desiredSpeed = f.cruise
            switch f.state {
            case .pivot:
                steer = SIMD2(cos(f.pivotHeading), sin(f.pivotHeading)) * 4.7
                desiredSpeed = f.cruise * 0.16
            case .hover:
                desiredSpeed = 0
            case .coast:
                desiredSpeed = f.cruise * 0.3
            case .burst:
                desiredSpeed = f.maxSpeed * 1.08
            case .flee:
                let k = max(0, 1 - f.stateAge / f.stateDuration)
                steer = SIMD2(cos(f.pivotHeading), sin(f.pivotHeading)) * 7
                desiredSpeed = f.maxSpeed * (1.4 + 1.6 * k * f.fleeStrength)
            case .glide, .feed:
                break
            }
            if f.state != .pivot && f.state != .hover && f.state != .flee && f.state != .feed {
                let w = sin(t * 0.29 + f.wanderSeed) * 0.7 + sin(t * 0.113 + f.wanderSeed * 1.73) * 0.45
                steer += SIMD2(cos(f.heading + w), sin(f.heading + w)) * 0.62
            }
            // 觅食：游向字，靠近时减速，嘴碰到就吃
            if f.state == .feed {
                if var gi = glyphs.firstIndex(where: { $0.id == f.food }), glyphs[gi].phase == .sinking, glyphs[gi].depth < 0.85 {
                    // 路上遇到更近的鱼食就改吃它
                    if let ni = pickFood(for: f), ni != gi,
                       simd_distance(glyphs[ni].position, f.spine[0]) < simd_distance(glyphs[gi].position, f.spine[0]) * 0.6 {
                        glyphs[gi].claimedBy = nil
                        glyphs[ni].claimedBy = i
                        f.food = glyphs[ni].id
                        gi = ni
                    }
                    let target = glyphs[gi].position
                    f.targetDepth = glyphs[gi].depth * 0.9
                    let mouth = f.mouth(in: size)
                    let to = target - f.spine[0]
                    let dist = simd_length(to)
                    steer = simd_normalize(to + [1e-3, 0]) * 6 + fwd * 0.3
                    // 字在身后/侧面时先减速转身，正对时冲过去
                    let facing = simd_dot(simd_normalize(to + [1e-3, 0]), fwd)
                    desiredSpeed = (dist > L * 0.6 ? f.maxSpeed * 1.35 : f.cruise * (0.9 + dist / (L * 0.6) * 1.2)) * (0.45 + 0.55 * max(0, facing))
                    if simd_distance(mouth, target) < max(L * 0.21, glyphs[gi].fontSize * 0.7) {
                        eat(glyphIndex: gi, by: &f, mouth: mouth)
                    }
                } else {
                    f.food = nil
                    f.enter(.glide, rng: &rng)
                    f.targetDepth = f.species.depth
                }
            }
            // 群体：分离（避免叠在一起）+ 轻微的结伴
            var sep = SIMD2<Float>.zero, coh = SIMD2<Float>.zero, ali = SIMD2<Float>.zero, nb: Float = 0
            let mid = f.spine[FishAgent.nodes / 3]
            for j in school.indices where j != i {
                let o = school[j]
                let off = mid - o.spine[FishAgent.nodes / 3]
                let d = simd_length(off)
                if d < L * 1.6, d > 0.01 {
                    nb += 1
                    coh += o.position
                    ali += SIMD2(cos(o.heading), sin(o.heading))
                    if d < L * 0.75 { sep += off / d * (L * 0.75 - d) / (L * 0.75) }
                }
            }
            if nb > 0 && f.state != .flee && f.state != .feed {
                steer += simd_normalize(coh / nb - f.position + [1e-3, 0]) * 0.22
                steer += simd_normalize(ali + [1e-3, 0]) * 0.35
            }
            steer += sep * 2.8
            // 怕过的地方绕开
            if let th = f.threat, f.fright > 0.05 {
                let off = f.position - th
                let d = simd_length(off)
                if d < L * 2.5, d > 0.01 { steer += off / d * (1 - d / (L * 2.5)) * 3 * f.fright }
            }
            // 池边：提前转回
            let m = L * 0.85
            var edge = SIMD2<Float>.zero
            if f.position.x < m { edge.x += (m - f.position.x) / m }
            if f.position.x > size.x - m { edge.x -= (f.position.x - (size.x - m)) / m }
            if f.position.y < m { edge.y += (m - f.position.y) / m }
            if f.position.y > size.y - m { edge.y -= (f.position.y - (size.y - m)) / m }
            steer += edge * 4.8

            // —— 积分：角速度带阻尼，速度指数逼近 ——
            let want = atan2(steer.y, steer.x)
            let err = remainder(want - f.heading, 2 * .pi)
            let pivoting = f.state == .pivot || f.state == .flee || f.state == .feed
            let turnMul: Float = f.state == .flee ? 4.2 : (pivoting ? 2.65 : 1)
            let damp: Float = pivoting ? 2.15 : 3.8
            f.angularVelocity += (err * f.turnStrength * turnMul - f.angularVelocity * damp) * dt
            // 转弯半径受体长约束：真鲤鱼巡游转弯半径 ≳ 0.5 个体长，原地掉头也要靠几次摆尾慢慢转
            let vPts = f.speed * a
            var maxTurn = min(2.4, max(0.7, vPts / (L * 0.55)))
            if f.state == .pivot || f.state == .feed { maxTurn = max(maxTurn, 1.6) }
            if f.state == .flee { maxTurn = 5.2 }
            f.angularVelocity = max(-maxTurn, min(maxTurn, f.angularVelocity))
            f.heading = remainder(f.heading + f.angularVelocity * dt, 2 * .pi)

            var response: Float = 1.65, effort: Float = 0.55
            switch f.state {
            case .glide: break
            case .coast: response = 1.05; effort = 0.14
            case .hover: response = 3.6; effort = 0.05
            case .burst: response = 6.4; effort = 1.2
            case .pivot: response = 4.2; effort = 1.0
            case .flee: response = 10; effort = 1.9
            case .feed: response = 3.2; effort = 1.0
            }
            desiredSpeed *= 1 + energy * 0.25
            f.speed += (desiredSpeed - f.speed) * (1 - exp(-response * dt))
            f.tailEffort += (effort - f.tailEffort) * (1 - exp(-(f.state == .flee ? 14 : 4.5) * dt))
            f.position += SIMD2(cos(f.heading), sin(f.heading)) * f.speed * a * dt

            // 尾摆频率随速度和用力程度变化
            // 尾拍频率（Hz）：巡游 ~1.2，冲刺 ~3，受惊 ~4.5；滑行时几乎不摆
            let hz = (0.35 + f.speed / max(f.maxSpeed, 1e-4) * 1.9 + f.tailEffort * 0.9) * f.species.tailFrequency / 1.4
            f.swimPhase += 2 * .pi * hz * dt
            f.followSpine(length: L, dt: dt)

            // 贴近水面快速游动时，头部拖出细小的水纹
            if f.depth < 0.18 && f.speed > f.cruise * 0.6 {
                f.wakeClock += dt * (f.speed / max(f.cruise, 1e-4)) * 6
                if f.wakeClock > 1 {
                    f.wakeClock = 0
                    pendingSplashes.append(Splash(position: f.spine[1], radius: 3.5, strength: -1.2 * (0.18 - f.depth) / 0.18 - 0.3))
                }
            }
            // 从漂着的字下面游过，把字顶开一点
            if f.depth < 0.35 {
                for j in glyphs.indices where glyphs[j].phase == .sinking && glyphs[j].depth < 0.5 && glyphs[j].id != f.food {
                    let d = glyphs[j].position - f.spine[2]
                    let l = simd_length(d)
                    if l < L * 0.3, l > 0.1 { glyphs[j].velocity += d / l * (1 - l / (L * 0.3)) * 60 * dt }
                }
            }
            school[i] = f
        }
        keepOverlapOrder()
    }

    private func nearbyFood(_ f: FishAgent, within r: Float) -> Bool {
        glyphs.contains { $0.edible && $0.phase == .sinking && $0.depth < 0.8 && $0.claimedBy == nil
            && simd_distance($0.position, f.position) < r }
    }

    private func pickFood(for f: FishAgent) -> Int? {
        glyphs.indices
            .filter { glyphs[$0].edible && glyphs[$0].phase == .sinking && glyphs[$0].depth < 0.8 && glyphs[$0].claimedBy == nil }
            .min { simd_distance(glyphs[$0].position, f.spine[0]) < simd_distance(glyphs[$1].position, f.spine[0]) }
    }

    private func eat(glyphIndex gi: Int, by f: inout FishAgent, mouth: SIMD2<Float>) {
        glyphs[gi].phase = .eaten
        glyphs[gi].age = 0
        onEvent?(.eat(x: normX(mouth.x)))
        if glyphs[gi].depth < 0.25 { pendingSplashes.append(Splash(position: mouth, radius: 4, strength: -3)) }
        spawnBubbles(at: mouth, count: Int(rng.next(1, 4)), spread: 5)
        f.gulp = 0.25
        f.food = nil
        // 吃完：有时接着找下一个，有时满足地游开
        if rng.next(0, 1) < 0.5 {
            f.hungerDelay = rng.next(0.2, 0.8)
            f.enter(.coast, rng: &rng)
        } else {
            f.enter(.glide, rng: &rng)
        }
        f.targetDepth = f.species.depth
    }

    // MARK: 粒子（水珠 / 气泡 / 泡沫圈）

    private func spawnDroplets(at p: SIMD2<Float>, count: Int, spread: Float, speed: SIMD2<Float>, lift: SIMD2<Float>, size sz: SIMD2<Float>) {
        for _ in 0..<count {
            let ang = rng.next(0, 2 * .pi)
            let dir = SIMD2(cos(ang), sin(ang))
            var q = Particle(kind: .droplet, position: p + dir * rng.next(0, spread))
            q.velocity = dir * rng.next(speed.x, speed.y)
            q.vz = rng.next(lift.x, lift.y)
            q.z = 1
            q.radius = rng.next(sz.x, sz.y)
            q.life = 3
            q.seed = rng.next(0, 1)
            particles.append(q)
        }
    }

    private func spawnBubbles(at p: SIMD2<Float>, count: Int, spread: Float) {
        for _ in 0..<count {
            let ang = rng.next(0, 2 * .pi)
            var q = Particle(kind: .bubble, position: p + SIMD2(cos(ang), sin(ang)) * rng.next(0, spread))
            q.velocity = SIMD2(cos(ang), sin(ang)) * rng.next(3, 14)
            q.radius = rng.next(1.4, 3.6)
            q.life = rng.next(0.8, 2.6)
            q.seed = rng.next(0, 1)
            particles.append(q)
        }
    }

    private func spawnFoamRing(at p: SIMD2<Float>, radius: Float, life: Float) {
        var q = Particle(kind: .foam, position: p)
        q.radius = radius
        q.life = life
        q.seed = rng.next(0, 1)
        particles.append(q)
    }

    private func stepParticles(_ dt: Float) {
        var landed: [SIMD2<Float>] = []
        for i in particles.indices {
            var q = particles[i]
            q.age += dt
            switch q.kind {
            case .droplet:
                q.position += q.velocity * dt
                q.vz -= 900 * dt
                q.z += q.vz * dt
                if q.z <= 0 && q.vz < 0 {
                    q.dead = true
                    landed.append(q.position)
                }
            case .bubble:
                q.position += q.velocity * dt
                q.velocity *= exp(-2 * dt)
                if q.age > q.life {
                    q.dead = true
                    if q.radius > 2.4 { landed.append(q.position) }
                }
            case .foam:
                if q.age > q.life { q.dead = true }
            }
            if q.age > q.life + 3 { q.dead = true }
            particles[i] = q
        }
        particles.removeAll { $0.dead }
        for p in landed {
            pendingSplashes.append(Splash(position: p, radius: 2.4, strength: -1.6))
            if rng.next(0, 1) < 0.25 { spawnBubbles(at: p, count: 1, spread: 1) }
        }
        if particles.count > 600 { particles.removeFirst(particles.count - 600) }
    }
}

// MARK: - 鱼

public struct FishAgent: Sendable {
    public enum State: Sendable { case glide, coast, hover, burst, pivot, flee, feed }
    public static let nodes = 14

    public var species: FishSpecies
    /// 头部位置（= spine[0]）
    public var position: SIMD2<Float>
    public var heading: Float = 0
    public var angularVelocity: Float = 0
    public var speed: Float = 0
    public var cruise: Float = 0.06
    public var maxSpeed: Float = 0.1
    public var turnStrength: Float = 5
    public var swimPhase: Float = 0
    public var tailEffort: Float = 0.55
    public var depth: Float = 0.5
    /// 上一帧画的时候的深度（只用来判断两条鱼叠着时谁在上）
    var drawDepth: Float = 0.5
    public var targetDepth: Float = 0.5
    public var lengthScale: Float = 1
    public var gulp: Float = 0
    public private(set) var state: State = .glide
    public var spine = [SIMD2<Float>](repeating: .zero, count: nodes)

    var stateAge: Float = 0
    var stateDuration: Float = 2
    var pivotHeading: Float = 0
    var wanderSeed: Float = 0
    var reactivity: Float = 0.7
    var depthTimer: Float = 5
    var fright: Float = 0
    var fleeStrength: Float = 1
    var threat: SIMD2<Float>? = nil
    var pendingStartle: (from: SIMD2<Float>, delay: Float, strength: Float)? = nil
    var hungerDelay: Float? = nil
    public internal(set) var food: UInt32? = nil
    var wakeClock: Float = 0
    var behaviorSeed: UInt64 = 1

    init(species: FishSpecies, position: SIMD2<Float>) {
        self.species = species
        self.position = position
    }

    public func length(in size: SIMD2<Float>) -> Float { species.length * sqrt(size.x * size.y) * lengthScale }

    func mouth(in size: SIMD2<Float>) -> SIMD2<Float> {
        spine[0] + SIMD2(cos(heading), sin(heading)) * length(in: size) * 0.02
    }

    /// 到身体（头/中/尾三点）的最近距离。
    func distance(to p: SIMD2<Float>) -> Float {
        min(simd_distance(spine[0], p), simd_distance(spine[FishAgent.nodes / 2], p), simd_distance(spine[FishAgent.nodes - 2], p))
    }

    mutating func enter(_ s: State, rng: inout SplitMix64) {
        state = s
        stateAge = 0
        switch s {
        case .glide: stateDuration = rng.next(1.7, 5.2)
        case .coast: stateDuration = rng.next(0.7, 2.1)
        case .hover: stateDuration = rng.next(0.65, 3.1)
        case .burst: stateDuration = rng.next(0.32, 0.92)
        case .pivot:
            stateDuration = rng.next(0.3, 0.78)
            pivotHeading = remainder(heading + (rng.next(0, 1) < 0.5 ? -1 : 1) * rng.next(0.85, 2.35), 2 * .pi)
        case .flee: stateDuration = rng.next(0.75, 1.3)
        case .feed: stateDuration = 12
        }
    }

    mutating func nextNaturalState(rng: inout SplitMix64) {
        let r = rng.next(0, 1)
        switch state {
        case .glide:
            if r < 0.25 { enter(.coast, rng: &rng) }
            else if r < 0.43 { enter(.hover, rng: &rng) }
            else if r < 0.61 { enter(.pivot, rng: &rng) }
            else if r < 0.72 { enter(.burst, rng: &rng) }
            else { enter(.glide, rng: &rng) }
        case .coast:
            if r < 0.38 { enter(.hover, rng: &rng) }
            else if r < 0.72 { enter(.glide, rng: &rng) }
            else if r < 0.9 { enter(.pivot, rng: &rng) }
            else { enter(.burst, rng: &rng) }
        case .hover:
            if r < 0.34 { enter(.pivot, rng: &rng) }
            else if r < 0.55 { enter(.burst, rng: &rng) }
            else { enter(.glide, rng: &rng) }
        case .burst: enter(.coast, rng: &rng)
        case .pivot: enter(r < 0.38 ? .burst : .glide, rng: &rng)
        case .flee:
            enter(.burst, rng: &rng)
            stateDuration = rng.next(0.4, 0.8)
            targetDepth = species.depth
        case .feed: enter(.glide, rng: &rng)
        }
    }

    mutating func startle(from q: SIMD2<Float>, delay: Float, strength: Float, rng: inout SplitMix64) {
        if state == .flee && stateAge < 0.3 { return }
        if delay <= 0.01 { beginFlee(from: q, strength: strength, rng: &rng) }
        else { pendingStartle = (q, delay, strength) }
    }

    /// 节拍轻推：尾巴多甩一下、小幅提速。不改状态、不记惊吓（fright/threat/pendingStartle 都不动），
    /// 所以绝不会进 flee；正在逃/正在吃字的鱼不理会。
    mutating func nudge(_ k: Float) {
        guard state != .flee, state != .feed else { return }
        let a = max(0, min(1, k))
        guard a > 0.02 else { return }
        tailEffort = max(tailEffort, 0.55 + 0.75 * a)
        speed = min(maxSpeed, speed + cruise * 0.3 * a)
    }

    /// C 形逃逸：身体先猛地一弯，尾巴全力一甩，朝背离威胁的方向窜出去，同时往深处躲。
    mutating func beginFlee(from q: SIMD2<Float>, strength: Float, rng: inout SplitMix64) {
        let away = position - q
        var dir = atan2(away.y, away.x)
        dir += rng.next(-0.5, 0.5)
        enter(.flee, rng: &rng)
        pivotHeading = dir
        fleeStrength = strength
        let err = remainder(dir - heading, 2 * .pi)
        angularVelocity = (err >= 0 ? 1 : -1) * 5.2 * min(strength, 1)
        tailEffort = 2.2
        fright = 1
        threat = q
        targetDepth = min(0.95, species.depth + 0.35)
        food = nil
        hungerDelay = nil
    }

    /// 每个关节允许的最大弯角（弧度）。真鲤鱼前 1/3（头+躯干）几乎是硬的，弯曲集中在后半身和尾柄，
    /// 全身累计 ≈ 75°；受惊 C 形起步时允许到 ≈ 110°。
    static let jointLimit: [Float] = (0..<nodes).map { n in
        let t = Float(n) / Float(nodes - 1)
        let deg: Float = t < 0.34 ? 2.5 : (t < 0.62 ? 5.5 : 9.5)
        return deg * .pi / 180
    }

    /// 链式跟随（保长 + 逐关节弯角上限）。
    mutating func followSpine(length L: Float, dt: Float) {
        spine[0] = position
        let spacing = L / Float(FishAgent.nodes - 1)
        let headDir = SIMD2(cos(heading), sin(heading))
        let flex: Float = state == .flee ? 1.45 : 1
        var prevDir = headDir
        for n in 1..<FishAgent.nodes {
            var d = spine[n - 1] - spine[n]
            let l = simd_length(d)
            d = l > 1e-4 ? d / l : prevDir
            // 关节角 = 本节方向与前一节方向的夹角，超过上限就硬夹回去（不是旋转固定角度）
            let lim = FishAgent.jointLimit[n] * flex
            let c = max(-1, min(1, simd_dot(d, prevDir)))
            let ang = acos(c)
            if ang > lim {
                let sgn: Float = (prevDir.x * d.y - prevDir.y * d.x) >= 0 ? 1 : -1
                let r = lim * sgn
                d = SIMD2(prevDir.x * cos(r) - prevDir.y * sin(r), prevDir.x * sin(r) + prevDir.y * cos(r))
            }
            // 身体前段还会被慢慢拉直（躯干有刚度），尾段放松
            let t = Float(n) / Float(FishAgent.nodes - 1)
            let straighten = (1 - t) * 6 * dt
            d = simd_normalize(mix(d, prevDir, t: min(straighten, 0.6)))
            spine[n] = spine[n - 1] - d * spacing
            prevDir = d
        }
    }

    /// 渲染用的脊柱：鲤科（亚鲹科式）游法——摆动几乎全在后 1/3，振幅沿体长二次增大，尾尖 ≈ 0.08L；
    /// 头部有很小的反向摆（反冲）。波长 ≈ 1 个体长。
    public func renderSpine(in size: SIMD2<Float>) -> [SIMD2<Float>] {
        let L = length(in: size)
        let amp = L * 0.08 * (species.tailAmplitude / 0.09)
        let effort = 0.35 + min(tailEffort, 1.8) * 0.65
        var out = spine
        for n in 0..<FishAgent.nodes {
            let t = Float(n) / Float(FishAgent.nodes - 1)
            let prev = spine[max(0, n - 1)], next = spine[min(FishAgent.nodes - 1, n + 1)]
            var tan = prev - next
            let l = simd_length(tan)
            tan = l > 1e-4 ? tan / l : SIMD2(cos(heading), sin(heading))
            let normal = SIMD2(-tan.y, tan.x)
            // Lighthill 包络：A(x) = a0 + a1·x + a2·x²，头部小反冲、躯干近零、尾部最大
            let env = max(0, 0.04 - 0.16 * t + 1.12 * t * t)
            let wave = sin(swimPhase - t * 2 * .pi * 0.95) * amp * env * effort
            out[n] = spine[n] + normal * wave
        }
        return out
    }
}

// MARK: - 字

public struct FloatingGlyph: Sendable {
    /// pending：还没入水（等 delay）；sinking：入水后边漂边沉；eaten：被鱼一口吸掉。
    public enum Phase: Sendable { case pending, sinking, eaten }
    public var id: UInt32 = 0
    public var text: String
    public var fontSize: Float
    public var color: SIMD4<Float>
    /// 字体 PostScript 名，nil 用渲染器默认字体。
    public var font: String? = nil
    public var phase: Phase = .pending
    public var position: SIMD2<Float> = .zero
    public var landing: SIMD2<Float> = .zero
    public var rotation: Float = 0
    var spin: Float = 0
    var seed: Float = 0
    public var scale: Float = 1
    public var alpha: Float = 0
    /// 0 = 刚入水 … 1 = 沉到看不见
    public var depth: Float = 0
    var delay: Float = 0
    var age: Float = 0
    var sinkTime: Float = 6
    var velocity: SIMD2<Float> = .zero
    var edible = false
    var claimedBy: Int? = nil
    var dead = false

    public init(text: String, fontSize: Float, color: SIMD4<Float>) {
        self.text = text
        self.fontSize = fontSize
        self.color = color
    }
}

@inline(__always) func smoothstep01(_ x: Float) -> Float {
    let t = min(max(x, 0), 1)
    return t * t * (3 - 2 * t)
}

// MARK: - 粒子

public struct Particle: Sendable {
    public enum Kind: Int, Sendable { case droplet = 0, bubble = 1, foam = 2 }
    public var kind: Kind
    public var position: SIMD2<Float>
    public var velocity: SIMD2<Float> = .zero
    /// 水珠离水面的高度（点）
    public var z: Float = 0
    var vz: Float = 0
    public var radius: Float = 2
    public var age: Float = 0
    public var life: Float = 1
    public var seed: Float = 0
    var dead = false

    init(kind: Kind, position: SIMD2<Float>) {
        self.kind = kind
        self.position = position
    }
}

@inline(__always) func mix(_ a: SIMD2<Float>, _ b: SIMD2<Float>, t: Float) -> SIMD2<Float> { a + (b - a) * t }

struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func nextUInt() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func next(_ lo: Float, _ hi: Float) -> Float {
        lo + (hi - lo) * Float(nextUInt() >> 40) / Float(1 << 24)
    }
}
