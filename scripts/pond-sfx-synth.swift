// 水声「合成」选项的原始声音：第一版（a92f714）的程序合成，原样保留（噪声 + 滤波 + 频率扫描 + 包络）。
// 只给 scripts/make-pond-sfx-assets.py 用：编译运行后把原始采样导出成 f32le，由 python 统一响度后做成 App/Resources/Sounds/*synth*.caf。
// 不进 App target（App 里不跑任何 DSP，所有选项都是 .caf 资源）。
import Darwin
import Foundation

struct PondSFXRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    /// -1…1
    mutating func next() -> Float {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Float(Int64(bitPattern: z)) / Float(Int64.max)
    }
}

@inline(__always) func pondLerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inline(__always) func pondClamp(_ v: Float, _ lo: Float = 0, _ hi: Float = 1) -> Float { min(hi, max(lo, v)) }


enum PondSFXSynth {
    static let sampleRate: Float = 44100

    /// 字入水「咚 / 扑通」。size = 字号（点）：越大越低越闷越长。semitones = 音高微调。
    /// layers = 2 时叠一层略低、略晚的声音，是「几个字同时落水」合并出来的更厚的声。
    static func splash(size: Float, semitones: Float, layers: Int, seed: UInt64) -> [Float] {
        let sr = sampleRate
        let n = pondClamp((size - 18) / 46)
        let ratio = powf(2, semitones / 12)
        let dur: Float = 0.26 + 0.2 * n
        let count = Int(dur * sr)
        var out = [Float](repeating: 0, count: count)
        for layer in 0..<max(1, layers) {
            var rng = PondSFXRandom(seed: seed &+ UInt64(layer) &* 7919)
            let lr: Float = layer == 0 ? 1 : 0.8
            let delay = Int(Float(layer) * 0.009 * sr)
            let gain: Float = layer == 0 ? 1 : 0.7
            let thump0 = pondLerp(300, 130, n) * ratio * lr
            let thump1 = thump0 * 0.45
            let bubble0 = pondLerp(950, 420, n) * ratio * lr
            let cutoff = pondLerp(3800, 1600, n)
            let a = 1 - expf(-2 * .pi * cutoff / sr)
            var lp: Float = 0, lp2: Float = 0
            var tp: Float = 0, bp: Float = 0
            let thumpTau = 0.07 + 0.05 * n, bubbleTau = 0.05 + 0.04 * n
            var i = 0
            while i + delay < count {
                let t = Float(i) / sr
                let tf = thump1 + (thump0 - thump1) * expf(-t / 0.05)
                tp += 2 * .pi * tf / sr
                let thump = sinf(tp) * expf(-t / thumpTau) * (1 - expf(-t / 0.002))
                let tb = max(0, t - 0.008)
                let bf = bubble0 * (1 + 0.5 * (1 - expf(-tb / 0.03)))
                bp += 2 * .pi * bf / sr
                let bubble = sinf(bp) * expf(-tb / bubbleTau) * (1 - expf(-tb / 0.003)) * 0.55 * (t > 0.008 ? 1 : 0)
                lp += a * (rng.next() - lp)
                lp2 += a * (lp - lp2)
                let nz = lp2 * 3.2 * expf(-t / 0.025)
                out[i + delay] += (thump * 0.9 + bubble + nz) * gain
                i += 1
            }
        }
        return finish(out, peak: 0.55 + 0.35 * n + (layers > 1 ? 0.08 : 0))
    }

    /// 点水「啵 / 水滴」。strength 0…1：越用力越响越低。
    static func drip(strength: Float, semitones: Float, seed: UInt64) -> [Float] {
        let sr = sampleRate
        let ratio = powf(2, semitones / 12)
        let f0 = pondLerp(760, 600, strength) * ratio
        let count = Int(0.22 * sr)
        var out = [Float](repeating: 0, count: count)
        var rng = PondSFXRandom(seed: seed)
        var ph: Float = 0, lp: Float = 0
        let a = 1 - expf(-2 * .pi * 4500 / sr)
        for i in 0..<count {
            let t = Float(i) / sr
            let f = f0 * (1 + 1.1 * (1 - expf(-t / 0.025)))
            ph += 2 * .pi * f / sr
            let env = expf(-t / 0.05) * (1 - expf(-t / 0.0015))
            lp += a * (rng.next() - lp)
            out[i] = (sinf(ph) + 0.15 * sinf(2 * ph)) * env + lp * 0.5 * expf(-t / 0.004)
        }
        return finish(out, peak: 0.45 + 0.3 * strength)
    }

    /// 鱼吃字：很轻很短的一声「啵」。
    static func eatBlip(semitones: Float, seed: UInt64) -> [Float] {
        let sr = sampleRate
        let ratio = powf(2, semitones / 12)
        let count = Int(0.11 * sr)
        var out = [Float](repeating: 0, count: count)
        var ph: Float = 0
        for i in 0..<count {
            let t = Float(i) / sr
            let f = 1000 * ratio * (1 + 0.8 * (1 - expf(-t / 0.015)))
            ph += 2 * .pi * f / sr
            out[i] = sinf(ph) * expf(-t / 0.025) * (1 - expf(-t / 0.001))
        }
        return finish(out, peak: 0.3)
    }

    /// 归一到 peak，软限幅，结尾 8ms 淡出（防止尾部爆音）。
    private static func finish(_ x: [Float], peak: Float) -> [Float] {
        var y = x
        let m = max(y.map { abs($0) }.max() ?? 1, 1e-6)
        let fade = Int(0.008 * sampleRate)
        for i in y.indices {
            var v = y[i] / m * peak * 1.2
            v = tanhf(v) / tanhf(1.2)
            let rem = y.count - i
            if rem < fade { v *= Float(rem) / Float(fade) }
            y[i] = v
        }
        return y
    }
}


struct PondStreamDSP {
    var target: Float = 0
    var bright: Float = 0.5
    private(set) var level: Float = 0
    private var rng = PondSFXRandom(seed: 0xA11CE)
    private var lp1: Float = 0, lp2: Float = 0, low: Float = 0
    private var phA: Float = 0, phB: Float = 1.3

    /// 划动速度（池边长 / 秒）→ 目标音量、亮度。
    mutating func drag(speed: Float) {
        let k = pondClamp(speed / 1.4)
        target = max(target * 0.5, powf(k, 0.7) * 0.6)
        bright = pondClamp(0.25 + k * 0.75)
    }

    mutating func render(_ out: UnsafeMutablePointer<Float>, frames: Int, sampleRate sr: Float = PondSFXSynth.sampleRate) {
        target *= expf(-Float(frames) / sr / 0.12)
        let fc = 350 + bright * 2200
        let a = 1 - expf(-2 * .pi * fc / sr)
        let aLow = 1 - expf(-2 * .pi * 140 / sr)
        let smooth = 1 - expf(-1 / (sr * 0.03))
        for i in 0..<frames {
            level += (target - level) * smooth
            lp1 += a * (rng.next() - lp1)
            lp2 += a * (lp1 - lp2)
            low += aLow * (lp2 - low)
            phA += 2 * .pi * 6.5 / sr; phB += 2 * .pi * 10.3 / sr
            let m = 0.55 + 0.45 * sinf(phA) * sinf(phB)
            out[i] = (lp2 - low) * level * m * 5.5
        }
        let twoPi = 2 * Float.pi
        if phA > twoPi { phA -= twoPi }
        if phB > twoPi { phB -= twoPi }
    }
}


// MARK: - 导出
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
func dump(_ name: String, _ x: [Float]) {
    let d = x.withUnsafeBufferPointer { Data(buffer: $0) }
    try! d.write(to: URL(fileURLWithPath: "\(outDir)/\(name).f32"))
    print("\(name) \(x.count) samples")
}
// 入水：四档字号（小 → 大）
for (n, size) in [("hi", 20), ("mid", 32), ("lo", 44), ("xl", 58)] as [(String, Float)] {
    dump("splash_\(n)", PondSFXSynth.splash(size: size, semitones: 0, layers: 1, seed: 11))
}
// 点水：三个微调版本
for (n, st) in [("a", 0), ("b", 1.5), ("c", -1.5)] as [(String, Float)] {
    dump("touch_\(n)", PondSFXSynth.drip(strength: 0.55, semitones: st, seed: 101))
}
// 鱼吃字：轻啵
for (n, st) in [("a", 0), ("b", 2)] as [(String, Float)] {
    dump("eat_\(n)", PondSFXSynth.eatBlip(semitones: st, seed: 201))
}
// 划水：恒定速度的流水（先跑 0.5s 让包络稳定，取后面 3.6s，由 python 做首尾交叉淡化成无缝循环）
var stream = PondStreamDSP()
var buf = [Float](repeating: 0, count: 512)
var rec = [Float]()
for blk in 0..<Int((4.1 * 44100) / 512) {
    stream.drag(speed: 1.0)
    buf.withUnsafeMutableBufferPointer { stream.render($0.baseAddress!, frames: 512) }
    if blk * 512 >= Int(0.5 * 44100) { rec += buf }
}
dump("stream", rec)
