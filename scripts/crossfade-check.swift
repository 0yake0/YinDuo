// 切歌过渡单测：增益曲线 / 逐采样坡 / 起交叉时机 / 档位，再用真 CrossfadeFaderUnit 离线渲染两种切歌，量断音和爆音。
// 由 scripts/test-crossfade.sh 跟 App/CrossfadeCore.swift、App/CrossfadeFader.swift 一起编译。
import AVFoundation
import Foundation

var fails = 0, checks = 0
func check(_ ok: Bool, _ msg: @autoclosure () -> String) {
    checks += 1
    if !ok { fails += 1; print("✗ " + msg()) }
}
func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }

// MARK: 1. 等功率曲线
check(near(CrossfadeCurve.fadeIn(0), 0) && near(CrossfadeCurve.fadeIn(1), 1), "fadeIn 端点")
check(near(CrossfadeCurve.fadeOut(0), 1) && near(CrossfadeCurve.fadeOut(1), 0), "fadeOut 端点")
check(near(CrossfadeCurve.fadeIn(-3), 0) && near(CrossfadeCurve.fadeIn(7), 1), "越界钳住")
var prevIn = -1.0, prevOut = 2.0
for k in 0...1000 {
    let p = Double(k) / 1000
    let i = CrossfadeCurve.fadeIn(p), o = CrossfadeCurve.fadeOut(p)
    check(near(i * i + o * o, 1, 1e-12), "等功率 p=\(p): in²+out²=\(i * i + o * o)")
    check(i >= prevIn && o <= prevOut, "单调 p=\(p)")
    prevIn = i; prevOut = o
}
check(near(CrossfadeCurve.fadeIn(0.5), sqrt(0.5), 1e-12), "中点 -3dB（各 0.707）")
// 中途改方向：从当前值接着走，起点不跳
for from in [0.0, 0.3, 0.8, 1.0] { for to in [0.0, 0.5, 1.0] {
    check(near(CrossfadeCurve.value(from: from, to: to, p: 0), from), "value 起点 \(from)→\(to)")
    check(near(CrossfadeCurve.value(from: from, to: to, p: 1), to), "value 终点 \(from)→\(to)")
}}

// MARK: 2. 逐采样坡 FadeRamp
do {
    var r = FadeRamp(gain: 1)
    let n = 44_100 * 2
    r.start(to: 0, frames: n)
    var last: Float = 1, maxStep: Float = 0
    for _ in 0..<n { let g = r.next(); maxStep = max(maxStep, abs(g - last)); check(g <= last + 1e-7, "淡出单调"); last = g }
    check(last == 0 && !r.isRamping, "2s 淡出走完到 0（实际 \(last)）")
    check(Double(maxStep) <= .pi / 2 / Double(n) * 1.01, "淡出每采样最大步长 \(maxStep) ≤ π/2N")
    _ = r.next(); check(r.gain == 0, "走完停在 0")
    // 渐到一半反向
    r.start(from: 0, to: 1, frames: 1000)
    for _ in 0..<400 { _ = r.next() }
    let mid = r.gain
    r.start(to: 0, frames: 1000)
    check(abs(r.next() - mid) < 0.01, "反向时从当前增益接着走（\(mid)）")
    r.start(to: 0.25, frames: 0)
    check(r.gain == 0.25 && !r.isRamping, "frames=0 立刻到位")
}
// apply：多声道同一采样同一增益
do {
    var r = FadeRamp(gain: 1)
    r.start(to: 0, frames: 8)
    let a = UnsafeMutablePointer<Float>.allocate(capacity: 8), b = UnsafeMutablePointer<Float>.allocate(capacity: 8)
    a.initialize(repeating: 1, count: 8); b.initialize(repeating: 2, count: 8)
    let planes = UnsafeMutableBufferPointer<UnsafeMutablePointer<Float>>.allocate(capacity: 2)
    planes[0] = a; planes[1] = b
    r.apply(planes, frames: 8)
    for i in 0..<8 { check(abs(b[i] - 2 * a[i]) < 1e-6, "声道同增益 i=\(i)") }
    check(a[7] == 0, "最后一个采样到 0")
    var flat = FadeRamp(gain: 1)
    a.initialize(repeating: 0.5, count: 8)
    flat.apply(planes, frames: 8)
    check(a[3] == 0.5, "增益 1 不走坡 = 直通")
}

// MARK: 3. 档位
check(CrossfadeChoice.allCases.map(\.name) == ["关", "短", "2s", "4s", "8s"], "档位顺序与名字")
check(CrossfadeChoice.defaultChoice == .s2, "默认 2s")
let ud = UserDefaults(suiteName: "crossfade-test-\(getpid())")!
check(CrossfadeChoice.current(ud) == .s2, "没设过 = 2s")
ud.set(0, forKey: CrossfadeChoice.storageKey); check(CrossfadeChoice.current(ud) == .off, "设 关 读回 关（0 不是没设）")
ud.set(8, forKey: CrossfadeChoice.storageKey); check(CrossfadeChoice.current(ud) == .s8, "设 8s 读回")
ud.set(3, forKey: CrossfadeChoice.storageKey); check(CrossfadeChoice.current(ud) == .s2, "脏值回默认")
check(CrossfadeChoice.off.naturalSeconds == 0 && CrossfadeChoice.off.manualSeconds == 0, "关 = 不渐")
check(CrossfadeChoice.short.naturalSeconds == 0.4, "短 = 0.4s")
for c in [CrossfadeChoice.short, .s2, .s4, .s8] {
    check(c.manualSeconds >= 0.3 && c.manualSeconds <= 0.5, "\(c.name) 手动切歌 0.3–0.5s")
}
check(CrossfadeChoice.s4.naturalSeconds == 4 && CrossfadeChoice.s8.naturalSeconds == 8, "4s / 8s")

// MARK: 4. 起交叉的时机
func plan(_ rem: Double, dur: Double = 240, sec: Double = 2, ready: Bool = true, sleep: Bool = false) -> Double? {
    CrossfadePlan.naturalStart(remaining: rem, songDuration: dur, seconds: sec, nextReady: ready, sleepFading: sleep)
}
check(plan(10) == nil, "剩 10s 不起")
check(plan(2.04) != nil, "剩 2.04s（窗口内）起")
check(plan(1.5) == 1.5, "错过窗口晚到：用剩余时长")
check(plan(0.1) == nil, "剩 0.1s 太晚，走老路")
check(plan(2, ready: false) == nil, "下一首没取好不起")
check(plan(2, sleep: true) == nil, "睡眠淡出中不起")
check(plan(2, sec: 0) == nil, "关 不起")
check(plan(7.9, sec: 8) != nil && plan(8.2, sec: 8) == nil, "8s 档窗口")
check(plan(5, dur: 20, sec: 8) == 5, "20s 短歌 8s 档压到 5s（1/4）")
check(plan(6, dur: 20, sec: 8) == nil, "20s 短歌剩 6s 不起")
check(CrossfadePlan.effectiveSeconds(2, songDuration: 1) == 0.4, "极短歌也至少 0.4s")
check(CrossfadePlan.effectiveSeconds(0.4, songDuration: 1) == 0.4, "短档不被压")
// 0.1s 一拍的计时器：从远处每 0.1s 递减，一定能在 [fade-0.1, fade+lead] 内起
for sec in [0.4, 2, 4, 8] {
    var rem = 30.0 + Double.random(in: 0..<0.1), hit: Double?
    while rem > 0 && hit == nil { hit = plan(rem, sec: sec).map { _ in rem }; rem -= 0.1 }
    check(hit != nil && hit! <= sec + CrossfadePlan.lead && hit! > sec - 0.1 - 1e-9, "\(sec)s 档 0.1s 拍子起于剩 \(hit ?? -1)")
}

// MARK: 5. 离线渲染：真 CrossfadeFaderUnit，两槽交叉
let sr = 44_100.0
let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
func tone(_ f: Double, _ seconds: Double) -> AVAudioPCMBuffer {
    let n = AVAudioFrameCount(sr * seconds)
    let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n)!
    b.frameLength = n
    for c in 0..<2 { let p = b.floatChannelData![c]; for i in 0..<Int(n) { let t = Double(i) / sr
        p[i] = Float(0.12 * sin(2 * .pi * f * t) + 0.06 * sin(2 * .pi * f * 1.5 * t) + 0.04 * sin(2 * .pi * f * 2 * t)) } }
    return b
}

/// 渲染场景：A 从 0 开始（硬边），在 switchAt 秒处换 B；fade=0 = 旧代码那样硬停 A 硬起 B。
/// natural=true：A 在结尾前 fade 秒起交叉，A 刚好在文件尾收完。
func render(switchAt: Double, fade: Double, total: Double, natural: Bool) throws -> [Float] {
    let engine = AVAudioEngine()
    try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 512)
    let mix = AVAudioMixerNode()
    engine.attach(mix)
    let pa = AVAudioPlayerNode(), pb = AVAudioPlayerNode()
    let fa = CrossfadeFaderNode.make(), fb = CrossfadeFaderNode.make()
    for (i, (p, f)) in [(pa, fa), (pb, fb)].enumerated() {
        engine.attach(p); engine.attach(f)
        engine.connect(p, to: f, format: fmt)
        engine.connect(f, to: mix, fromBus: 0, toBus: AVAudioNodeBus(i), format: fmt)
    }
    engine.connect(mix, to: engine.mainMixerNode, format: fmt)
    let aLen = natural ? switchAt + fade : total
    pa.scheduleBuffer(tone(220, aLen))
    let ua = CrossfadeFaderNode.unit(fa)!, ub = CrossfadeFaderNode.unit(fb)!
    try engine.start()
    pa.play(at: nil)
    let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 512)!
    var mono: [Float] = []
    let switchFrame = Int(switchAt * sr)
    var switched = false
    while mono.count < Int(total * sr) {
        if !switched && mono.count >= switchFrame {
            switched = true
            if fade > 0 {
                ua.ramp(to: 0, seconds: fade)
                ub.ramp(to: 0, seconds: 0)
                pb.scheduleBuffer(tone(330, total))
                pb.play(at: nil)
                ub.ramp(to: 1, seconds: fade, from: 0)
            } else {
                pa.stop()
                pb.scheduleBuffer(tone(330, total))
                pb.play(at: nil)
            }
        }
        let st = try engine.renderOffline(512, to: out)
        guard st == .success else { break }
        let l = out.floatChannelData![0]
        for i in 0..<Int(out.frameLength) { mono.append(l[i]) }
    }
    engine.stop()
    return mono
}

/// 指标：①爆音 = 一阶差分的最大值（相邻采样跳变），对照稳态时的最大差分；②断音 = 10ms 窗 RMS 的最小值 / 稳态 RMS。
func metrics(_ x: [Float], around s: Double, window: Double) -> (jumpRatio: Double, dipDB: Double) {
    func rms(_ a: Int, _ b: Int) -> Double { var t = 0.0; for i in a..<b { t += Double(x[i] * x[i]) }; return sqrt(t / Double(b - a)) }
    func maxDiff(_ a: Int, _ b: Int) -> Double { var m = 0.0; for i in max(1, a)..<b { m = max(m, Double(abs(x[i] - x[i - 1]))) }; return m }
    // 稳态参照：A 段（1–2s）和 B 段（结尾前 1s）各量一次，跳变按两首里斜率大的算（B 音高高 1.5 倍，斜率本来就大）
    let ref = rms(Int(1.0 * sr), Int(2.0 * sr))
    let refDiff = max(maxDiff(Int(1.0 * sr), Int(2.0 * sr)), maxDiff(x.count - Int(1.0 * sr), x.count))
    let a = Int((s - 0.2) * sr), b = Int((s + window + 0.2) * sr)
    var minR = Double.infinity
    var i = a; let w = Int(0.01 * sr)
    while i + w <= b { minR = min(minR, rms(i, i + w)); i += w / 2 }
    return (maxDiff(a, b) / refDiff, 20 * log10(max(minR, 1e-9) / ref))
}

func wav(_ x: [Float], _ path: String) {
    guard !path.isEmpty else { return }
    let mf = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1)!
    let b = AVAudioPCMBuffer(pcmFormat: mf, frameCapacity: AVAudioFrameCount(x.count))!
    b.frameLength = AVAudioFrameCount(x.count)
    x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
    if let f = try? AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: mf.settings) { try? f.write(from: b) }
}

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
do {
    let hard = try render(switchAt: 3, fade: 0, total: 5, natural: false)
    let manual = try render(switchAt: 3, fade: CrossfadeChoice.shortSeconds, total: 5, natural: false)
    let natural = try render(switchAt: 3, fade: 2, total: 6, natural: true)
    let mh = metrics(hard, around: 3, window: 0), mm = metrics(manual, around: 3, window: 0.4), mn = metrics(natural, around: 3, window: 2)
    print(String(format: "离线渲染  硬切(旧)：最大跳变 %.2f× 稳态，最低 %.1f dB", mh.jumpRatio, mh.dipDB))
    print(String(format: "离线渲染  手动 0.4s：最大跳变 %.2f× 稳态，最低 %.1f dB", mm.jumpRatio, mm.dipDB))
    print(String(format: "离线渲染  自然 2s：  最大跳变 %.2f× 稳态，最低 %.1f dB", mn.jumpRatio, mn.dipDB))
    check(mh.jumpRatio > 1.5, "对照组：旧硬切应该能量出跳变（\(mh.jumpRatio)）")
    check(mm.jumpRatio < 1.2, "手动短渐变无爆音（跳变 \(mm.jumpRatio)× 稳态）")
    check(mn.jumpRatio < 1.2, "自然交叉无爆音（跳变 \(mn.jumpRatio)× 稳态）")
    check(mn.dipDB > -3.5, "自然交叉无断音（最低 \(mn.dipDB) dB，等功率中点不该塌）")
    check(mm.dipDB > -6.5, "手动短渐变不断音（最低 \(mm.dipDB) dB）")
    // 交叉后只剩 B（A 已渐到 0）
    func rmsAt(_ x: [Float], _ t: Double) -> Double { let a = Int(t * sr); var s = 0.0; for i in a..<a + 4410 { s += Double(x[i] * x[i]) }; return sqrt(s / 4410) }
    check(abs(rmsAt(natural, 5.5) / rmsAt(natural, 1.5) - 1) < 0.1, "交叉后电平回到稳态")
    wav(hard, outDir.isEmpty ? "" : outDir + "/offline-hard.wav")
    wav(manual, outDir.isEmpty ? "" : outDir + "/offline-manual.wav")
    wav(natural, outDir.isEmpty ? "" : outDir + "/offline-natural.wav")
} catch {
    check(false, "离线渲染失败：\(error)")
}

print(fails == 0 ? "✓ 切歌过渡 \(checks) 项全部通过" : "✗ \(fails)/\(checks) 项失败")
exit(fails == 0 ? 0 : 1)
