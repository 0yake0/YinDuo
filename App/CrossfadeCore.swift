import Foundation

// MARK: - 切歌过渡核心（纯逻辑，scripts/test-crossfade.sh 直接编这个文件单测，别引 UIKit / AVFoundation）

/// 设置 → 播放 →「切歌过渡」：关 / 短 / 2s / 4s / 8s，默认 2s。rawValue = 档位（短 = 1）。
/// - 自然播完：在这首结束前 naturalSeconds 秒起下一首，等功率交叉淡化；
/// - 手动切歌（滚轮 / 线控 / 点歌）：一律短渐变 manualSeconds，只为不爆音；
/// - 关：跟以前一样硬切。
enum CrossfadeChoice: Int, CaseIterable, Identifiable {
    case off = 0, short = 1, s2 = 2, s4 = 4, s8 = 8

    static let storageKey = "crossfadeMode"
    static let defaultChoice: CrossfadeChoice = .s2
    /// 手动切歌 / 「短」档的渐变长度（秒）。
    static let shortSeconds = 0.4

    var id: Int { rawValue }
    var name: String {
        switch self {
        case .off: return "关"
        case .short: return "短"
        default: return "\(rawValue)s"
        }
    }

    /// 自然播完时的交叉淡化长度（0 = 不做）。
    var naturalSeconds: Double {
        switch self {
        case .off: return 0
        case .short: return Self.shortSeconds
        default: return Double(rawValue)
        }
    }

    /// 手动切歌的渐变长度（0 = 硬切）。
    var manualSeconds: Double { self == .off ? 0 : Self.shortSeconds }

    /// 读设置；没设过 = 默认 2s。
    static func current(_ d: UserDefaults = .standard) -> CrossfadeChoice {
        guard d.object(forKey: storageKey) != nil else { return defaultChoice }
        return CrossfadeChoice(rawValue: d.integer(forKey: storageKey)) ?? defaultChoice
    }
}

/// 增益曲线：等功率（sin / cos 四分之一周期）。淡入 sin、淡出 cos，两首同时走时 in² + out² ≡ 1，
/// 两首不相关的音乐叠在一起总响度不塌也不鼓包（线性交叉在中点会塌 3dB，听着像断了一下）。
enum CrossfadeCurve {
    static func fadeIn(_ p: Double) -> Double { p >= 1 ? 1 : p <= 0 ? 0 : sin(p * .pi / 2) }
    static func fadeOut(_ p: Double) -> Double { p >= 1 ? 0 : p <= 0 ? 1 : cos(p * .pi / 2) }

    /// 从 from 走到 to，进度 p（0…1）。往上走用淡入形，往下走用淡出形；中途改方向从当前增益接着走，不跳。
    static func value(from: Double, to: Double, p: Double) -> Double {
        to >= from ? from + (to - from) * fadeIn(p) : to + (from - to) * fadeOut(p)
    }
}

/// 渲染线程上的逐采样增益坡（CrossfadeFaderUnit 用的就是这个，单测也测这个）。
/// 每个采样点算一次曲线，没有台阶：坡长 N 帧时相邻两点增益差 ≤ π / (2N)。
struct FadeRamp {
    private(set) var gain: Float = 1
    private var from: Float = 1
    private var to: Float = 1
    private var total = 0
    private var pos = 0

    init(gain: Float = 1) { self.gain = gain; from = gain; to = gain }

    var isRamping: Bool { pos < total }
    var target: Float { to }

    /// 从当前增益（或指定 start）在 frames 帧内走到 target；frames = 0 = 立刻到位。
    mutating func start(from start: Float? = nil, to target: Float, frames: Int) {
        if let start { gain = start }
        from = gain
        to = target
        total = max(0, frames)
        pos = 0
        if total == 0 { gain = target }
    }

    mutating func next() -> Float {
        guard pos < total else { gain = to; return gain }
        pos += 1
        gain = Float(CrossfadeCurve.value(from: Double(from), to: Double(to), p: Double(pos) / Double(total)))
        return gain
    }

    /// 给一块非交错多声道缓冲乘增益（同一采样点各声道同一个增益）。
    mutating func apply(_ planes: UnsafeMutableBufferPointer<UnsafeMutablePointer<Float>>, frames n: Int) {
        if !isRamping {
            if gain == 1 { return }
            for p in planes { for i in 0..<n { p[i] *= gain } }
            return
        }
        for i in 0..<n {
            let g = next()
            for p in planes { p[i] *= g }
        }
    }
}

/// 什么时候起自然交叉淡化。
enum CrossfadePlan {
    /// 计时器每 0.1 秒问一次，提前这么多秒起（免得错过窗口）。
    static let lead = 0.05
    /// 剩得比这还少就不起了，让它自然播完走老路（songFinished → 下一首）。
    static let tooLate = 0.15
    /// 渐变最多占这首的四分之一（30 秒的短片段配 8s 过渡会整首都在淡）。
    static func effectiveSeconds(_ seconds: Double, songDuration: Double) -> Double {
        guard seconds > 0 else { return 0 }
        return max(min(seconds, CrossfadeChoice.shortSeconds), min(seconds, songDuration / 4))
    }

    /// remaining = 这首还剩几秒（按渲染位置，不扣输出延迟）。返回 nil = 现在不起；否则 = 这次渐变的秒数。
    /// sleepFading：睡眠定时正在把音量往下收，这时不交叉（「放完这首」要靠这首自己播完来停）。
    static func naturalStart(remaining: Double, songDuration: Double, seconds: Double,
                             nextReady: Bool, sleepFading: Bool) -> Double? {
        guard seconds > 0, nextReady, !sleepFading, songDuration > 0 else { return nil }
        let fade = effectiveSeconds(seconds, songDuration: songDuration)
        guard remaining <= fade + lead, remaining > tooLate else { return nil }
        return min(fade, remaining)
    }
}

// MARK: - 核心结束
