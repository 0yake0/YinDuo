import AVFoundation
import AudioToolbox
import CodaCore

/// 带音效链的播放器（替代 AVAudioPlayer）：
/// 播放槽 ×4（播放节点 → 切歌渐变增益）→ 合流 → 汽水音效内核（所选音效）→ 汽水音效内核（外放增强）→ 用户 10 段均衡器 → 输出。
/// 汽水音效由汽水自己的 byte_audio_tuner 内核执行（Packages/QishuiTuner），输出与汽水逐采样一致；
/// 内核是可选依赖：没带 Packages/QishuiTuner 时两个音效节点换成直通混音节点，汽水音效自动关闭（见 QishuiTunerNode.swift）；
/// 没选音效时内核整段直通，等于原声。
/// 切歌过渡：新歌装进空槽从 0 渐入，旧歌所在槽渐出到 0 后停（CrossfadeCore.swift 的等功率曲线，逐采样）；
/// 渐变都在合流之前，音效 / 均衡器链路一条不变；睡眠淡出乘在合流节点上，管所有槽。
@MainActor
final class EffectPlayer {
    /// 一个播放槽：播放节点 + 逐采样增益。
    /// 只在主线程用（完成回调也是回主线程才碰），标 @unchecked Sendable 免得闭包捕获报警。
    private final class Deck: @unchecked Sendable {
        let node = AVAudioPlayerNode()
        let fader = CrossfadeFaderNode.make()
        var file: AVAudioFile?
        var startFrame: AVAudioFramePosition = 0
        var duration: Double = 0
        /// 每次装歌 / 停都 +1：旧的完成回调、延时停一律作废。
        var token = 0
        /// 正在渐出、到点会被停掉的旧歌。
        var retiring = false
        /// play() 时要从 0 渐入多少秒（装歌时还没开放，坡先不起，免得没出声就走完了）。
        var pendingFadeIn: Double = 0
        var later: DispatchWorkItem?
        var unit: CrossfadeFaderUnit? { CrossfadeFaderNode.unit(fader) }
        var busy: Bool { file != nil }
    }

    private let engine = AVAudioEngine()
    private let decks = (0..<4).map { _ in Deck() }
    private var active: Deck
    /// 各槽合流（睡眠淡出乘在这里）。
    private let bus = AVAudioMixerNode()
    /// 汽水音效（智能音效 / 360 环绕 Pro / … 九选一）。
    private let effect = QishuiTunerNode.make()
    /// 外放增强（扬声器播放时叠加，汽水同样是单独一条链）。
    private let speaker = QishuiTunerNode.make()
    /// 用户均衡器。
    private let userEQ = AVAudioUnitEQ(numberOfBands: EQPreset.frequencies.count)

    private(set) var isPlaying = false
    var duration: Double { active.duration }
    /// 播完一首（自然结束）时回调。
    var onFinish: (() -> Void)?
    /// 输出电平（0…1 粗略 RMS），给鱼池水面用。
    nonisolated(unsafe) private(set) var rms: Float = 0

    init() {
        active = decks[0]
        for unit in [bus, effect, speaker, userEQ] as [AVAudioNode] { engine.attach(unit) }
        for (i, d) in decks.enumerated() {
            engine.attach(d.node)
            engine.attach(d.fader)
            engine.connect(d.node, to: d.fader, format: nil)
            engine.connect(d.fader, to: bus, fromBus: 0, toBus: AVAudioNodeBus(i), format: nil)
        }
        let chain: [AVAudioNode] = [bus, effect, speaker, userEQ, engine.mainMixerNode]
        for (a, b) in zip(chain, chain.dropFirst()) { engine.connect(a, to: b, format: nil) }
        for (i, band) in userEQ.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = EQPreset.frequencies[i]
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let ch = buffer.floatChannelData else { return }
            let data = ch[0]
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in stride(from: 0, to: n, by: 4) { sum += data[i] * data[i] }
            self?.rms = sqrt(sum / Float(max(1, n / 4)))
            // 鱼池节拍：这里只把样本拷进环（不做 FFT），频谱在鱼池帧里算（App/PondBeat.swift）
            let right: UnsafePointer<Float>? = buffer.format.channelCount > 1 && !buffer.format.isInterleaved ? UnsafePointer(ch[1]) : nil
            if buffer.format.isInterleaved && buffer.format.channelCount > 1 { return }
            PondBeat.ring.write(left: data, right: right, frames: n, sampleRate: buffer.format.sampleRate)
        }
        engine.prepare()
    }

    // MARK: 播放控制

    /// 装一首歌。fade > 0：正在出声的旧歌在 fade 秒内渐出（接着它现在的增益往下走），新歌在 play() 时从 0 渐入 fade 秒；
    /// fade = 0 = 跟以前一样硬切。
    func load(_ url: URL, fade: Double = 0) throws {
        let f: AVAudioFile
        do { f = try AVAudioFile(forReading: url) } catch { stopAll(); throw error }
        // 还在出声的槽：要渐就渐出（已经在渐出的接着它自己的坡走，不重起）；不出声的直接停。
        // 不渐（关）= 跟以前一样全停硬切。
        var anyAudible = false
        for d in decks where d.busy {
            if fade > 0 && d.node.isPlaying {
                anyAudible = true
                if !d.retiring || d === active { retire(d, over: fade) }
            } else {
                stopDeck(d)
            }
        }
        if !anyAudible { flushEffects() }
        let d = freeDeck()
        d.file = f
        d.duration = Double(f.length) / f.processingFormat.sampleRate
        d.startFrame = 0
        d.retiring = false
        d.unit?.ramp(to: fade > 0 ? 0 : 1, seconds: 0)
        d.pendingFadeIn = fade
        active = d
        schedule(d)
        isPlaying = false
    }

    func play() {
        guard active.busy else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { engine.prepare(); try? engine.start() }
        let d = active
        d.later?.cancel(); d.later = nil
        if d.pendingFadeIn > 0 {
            d.unit?.ramp(to: 1, seconds: d.pendingFadeIn, from: 0)
            d.pendingFadeIn = 0
        } else if d.retiring {
            // 切歌渐出到一半又点了播放（或下一首取失败退回来）：从当前增益渐回来
            d.unit?.ramp(to: 1, seconds: CrossfadeChoice.shortSeconds)
        }
        d.retiring = false
        d.node.play()
        isPlaying = true
    }

    func pause() {
        for d in decks where d.busy { d.node.pause() }
        isPlaying = false
    }

    func stop() { stopAll() }

    /// 手动切歌：下一首还没取好时，先把当前这首在 seconds 秒内渐出再暂停（不再一下掐断）。
    /// 位置停在原处；在这期间又点了播放就渐回来。
    func fadeOutForSwitch(_ seconds: Double) {
        let d = active
        guard d.busy, d.node.isPlaying, seconds > 0 else { pause(); return }
        d.retiring = true
        d.unit?.ramp(to: 0, seconds: seconds)
        let tok = d.token
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, d.token == tok, d.retiring else { return }
                d.node.pause()
                if d === self.active { self.isPlaying = false }
            }
        }
        d.later?.cancel(); d.later = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.03, execute: w)
        isPlaying = false
    }

    /// 睡眠定时淡出用的音量系数（0…1，乘在合流节点上，所有槽一起）。换歌不重置；由 SleepMode 每 0.25 秒小步调。
    var fadeGain: Float = 1 { didSet { bus.outputVolume = max(0, min(1, fadeGain)) } }

    /// 耳朵此刻听到的位置。
    /// - playerTime 的采样数按播放节点自己的采样率算（不一定等于文件采样率，Hi-Res 96k 文件按 44.1k 除会越走越偏）；
    /// - 渲染出来的声音还要过 IO 缓冲 + 输出延迟（蓝牙耳机 0.2 秒上下）才进耳朵，歌词按听到的时间走。
    var currentTime: Double { position(heard: true) }

    /// 已经渲染到的位置（不扣输出延迟）：自然切歌按这个算还剩多少，渐出才能正好在文件结尾收完。
    var renderedRemaining: Double { max(0, active.duration - position(heard: false)) }

    private func position(heard: Bool) -> Double {
        let d = active
        guard let file = d.file else { return 0 }
        let base = Double(d.startFrame) / file.processingFormat.sampleRate
        guard let nodeTime = d.node.lastRenderTime, nodeTime.isSampleTimeValid,
              let t = d.node.playerTime(forNodeTime: nodeTime), t.sampleRate > 0 else { return base }
        let played = Double(t.sampleTime) / t.sampleRate - (heard && isPlaying ? outputDelay : 0)
        return min(d.duration, max(base, base + played))
    }

    /// 从渲染到出声的延迟（秒）；换耳机 / 蓝牙时刷新。
    private(set) var outputDelay: Double = 0
    func refreshOutputDelay() {
        let s = AVAudioSession.sharedInstance()
        outputDelay = max(0, min(0.6, s.outputLatency + s.ioBufferDuration))
    }

    func seek(_ seconds: Double) {
        let d = active
        guard let file = d.file else { return }
        let wasPlaying = isPlaying
        let othersAudible = decks.contains { $0 !== d && $0.busy && $0.node.isPlaying }
        if !othersAudible { flushEffects() }      // 还有旧歌在渐出时不清音效内核（清了旧歌那半截会咔一下）
        d.token += 1
        d.node.stop()
        d.startFrame = AVAudioFramePosition(max(0, min(seconds, d.duration - 0.3)) * file.processingFormat.sampleRate)
        schedule(d)
        isPlaying = false
        if wasPlaying { play() }
    }

    // MARK: 槽位

    /// 旧歌渐出：完成回调作废（不算「播完」），渐完再停。
    private func retire(_ d: Deck, over seconds: Double) {
        d.token += 1
        d.retiring = true
        d.pendingFadeIn = 0
        d.unit?.ramp(to: 0, seconds: seconds)
        let tok = d.token
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, d.token == tok, d !== self.active else { return }
                self.stopDeck(d)
            }
        }
        d.later?.cancel(); d.later = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1, execute: w)
    }

    /// 找个空槽；连点切歌把槽占满时，挪用最早开始渐出的那个（它已经最安静）。
    private func freeDeck() -> Deck {
        if let d = decks.first(where: { $0 !== active && !$0.busy }) { return d }
        let d = decks.first { $0 !== active && $0.retiring } ?? decks.first { $0 !== active }!
        stopDeck(d)
        return d
    }

    private func stopDeck(_ d: Deck) {
        d.token += 1
        d.later?.cancel(); d.later = nil
        d.node.stop()
        d.file = nil
        d.duration = 0
        d.retiring = false
        d.pendingFadeIn = 0
        d.unit?.ramp(to: 1, seconds: 0)
    }

    private func stopAll() {
        for d in decks { stopDeck(d) }
        flushEffects()
        isPlaying = false
    }

    private func flushEffects() {
        QishuiTunerNode.unit(effect)?.flush()
        QishuiTunerNode.unit(speaker)?.flush()
    }

    private func schedule(_ d: Deck) {
        guard let file = d.file else { return }
        let frames = AVAudioFrameCount(max(0, file.length - d.startFrame))
        guard frames > 0 else { return }
        let tok = d.token
        d.node.scheduleSegment(file, startingFrame: d.startFrame, frameCount: frames, at: nil,
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, d.token == tok, d === self.active else { return }
                self.isPlaying = false
                self.onFinish?()
            }
        }
    }

    // MARK: 音效

    /// 套用（或清掉）汽水音效。
    func applySmart(_ fx: YDAudioEffect?) { QishuiTunerNode.unit(effect)?.setConfig(fx?.json) }

    /// 外放增强：传 nil 关闭。
    func applySpeaker(_ fx: YDAudioEffect?) { QishuiTunerNode.unit(speaker)?.setConfig(fx?.json) }

    /// 用户均衡器（每段 dB，-12…+12）。
    func applyUserEQ(_ gains: [Float]) {
        for (i, band) in userEQ.bands.enumerated() { band.gain = i < gains.count ? gains[i] : 0 }
        // 全部提升时整体压一点，避免削波
        userEQ.globalGain = -max(0, gains.max() ?? 0) * 0.5
    }
}

/// 均衡器预设（10 段，dB）。
enum EQPreset: String, CaseIterable, Identifiable {
    case flat = "原声", pop = "流行", rock = "摇滚", vocal = "人声", bass = "重低音", classical = "古典", electronic = "电子", soft = "柔和"
    var id: String { rawValue }

    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let labels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    var gains: [Float] {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .pop: return [-1, 1, 3, 4, 3, 0, -1, 1, 2, 3]
        case .rock: return [5, 4, 2, -1, -2, -1, 2, 4, 5, 5]
        case .vocal: return [-3, -2, -1, 1, 3, 4, 4, 2, 0, -1]
        case .bass: return [7, 6, 5, 3, 1, 0, 0, 0, 0, 0]
        case .classical: return [4, 3, 2, 1, -1, -1, 0, 2, 3, 4]
        case .electronic: return [6, 5, 1, 0, -2, 1, 0, 1, 5, 6]
        case .soft: return [1, 1, 0, 0, 0, 0, -1, -2, -3, -4]
        }
    }
}
