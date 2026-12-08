import Accelerate
import Foundation
import os
import PondKit
import QuartzCore
import SwiftUI

// 音乐频谱带动鱼池（不吓跑鱼）。
//
// 链路：EffectPlayer 输出 tap ──(只拷样本)──▶ PondBeatRing ──(鱼池每帧，主线程)──▶ PondBeatAnalyzer（6 段 FFT + 低频起拍）
//      ──▶ PondBeat：重拍 → `PondController.pulse`（只扰动水面高度场，不走 touch/scare）；人声/中高频 → `beatGlow`（焦散亮纹）；
//          暂停 → `calmWaves`（1–2 秒内收平）。
// 6 段的频率边界和 dB 窗口标定照搬上游 `Vendor/YinDuo-core/.../AudioSpectrum.swift` 的背景 6 段（底鼓/贝斯/低中/人声/齿音/空气）。
// 上游那个类是 internal、绑在上游 PlayerService 的单例上，而且 FFT 在 tap 线程里做；我们的播放链是 EffectPlayer，
// 所以在这里按同样标定自己算，FFT 挪到主线程按帧消费（每帧 1–3 次 1024 点 FFT，几十微秒）。

// MARK: - 节拍分析核心（纯逻辑，scripts/test-pond-beat.sh 摘出来单测）

/// 音频 tap → 分析器的样本环。tap 线程只做「混成单声道 + 拷进环」，不分配、不做 FFT。
/// 写指针 / 采样率 / 最近一块的大小和时刻放在一把极短的锁里（tap 线程不是实时渲染线程，锁只护几个整数）。
final class PondBeatRing: @unchecked Sendable {
    static let capacity = 1 << 15            // 32768 样本 ≈ 0.7 秒 @48k
    private static let mask = capacity - 1
    private let buf: UnsafeMutablePointer<Float>

    struct Head: Sendable {
        var written = 0                      // 累计写入样本数
        var sampleRate: Double = 44_100
        var chunk = 0                        // 最近一次 tap 回调的帧数（iOS 常给 ~0.1 秒一块）
        var at: TimeInterval = 0             // 最近一次写入的时刻（systemUptime）
    }
    private let head = OSAllocatedUnfairLock(initialState: Head())

    init() {
        buf = .allocate(capacity: Self.capacity)
        buf.initialize(repeating: 0, count: Self.capacity)
    }
    deinit { buf.deallocate() }

    /// tap 线程调用。right 为 nil = 单声道。
    func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frames: Int, sampleRate: Double,
               now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard frames > 0 else { return }
        var w = head.withLock { $0.written }
        for i in 0..<frames {
            let v = right.map { (left[i] + $0[i]) * 0.5 } ?? left[i]
            buf[w & Self.mask] = v.isFinite ? v : 0
            w += 1
        }
        let total = w
        head.withLock { h in
            h.written = total
            h.sampleRate = sampleRate > 0 ? sampleRate : 44_100
            h.chunk = frames
            h.at = now
        }
    }

    var snapshot: Head { head.withLock { $0 } }

    /// 拷出 [start, start+count)（调用方保证没被覆盖）。
    func read(into dst: UnsafeMutablePointer<Float>, from start: Int, count: Int) {
        for i in 0..<count { dst[i] = buf[(start + i) & Self.mask] }
    }
}

/// 低频起拍：正向频谱变化（spectral flux）对移动噪底 + 冷却。思路同上游 SpectrumOnsetDetector（aubio 式）。
struct PondOnsetDetector {
    private var average: Float = 0
    private var deviation: Float = 0
    private var cooldown: Float = 0
    private var primed = false

    mutating func advance(flux: Float, audible: Bool, delta: Float) -> Float {
        cooldown = max(0, cooldown - delta)
        guard primed else { primed = true; average = flux; return 0 }
        let threshold = max(0.012, average + deviation * 1.5)
        let onset = audible && cooldown == 0 && flux > threshold
            ? min(1, (flux - threshold) / max(0.05, threshold * 2)) : 0
        let k = 1 - expf(-delta / 0.45)
        deviation += (abs(flux - average) - deviation) * k
        average += (flux - average) * k
        if onset > 0 { cooldown = 0.12 }
        return onset
    }
}

/// 6 段频谱 + 低频起拍 + 人声亮度。全部在调用方线程（主线程）上算，缓冲区一次分配好。
final class PondBeatAnalyzer {
    static let fftSize = 1024
    static let hop = 512
    private static let log2n = vDSP_Length(10)
    private static let binCount = fftSize / 2

    /// 底鼓 / 贝斯 / 低中 / 人声 / 齿音 / 空气（边界与 dB 窗口同上游 AudioSpectrum 背景 6 段）。
    static let bands: [(low: Float, high: Float, floorDB: Float, ceilingDB: Float)] = [
        (40, 120, -44, -18),
        (120, 300, -44, -20),
        (300, 800, -46, -26),
        (800, 2_000, -60, -34),
        (2_000, 5_000, -68, -44),
        (5_000, 12_000, -76, -54),
    ]
    static let bandNames = ["底鼓", "贝斯", "低中", "人声", "齿音", "空气"]

    private static let attack: Float = 0.03, release: Float = 0.16
    private static let windowRelaxDBPerSecond: Float = 1, windowRise: Float = 0.15, windowFall: Float = 0.5
    private static let minWindowDB: Float = 6, maxWindowDB: Float = 42
    private static let noSignalDB: Float = -95, silenceDB: Float = -70

    /// 0…1 每段电平（平滑、按段自适应归一）。
    private(set) var levels = [Float](repeating: 0, count: 6)
    /// 0…1 人声/中高频亮度（再平滑一层：亮纹别闪）。
    private(set) var glow: Float = 0
    /// 上次 take 以来最大的低频起拍强度。
    private var onsetPeak: Float = 0
    /// 已分析到的样本位置（环里的绝对下标）。
    private(set) var readPos = 0
    private(set) var hopsAnalyzed = 0

    private var sampleRate: Double = 0
    private var binLo = [Int](repeating: 0, count: 6), binHi = [Int](repeating: 0, count: 6)
    private var hiDB = [Float](repeating: 0, count: 6), loDB = [Float](repeating: 0, count: 6)
    private var fluxLo = 1, fluxHi = 1
    private var detector = PondOnsetDetector()
    /// 底鼓段前两跳的 dB（判「真的猛地变响了」）
    private var kickDB1: Float = -200, kickDB2: Float = -200

    private let window = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
    private let block = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
    private let realp = UnsafeMutablePointer<Float>.allocate(capacity: binCount)
    private let imagp = UnsafeMutablePointer<Float>.allocate(capacity: binCount)
    private let mags = UnsafeMutablePointer<Float>.allocate(capacity: binCount)
    private let prevLog = UnsafeMutablePointer<Float>.allocate(capacity: binCount)
    private let fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))

    init() {
        vDSP_hann_window(window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        prevLog.initialize(repeating: 0, count: Self.binCount)
        adopt(sampleRate: 44_100)
    }

    deinit {
        [window, block, realp, imagp, mags, prevLog].forEach { $0.deallocate() }
        if let fft { vDSP_destroy_fftsetup(fft) }
    }

    private func adopt(sampleRate sr: Double) {
        sampleRate = sr
        let bw = Float(sr) / Float(Self.fftSize)
        for i in 0..<6 {
            binLo[i] = max(1, Int(Self.bands[i].low / bw))
            binHi[i] = min(Self.binCount - 1, Int(Self.bands[i].high / bw))
            hiDB[i] = Self.bands[i].ceilingDB
            loDB[i] = Self.bands[i].floorDB
        }
        fluxLo = max(1, Int(40 / bw))
        fluxHi = min(Self.binCount - 1, Int(150 / bw))
    }

    /// 停播 / 换歌：电平归零，起拍检测重新学噪底。
    func reset(keepPosition: Bool = true) {
        for i in 0..<6 { levels[i] = 0 }
        glow = 0
        onsetPeak = 0
        detector = PondOnsetDetector()
        kickDB1 = -200; kickDB2 = -200
        prevLog.update(repeating: 0, count: Self.binCount)
        adopt(sampleRate: sampleRate)
        if !keepPosition { readPos = 0 }
    }

    /// 取走（并清零）上次以来最强的低频起拍，0 = 没有。
    func takeOnset() -> Float { defer { onsetPeak = 0 }; return onsetPeak }

    /// 每帧调用：把环里「此刻耳朵该听到」为止的样本按 512 一跳分析完。
    /// tap 往往 0.1 秒给一大块；这里落后最近一块的大小、再按真实时间往前推，起拍就按耳朵的节奏均匀放出来，不会一块一块地蹦。
    @discardableResult
    func advance(ring: PondBeatRing, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int {
        let h = ring.snapshot
        guard h.written > 0 else { return 0 }
        if h.sampleRate != sampleRate { adopt(sampleRate: h.sampleRate) }
        let ahead = Int(max(0, now - h.at) * h.sampleRate)
        let target = min(h.written, h.written - h.chunk + ahead)
        // 落后太多（刚开播 / 卡了一下）：直接跳到最近，旧拍子不补放
        if target - readPos > Int(h.sampleRate * 0.4) || readPos > h.written {
            readPos = max(0, target - Self.fftSize)
        }
        var n = 0
        while readPos + Self.fftSize <= target && n < 8 {
            ring.read(into: block, from: readPos, count: Self.fftSize)
            analyze(dt: Float(Self.hop) / Float(sampleRate))
            readPos += Self.hop
            n += 1
        }
        hopsAnalyzed += n
        return n
    }

    /// 直接分析一窗（单测 / 离线用）。
    func analyze(samples: UnsafePointer<Float>, sampleRate sr: Double) {
        if sr != sampleRate { adopt(sampleRate: sr) }
        block.update(from: samples, count: Self.fftSize)
        analyze(dt: Float(Self.hop) / Float(sr))
    }

    private func analyze(dt: Float) {
        guard let fft else { return }
        let n = Self.fftSize
        vDSP_vmul(block, 1, window, 1, block, 1, vDSP_Length(n))
        var split = DSPSplitComplex(realp: realp, imagp: imagp)
        block.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2)) }
        vDSP_fft_zrip(fft, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, mags, 1, vDSP_Length(Self.binCount))
        var scale: Float = 1 / Float(2 * n)
        vDSP_vsmul(mags, 1, &scale, mags, 1, vDSP_Length(Self.binCount))

        let atk = 1 - expf(-dt / Self.attack), rel = 1 - expf(-dt / Self.release)
        let relax = Self.windowRelaxDBPerSecond * dt
        let rise = 1 - expf(-dt / Self.windowRise), fall = 1 - expf(-dt / Self.windowFall)
        var lowDB: Float = -200
        var lowNow: Float = 0          // 底鼓此刻（未平滑）的电平：平滑后的电平在起拍那一跳才爬到三成，拿它判会漏拍
        for i in 0..<6 {
            let lo = binLo[i], hi = binHi[i]
            guard hi >= lo else { continue }
            var sum: Float = 0
            vDSP_sve(mags.advanced(by: lo), 1, &sum, vDSP_Length(hi - lo + 1))
            let db = 20 * log10f(max(sum / Float(hi - lo + 1), 1e-9))
            if i == 0 { lowDB = db }
            var h = hiDB[i], l = loDB[i]
            if db > Self.noSignalDB {
                if db > h { h += (db - h) * rise } else { h -= relax }
                if db < l { l += (db - l) * fall } else { l += relax }
                if h - l > Self.maxWindowDB { l = h - Self.maxWindowDB }
                if h - l < Self.minWindowDB { let m = (h + l) / 2; h = m + Self.minWindowDB / 2; l = m - Self.minWindowDB / 2 }
            }
            hiDB[i] = h; loDB[i] = l
            let target: Float = h > Self.silenceDB ? min(max((db - l) / (h - l), 0), 1) : 0
            if i == 0 { lowNow = target }
            levels[i] += (target - levels[i]) * (target > levels[i] ? atk : rel)
        }

        // 低频起拍：只看底鼓段 40–150 Hz 的对数压缩谱正向变化（贝斯线/人声基频的颤音不算拍子）
        var flux: Float = 0
        for b in fluxLo...fluxHi {
            let c = log1pf(mags[b] * 1000)
            flux += max(0, c - prevLog[b])
        }
        flux /= Float(fluxHi - fluxLo + 1)
        for b in 0..<Self.binCount { prevLog[b] = log1pf(mags[b] * 1000) }
        // 底鼓此刻得真有分量才算拍：人声颤音、hi-hat 漏下来的低频起伏不算，也不占冷却（否则紧跟着的真鼓点被吞掉）
        // 鼓点 = 底鼓段比前两跳最低处猛涨 ≥ 4dB；颤音只是来回晃 1–2dB
        let jump = lowDB - min(kickDB1, kickDB2)
        kickDB2 = kickDB1; kickDB1 = lowDB
        let onset = detector.advance(flux: flux, audible: lowDB > Self.silenceDB && lowNow > 0.45 && jump > 4, delta: dt)
        onsetPeak = max(onsetPeak, onset * (0.5 + 0.5 * lowNow))

        let voice = levels[3] * 0.6 + levels[4] * 0.4
        let gk = 1 - expf(-dt / (voice > glow ? 0.08 : 0.4))
        glow += (voice - glow) * gk
    }
}

/// 节拍 → 鱼池的映射（纯函数，单测用）。
enum PondBeatMap {
    /// 起拍强度低于这个不打涟漪。
    static let onsetThreshold: Float = 0.12
    /// 涟漪强度 0…1：设置的强度 × 起拍力度（下限 0.35，免得轻拍几乎看不见）。
    static func pulseStrength(onset: Float, intensity: Float) -> Float {
        guard onset >= onsetThreshold, intensity > 0 else { return 0 }
        return min(1, intensity * (0.35 + 0.65 * min(onset, 1)))
    }
    /// 焦散亮纹：设置强度 × 人声亮度（强度 0.6 时最多 ~0.8）。
    static func glow(_ g: Float, intensity: Float) -> Float { min(1, max(0, g) * intensity * 1.35) }
}

// MARK: - 核心结束

/// 鱼池节拍驱动：每个鱼池帧（主线程）读频谱、打涟漪、调焦散。
@MainActor
final class PondBeat {
    static let shared = PondBeat()
    static let enabledKey = "pondBeatOn"
    static let strengthKey = "pondBeatStrength"
    static let fishKey = "pondBeatFish"
    static let defaultStrength = 0.6

    /// EffectPlayer 的输出 tap 往这里写（tap 线程，只拷样本）。
    nonisolated static let ring = PondBeatRing()

    private let analyzer = PondBeatAnalyzer()
    private weak var player: SongPlayer?
    private var controller: PondController?
    private var enabled = true
    private var intensity: Float = Float(defaultStrength)
    private var wasLive = false
    private var glow: Float = 0
    private var settingsObserver: NSObjectProtocol?

    private init() {}

    func attach(player: SongPlayer, controller: PondController) {
        self.player = player
        self.controller = controller
        loadSettings()
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadSettings() }
        }
        controller.onFrame = { [weak self] dt in self?.tick(dt: dt) }
    }

    private func loadSettings() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: Self.enabledKey) as? Bool ?? true
        intensity = Float(d.object(forKey: Self.strengthKey) as? Double ?? Self.defaultStrength)
        let fish = PondScene.BeatFishResponse(rawValue: d.string(forKey: Self.fishKey) ?? "") ?? .sway
        controller?.beatFish = fish
    }

    private func tick(dt: Double) {
        let t0 = CACurrentMediaTime()
        defer { tickSeconds += CACurrentMediaTime() - t0; tickCount += 1 }
        guard let controller else { return }
        let live = enabled && !forceOff && intensity > 0.01 && (player?.isPlaying ?? false)
        if !live {
            if wasLive {
                controller.calmWaves(seconds: 1.5)     // 暂停后 1–2 秒波纹逐渐平息
                analyzer.reset()
                wasLive = false
            }
            glow *= expf(-Float(dt) * 3)
            controller.beatGlow = glow
            return
        }
        wasLive = true
        analyzer.advance(ring: Self.ring)
        let s = PondBeatMap.pulseStrength(onset: analyzer.takeOnset(), intensity: intensity)
        if s > 0 { controller.pulse(strength: s) }
        glow = PondBeatMap.glow(analyzer.glow, intensity: intensity)
        controller.beatGlow = glow
    }

    /// 体检 / 调试：6 段电平、已分析的跳数、节拍逻辑累计耗时（秒，主线程）。
    var levels: [Float] { analyzer.levels }
    var hopsAnalyzed: Int { analyzer.hopsAnalyzed }
    private(set) var tickSeconds: Double = 0
    private(set) var tickCount = 0
    /// 体检用：临时开关（不写设置）。
    var forceOff = false
}

// MARK: - 截图 / 体检用演示曲

/// POND_BEAT_DEMO=1：不登录也能看效果——现合成一段 40 秒 120 BPM「底鼓 + 人声样的和声」WAV（写到 Caches），当一首歌放。
enum PondBeatDemo {
    @MainActor static func playIfRequested(_ player: SongPlayer) {
        guard ProcessInfo.processInfo.environment["POND_BEAT_DEMO"] == "1" else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let url = try? makeWAV() else { return }
            DispatchQueue.main.async {
                player.load(NowSong(title: "节拍演示", artist: "音多", coverURL: nil, audio: url, lrc: ""))
            }
        }
    }

    static func makeWAV(seconds: Double = 40) throws -> URL {
        let sr = 44_100.0
        let n = Int(sr * seconds), beat = Int(sr * 0.5)
        var pcm = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sr
            let ph = 220 * t - 220 * 0.01 / (2 * .pi * 5.5) * cos(2 * .pi * 5.5 * t)
            var v = 0.0
            if t > 2 { for h in 1...12 { v += 0.05 / Double(h).squareRoot() * sin(2 * .pi * ph * Double(h) + Double(h)) } }
            let k = i % beat
            if k < Int(sr * 0.25) {
                let kt = Double(k) / sr
                v += 0.55 * exp(-kt / 0.08) * sin(2 * .pi * (60 + 60 * exp(-kt / 0.03)) * kt)
            }
            pcm[i] = Int16(max(-1, min(1, v)) * 32_000)
        }
        var d = Data()
        func u32(_ x: UInt32) { withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ x: UInt16) { withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + n * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(sr)); u32(UInt32(sr) * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(n * 2))
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pond-beat-demo.wav")
        try d.write(to: url)
        return url
    }
}

/// 设置 → 鱼池：「跟着音乐起波纹」开关 + 强度 + 鱼对节拍。`PondPickerForm` 与融合设置页的鱼池页共用。
struct PondBeatSettingsSection: View {
    @AppStorage(PondBeat.enabledKey) private var on = true
    @AppStorage(PondBeat.strengthKey) private var strength = PondBeat.defaultStrength
    @AppStorage(PondBeat.fishKey) private var fish = PondScene.BeatFishResponse.sway.rawValue

    var body: some View {
        Section {
            Toggle("跟着音乐起波纹", isOn: $on)
            if on {
                HStack(spacing: 10) {
                    Image(systemName: "drop").foregroundStyle(.secondary)
                    Slider(value: $strength, in: 0.15...1)
                    Image(systemName: "water.waves").foregroundStyle(.secondary)
                }
                Picker("鱼对节拍", selection: $fish) {
                    Text("不理会").tag(PondScene.BeatFishResponse.ignore.rawValue)
                    Text("轻微摆尾").tag(PondScene.BeatFishResponse.sway.rawValue)
                }
                .pickerStyle(.segmented)
            }
        } header: { Text("音乐波纹") } footer: {
            Text(on ? "重拍时在池心或空旷处荡开一圈柔和的涟漪（避开鱼，不会把鱼吓跑），人声让水底的光纹更亮、流得快一点；暂停后一两秒水面平静下来。"
                    : "水面不随音乐起波纹（手指点水、字入水照旧）。")
        }
    }
}
