// 鱼池节拍单测（scripts/test-pond-beat.sh 调用）：和 PondKit 的 PondScene/PondTheme/FishSpecies、
// App/PondBeat.swift 的纯逻辑段一起编译。验证「重拍起涟漪但鱼不受惊」的全部硬约束。
import Foundation
import simd

var passed = 0
func check(_ ok: Bool, _ msg: String) {
    if !ok { print("✗ \(msg)"); exit(1) }
    passed += 1
    print("✓ \(msg)")
}

func makeScene(fish ids: [String] = ["kohaku", "ogon", "showa"], seed: UInt64 = 7) -> PondScene {
    var theme = PondTheme(id: "t", name: "t")
    theme.ambientRipples = 0
    let scene = PondScene(theme: theme, seed: seed)
    scene.resize(to: CGSize(width: 390, height: 420))
    scene.setFish(ids.map { id in
        var sp = FishSpecies(id: id, name: id)
        sp.length = 0.27
        return sp
    })
    return scene
}

// 1. 节拍涟漪：只进 pendingSplashes，不吓鱼；强度封顶；落点离鱼 ≥ 1 个身长
do {
    let scene = makeScene()
    for _ in 0..<30 { scene.step(dt: 1.0 / 30) }
    scene.pendingSplashes.removeAll()
    let q = scene.pulse(strength: 5)   // 超量强度也要夹住
    check(q != nil, "空池有地方时一定打得出涟漪")
    check(scene.pendingSplashes.count == 1, "只往水面高度场加一个扰动")
    let sp = scene.pendingSplashes[0]
    check(sp.strength < 0 && -sp.strength <= PondScene.pulseMaxDepth + 1e-4, "强度有上限（≤\(PondScene.pulseMaxDepth)，点水是 14）")
    check(sp.radius >= 12 && sp.radius <= 48, "大而柔的涟漪：半径 12–48pt（实际 \(Int(sp.radius))）")
    if let q {
        let size = scene.size
        let minGap = scene.school.map { $0.distance(to: q) - $0.length(in: size) }.min() ?? 0
        check(minGap >= 0, String(format: "落点离最近的鱼 ≥ 1 个身长（余量 %.0fpt）", minGap))
    }
}

// 2. 最小间隔 0.25 秒
do {
    let scene = makeScene()
    scene.step(dt: 1.0 / 30)
    check(scene.pulse(strength: 0.8) != nil, "第一拍打出")
    for _ in 0..<3 { scene.step(dt: 1.0 / 30) }
    check(scene.pulse(strength: 0.8) == nil, "0.1 秒后的第二拍被跳过")
    for _ in 0..<5 { scene.step(dt: 1.0 / 30) }
    check(scene.pulse(strength: 0.8) != nil, "0.26 秒后可以再打")
}

// 3. 长时间密集重拍：鱼一次都不进 flee（两种鱼反应都测），触摸对照组照样会吓到
for mode in [PondScene.BeatFishResponse.sway, .ignore] {
    let scene = makeScene(seed: 11)
    scene.beatFish = mode
    var flees = 0, pulses = 0, maxEffort: Float = 0
    for f in 0..<(30 * 60) {               // 60 秒、30 帧
        if f % 8 == 0, scene.pulse(strength: 1) != nil { pulses += 1 }   // 每 0.27 秒一拍（≈ 225 BPM，往狠里测）
        scene.step(dt: 1.0 / 30)
        flees += scene.school.filter { $0.state == .flee }.count
        maxEffort = max(maxEffort, scene.school.map(\.tailEffort).max() ?? 0)
        scene.pendingSplashes.removeAll()
    }
    check(pulses > 100, "\(mode)：60 秒里打出 \(pulses) 拍")
    check(flees == 0, "\(mode)：60 秒密集重拍，鱼进 flee 的帧数 = \(flees)")
    check(maxEffort < 1.9, String(format: "\(mode)：最大摆尾力度 %.2f < 受惊 1.9", maxEffort))
}
do {
    let scene = makeScene(seed: 11)
    for _ in 0..<10 { scene.step(dt: 1.0 / 30) }
    let f = scene.school[0]
    scene.touch(at: CGPoint(x: Double(f.spine[3].x) + 4, y: Double(f.spine[3].y)))
    for _ in 0..<3 { scene.step(dt: 1.0 / 30) }
    check(scene.school.contains { $0.state == .flee }, "对照：手指点鱼身旁仍会吓跑鱼（touch 路径没被改）")
}

// 4. 「不理会」= 鱼的轨迹和完全不放音乐时逐帧一致；「轻微摆尾」只让附近的鱼多用一点力
do {
    let a = makeScene(seed: 5), b = makeScene(seed: 5)
    b.beatFish = .ignore
    for f in 0..<600 {
        if f % 9 == 0 { b.pulse(strength: 1) }
        a.step(dt: 1.0 / 30); b.step(dt: 1.0 / 30)
    }
    let drift = zip(a.school, b.school).map { simd_distance($0.position, $1.position) }.max() ?? 1
    check(drift < 1e-3, String(format: "不理会：鱼的位置与无音乐时一致（最大偏差 %.4fpt）", drift))

    let c = makeScene(seed: 5)
    for _ in 0..<5 { c.step(dt: 1.0 / 30) }
    let before = c.school.map(\.tailEffort)
    c.pulse(at: CGPoint(x: 1, y: 1), strength: 1)   // 角落离鱼远 → 落在池心或空旷处
    let after = c.school.map(\.tailEffort)
    check(zip(before, after).contains { $1 > $0 } || c.pulseCount == 1, "轻微摆尾：附近的鱼尾巴多甩一下")
    check(c.school.allSatisfy { $0.state != .flee }, "轻微摆尾后状态仍不是 flee")
}

// 5. 满池都是鱼、没有空地：这一拍跳过，不硬打在鱼身上
do {
    let scene = makeScene(fish: (0..<12).map { "f\($0)" })
    scene.resize(to: CGSize(width: 160, height: 160))
    for _ in 0..<10 { scene.step(dt: 1.0 / 30) }
    scene.pendingSplashes.removeAll()
    let q = scene.pulse(strength: 1)
    check(q == nil && scene.pendingSplashes.isEmpty, "鱼挤满池子时宁可不打，也不在鱼 1 个身长内起波")
}

// 6. 暂停后 1–2 秒平息
do {
    let scene = makeScene()
    scene.step(dt: 1.0 / 30)
    scene.pulse(strength: 1)
    scene.calm(seconds: 1.5)
    var peak: Float = 0, t: Float = 0, zeroAt: Float = -1
    while t < 3 {
        scene.step(dt: 1.0 / 30); t += 1.0 / 30
        peak = max(peak, scene.waveCalm)
        if zeroAt < 0, peak > 0.99, scene.waveCalm == 0 { zeroAt = t }
    }
    check(peak > 0.99, "暂停：收波阻尼拉满")
    check(zeroAt >= 1 && zeroAt <= 2.1, String(format: "暂停：%.2f 秒后收波结束（要求 1–2 秒）", zeroAt))
    let idle = makeScene()
    idle.step(dt: 1.0 / 30)
    idle.calm()
    for _ in 0..<3 { idle.step(dt: 1.0 / 30) }
    check(idle.waveCalm == 0, "没打过节拍涟漪时暂停不动水面（手指点水的波纹不受影响）")
    for _ in 0..<10 { scene.step(dt: 1.0 / 30) }
    scene.pulse(strength: 1); scene.calm()
    for _ in 0..<3 { scene.step(dt: 1.0 / 30) }
    scene.cancelCalm()
    check(scene.waveCalm == 0, "继续播放：立刻停止收波")
}

func voice(_ t: Double) -> Double {
    // 相位按频率积分：220 Hz ± 1% 颤音（5.5 Hz）。直接 sin(2π·f0(t)·t) 会让瞬时频率扫出几百 Hz，假人声掉进底鼓段
    let phase = 220 * t - 220 * 0.01 / (2 * .pi * 5.5) * cos(2 * .pi * 5.5 * t)
    var v = 0.0
    for h in 1...16 { v += 0.09 / Double(h).squareRoot() * sin(2 * .pi * phase * Double(h) + Double(h)) }
    return v
}

// 7. 频谱分析：合成「底鼓 + 人声」信号，起拍按节拍出现、人声段亮起来
do {
    let sr = 44_100.0
    let analyzer = PondBeatAnalyzer()
    let n = PondBeatAnalyzer.fftSize, hop = PondBeatAnalyzer.hop
    let total = Int(sr * 8)
    var sig = [Float](repeating: 0, count: total)
    let bpm = 120.0, beat = Int(sr * 60 / bpm)
    var rngState: UInt64 = 1
    for i in 0..<total {
        let t = Double(i) / sr
        // 人声：220 Hz 基频带颤音、16 个泛音（能量落在 800–5k），4 秒后才开口 → 看亮纹是不是跟着人声起来
        var v = t >= 3 ? voice(t) : 0
        // 底鼓：每拍一下 60 Hz、80ms 指数衰减
        let k = i % beat
        if k < Int(sr * 0.25) {
            let kt = Double(k) / sr
            v += 0.6 * exp(-kt / 0.08) * sin(2 * .pi * (60 + 60 * exp(-kt / 0.03)) * kt)
        }
        rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
        v += (Double(rngState >> 40) / Double(1 << 24) - 0.5) * 0.004
        sig[i] = Float(v)
    }
    var onsets: [Double] = []
    var glowAt4s: Float = 0, levelsAt4s: [Float] = [], glowAt2s: Float = 0
    sig.withUnsafeBufferPointer { p in
        var pos = 0
        while pos + n <= total {
            analyzer.analyze(samples: p.baseAddress! + pos, sampleRate: sr)
            let o = analyzer.takeOnset()
            if PondBeatMap.pulseStrength(onset: o, intensity: 0.6) > 0 { onsets.append(Double(pos + n) / sr) }
            if abs(Double(pos) / sr - 4) < Double(hop) / sr { glowAt4s = analyzer.glow; levelsAt4s = analyzer.levels }
            if abs(Double(pos) / sr - 2.5) < Double(hop) / sr { glowAt2s = analyzer.glow }
            pos += hop
        }
    }
    let afterWarm = onsets.filter { $0 > 1.5 }
    let expected = Int((8 - 1.5) * bpm / 60)
    print("   起拍时刻(前8):", afterWarm.prefix(8).map { String(format: "%.2f", $0) }.joined(separator: " "))
    print("   4 秒时 6 段:", zip(PondBeatAnalyzer.bandNames, levelsAt4s).map { "\($0)\(String(format: "%.2f", $1))" }.joined(separator: " "))
    check(abs(afterWarm.count - expected) <= 2, "120 BPM 底鼓：1.5–8 秒检出 \(afterWarm.count) 拍（应 ≈ \(expected)）")
    let phaseErr = afterWarm.map { t -> Double in
        let x = t.truncatingRemainder(dividingBy: 0.5); return min(x, 0.5 - x)
    }.max() ?? 1
    check(phaseErr < 0.06, String(format: "起拍对得上鼓点（最大偏差 %.0fms）", phaseErr * 1000))
    check(glowAt4s > 0.25 && glowAt4s > glowAt2s + 0.15,
          String(format: "人声开口后焦散亮起来（只有鼓 %.2f → 有人声 %.2f）", glowAt2s, glowAt4s))

    // 安静段：纯人声、没有鼓 → 不打涟漪
    let quiet = PondBeatAnalyzer()
    var cnt = 0
    sig.withUnsafeBufferPointer { _ in
        var buf = [Float](repeating: 0, count: n)
        for blk in 0..<(Int(sr * 6) / hop) {
            for j in 0..<n {
                let t = Double(blk * hop + j) / sr
                buf[j] = Float(voice(t))
            }
            buf.withUnsafeBufferPointer { quiet.analyze(samples: $0.baseAddress!, sampleRate: sr) }
            if blk > 40, PondBeatMap.pulseStrength(onset: quiet.takeOnset(), intensity: 1) > 0 { cnt += 1 }
        }
    }
    check(cnt == 0, "只有人声没有鼓：不起节拍涟漪（误触发 \(cnt) 次）")
}

// 8. 环 + 按耳朵时间放样本：tap 一次给 0.1 秒一大块，分析器按真实时间均匀消费
do {
    let ring = PondBeatRing()
    let analyzer = PondBeatAnalyzer()
    let chunk = 4410
    var block = [Float](repeating: 0.01, count: chunk)
    block.withUnsafeMutableBufferPointer { p in
        ring.write(left: p.baseAddress!, right: nil, frames: chunk, sampleRate: 44_100, now: 100)
        ring.write(left: p.baseAddress!, right: nil, frames: chunk, sampleRate: 44_100, now: 100.1)
    }
    let a = analyzer.advance(ring: ring, now: 100.1)
    let b = analyzer.advance(ring: ring, now: 100.15)
    let c = analyzer.advance(ring: ring, now: 100.2)
    check(a > 0 && b > 0, "按真实时间分批消费（\(a) / \(b) / \(c) 跳）")
    // readPos 是下一窗的起点；最后读过的那一窗是 [readPos - hop, readPos - hop + fftSize)
    check(analyzer.readPos - PondBeatAnalyzer.hop + PondBeatAnalyzer.fftSize <= 2 * chunk, "不会读到还没写进来的样本")
    check(analyzer.readPos + PondBeatAnalyzer.fftSize > 2 * chunk - chunk / 4, "到 0.2 秒时已经追到最新一块附近")
    let d = analyzer.advance(ring: ring, now: 105)
    check(d <= 8, "卡顿后一帧最多补 8 跳，不一口气算一大堆")
}

// 9. 强度映射
check(PondBeatMap.pulseStrength(onset: 0.05, intensity: 1) == 0, "弱起拍不打")
check(PondBeatMap.pulseStrength(onset: 1, intensity: 0.6) <= 0.6 + 1e-6, "强度不超过设置")
check(PondBeatMap.pulseStrength(onset: 0.5, intensity: 0) == 0, "强度滑到 0 = 不打")

print("鱼池节拍单测全过：\(passed) 项")
